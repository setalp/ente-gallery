import "dart:async";

import "package:ente_pure_utils/ente_pure_utils.dart";
import 'package:flutter/material.dart';
import "package:photos/core/event_bus.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/pause_video_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/models/memories/people_memory.dart";
import "package:photos/models/memories/smart_memory.dart";
import "package:photos/models/memories/special_memory.dart";
import "package:photos/models/memory_lane/memory_lane_models.dart";
import "package:photos/models/ml/face/person.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/app_navigation_service.dart";
import "package:photos/services/memories_cache_service.dart";
import "package:photos/services/memory_lane/memory_lane_service.dart";
import "package:photos/theme/colors.dart";
import "package:photos/ui/home/memories/full_screen_memory.dart";
import "package:photos/ui/home/memories/memory_cover_util.dart";
import "package:photos/ui/home/memories/memory_music_session.dart";
import "package:photos/ui/home/memories/specials/one_day_overlay.dart";
import "package:photos/ui/home/memories/specials/special_memory_chrome.dart";
import "package:photos/ui/home/memories/specials/then_and_now_page.dart";
import "package:photos/ui/home/memories/specials/year_in_a_flash_page.dart";
import "package:photos/ui/viewer/people/memory_lane_page_v2.dart";

int getMemoryLaneInsertionIndex(List<SmartMemory> memories) {
  return memories.indexWhere((memory) => memory.type == MemoryType.onThisDay) +
      1;
}

Future<void> openAllMemoriesPage({
  required List<SmartMemory> allMemories,
  required int initialPageIndex,
  MemoryLanePersonTimeline? memoryLane,
  PersonEntity? memoryLanePerson,
  bool isFromMemoriesStrip = false,
  MemoryLaneSchedule? memoryLaneSchedule,
  BuildContext? context,
  int initialFileIndex = 0,
  bool isFromWidgetOrNotifications = false,
}) async {
  memoriesCacheService.onMemoriesOpened();
  final page = AllMemoriesPage(
    allMemories: allMemories,
    memoryLane: memoryLane,
    memoryLanePerson: memoryLanePerson,
    isFromMemoriesStrip: isFromMemoriesStrip,
    memoryLaneSchedule: memoryLaneSchedule,
    initialPageIndex: initialPageIndex,
    initialFileIndex: initialFileIndex,
    isFromWidgetOrNotifications: isFromWidgetOrNotifications,
  );
  if (context != null) {
    await routeToPage(context, page, forceCustomPageRoute: true);
    return;
  }
  await AppNavigationService.instance.pushPage(
    page,
    forceCustomPageRoute: true,
  );
}

class MemoryPageWrapper {
  final String id;
  final Widget Function({
    VoidCallback? onNextMemory,
    VoidCallback? onPreviousMemory,
  })
  widget;

  const MemoryPageWrapper({required this.id, required this.widget});
}

class AllMemoriesPage extends StatefulWidget {
  final int initialPageIndex;
  final int initialFileIndex;
  final List<SmartMemory> allMemories;
  final MemoryLanePersonTimeline? memoryLane;
  final PersonEntity? memoryLanePerson;
  final bool isFromMemoriesStrip;
  final MemoryLaneSchedule? memoryLaneSchedule;
  final bool isFromWidgetOrNotifications;

  const AllMemoriesPage({
    super.key,
    required this.allMemories,
    required this.initialPageIndex,
    this.memoryLane,
    this.memoryLanePerson,
    this.isFromMemoriesStrip = false,
    this.memoryLaneSchedule,
    this.initialFileIndex = 0,
    this.isFromWidgetOrNotifications = false,
  });

  @override
  State<AllMemoriesPage> createState() => _AllMemoriesPageState();
}

class _AllMemoriesPageState extends State<AllMemoriesPage> {
  late final PageController _pageController;
  late final List<MemoryPageWrapper> _pages;
  StreamSubscription<PeopleChangedEvent>? _peopleSubscription;
  late final StreamSubscription<LocalPhotosUpdatedEvent> _fileSubscription;
  late int _activePageIndex;
  bool _isMediaInteractionLocked = false;
  bool _advancing = false;

  @override
  void initState() {
    super.initState();
    final initialMemoryIndex =
        widget.initialPageIndex - (widget.memoryLane == null ? 0 : 1);
    final initialMemory = initialMemoryIndex < 0
        ? null
        : widget.allMemories[initialMemoryIndex];
    _pages = _buildPages();
    _activePageIndex = _pages.indexWhere(
      (page) =>
          page.id ==
          (initialMemory == null
              ? "memoryLane_${widget.memoryLane!.personId}"
              : initialMemory.id),
    );
    _pageController = PageController(initialPage: _activePageIndex);

    final people = widget.allMemories.whereType<PeopleMemory>().toList();
    final lane = widget.memoryLane;
    final laneId = "memoryLane_${lane?.personId}";
    Future<bool> laneUnavailable([LocalPhotosUpdatedEvent? change]) async =>
        lane != null &&
        _pages.any((page) => page.id == laneId) &&
        !await MemoryLaneService.instance.isTimelineVisible(
          lane,
          forMemories: widget.isFromMemoriesStrip,
          change: change,
        );

    // The next page may not have a mounted player yet.
    _fileSubscription = Bus.instance.on<LocalPhotosUpdatedEvent>().listen((
      event,
    ) async {
      if (!event.affectsSemanticResults) return;
      if (event.isRemoval) {
        final invalid = <String>{};
        for (final card in widget.allMemories) {
          card.memories.removeWhere((frame) => event.removes(frame.file));
          if (!card.isShowable) invalid.add(card.id);
        }
        _retire(invalid, framesChanged: true);
      } else if (!event.isMetadataUpdate) {
        _retire(
          await MemoriesCacheService.refreshViewerCards(
            widget.allMemories,
            event,
          ),
          framesChanged: event.type == EventType.backgroundSync,
        );
      }
      if (await laneUnavailable(event)) {
        _retire({laneId});
      }
    });
    if (people.isNotEmpty || lane != null) {
      _peopleSubscription = Bus.instance.on<PeopleChangedEvent>().listen((
        event,
      ) async {
        final invalid = {
          for (final card in people)
            if (invalidatesMemorySubject(
              event,
              card.personID,
              includesMe: card.peopleMemoryType.includesCurrentUser,
            ))
              card.id,
        };
        if (lane != null &&
            (invalidatesMemorySubject(
                  event,
                  lane.isCluster ? "cluster:${lane.personId}" : lane.personId,
                  forMemories: widget.isFromMemoriesStrip,
                ) ||
                (event.mayChangeMembership && await laneUnavailable()))) {
          invalid.add(laneId);
        }
        if (people.isNotEmpty && event.mayChangeMembership) {
          invalid.addAll(await MemoriesCacheService.invalidPeopleCards(people));
        }
        _retire(invalid);
      });
    }
  }

  void _retire(Set<String> ids, {bool framesChanged = false}) {
    if (!mounted) return;
    final active = _pages[_activePageIndex];
    if (ids.contains(active.id)) {
      closeMemoryViewer(context);
      return;
    }
    // Preserve playback even when the removed page preceded the active one.
    if (!framesChanged && !_pages.any((page) => ids.contains(page.id))) return;
    final cancelNext =
        _activePageIndex + 1 < _pages.length &&
        ids.contains(_pages[_activePageIndex + 1].id) &&
        _pageController.hasClients &&
        _pageController.position.isScrollingNotifier.value &&
        _pageController.page! >= _activePageIndex;
    setState(() {
      _pages.removeWhere((page) => ids.contains(page.id));
      final next = _pages.indexOf(active);
      // A driven animation can continue to the next surviving page at the
      // same index. A partial swipe must return to the original page.
      final continueNext = _advancing && next + 1 < _pages.length;
      if (next != _activePageIndex || (cancelNext && !continueNext)) {
        _activePageIndex = next;
        _pageController.jumpToPage(continueNext ? next + 1 : next);
      }
    });
  }

  List<MemoryPageWrapper> _buildPages() {
    final memoryLane = widget.memoryLane;
    final hasSeenMemoryLane =
        memoryLane != null &&
        (widget.isFromMemoriesStrip
            ? widget.memoryLaneSchedule?.lastCompletelySeenAt != null
            : localSettings.hasSeenMemoryLane(memoryLane.personId));
    final memories = widget.allMemories
        .where((memory) => memory.isShowable)
        .toList();
    final memoryLaneIndex = hasSeenMemoryLane
        ? memories.length
        : getMemoryLaneInsertionIndex(memories);
    final pages = <MemoryPageWrapper>[];
    for (final smartMemory in memories) {
      final index =
          pages.length +
          (memoryLane != null && pages.length >= memoryLaneIndex ? 1 : 0);
      pages.add(
        MemoryPageWrapper(
          id: smartMemory.id,
          widget: ({onNextMemory, onPreviousMemory}) {
            final isActive = _pages[_activePageIndex].id == smartMemory.id;
            final Widget? specialPage = switch (smartMemory) {
              ThenAndNowMemory() => ThenAndNowPage(
                memory: smartMemory,
                isActive: isActive,
                onNextMemory: onNextMemory,
                onPreviousMemory: onPreviousMemory,
              ),
              YearInAFlashMemory() => YearInAFlashPage(
                memory: smartMemory,
                isActive: isActive,
                onNextMemory: onNextMemory,
                onPreviousMemory: onPreviousMemory,
              ),
              _ => null,
            };
            if (specialPage != null) {
              return SpecialMemoryScaffold(
                key: ValueKey(smartMemory.id),
                child: specialPage,
              );
            }
            final initialMemoryIndex =
                widget.isFromWidgetOrNotifications &&
                    index == _pageController.initialPage
                ? widget.initialFileIndex
                : smartMemory is OneDayMemory
                ? 0
                : getNextMemoryIndex(smartMemory.memories);
            return FullScreenMemoryDataUpdater(
              key: ValueKey(smartMemory.id),
              initialIndex: initialMemoryIndex,
              memories: smartMemory.memories,
              child: FullScreenMemory(
                smartMemory.title,
                initialMemoryIndex,
                memoryID: smartMemory.id,
                isActive: isActive,
                overlay: smartMemory is OneDayMemory
                    ? OneDayOverlay(smartMemory)
                    : null,
                onMediaInteractionLockChanged: (isLocked) {
                  if (!isActive || _isMediaInteractionLocked == isLocked) {
                    return;
                  }
                  setState(() => _isMediaInteractionLocked = isLocked);
                },
                onNextMemory: onNextMemory,
                onPreviousMemory: onPreviousMemory,
              ),
            );
          },
        ),
      );
    }
    if (memoryLane != null) {
      pages.insert(
        memoryLaneIndex,
        MemoryPageWrapper(
          id: "memoryLane_${memoryLane.personId}",
          widget: ({onNextMemory, onPreviousMemory}) => MemoryLanePageV2(
            key: ValueKey("memoryLane_${memoryLane.personId}"),
            personId: memoryLane.personId,
            isCluster: memoryLane.isCluster,
            person: widget.memoryLanePerson,
            schedule: widget.memoryLaneSchedule,
            timeline: memoryLane,
            onUnavailable: () => _retire({"memoryLane_${memoryLane.personId}"}),
            isFromMemoriesStrip: widget.isFromMemoriesStrip,
            isActive:
                _pages[_activePageIndex].id ==
                "memoryLane_${memoryLane.personId}",
            onNextMemory: onNextMemory,
            onPreviousMemory: onPreviousMemory,
          ),
        ),
      );
    }
    return pages;
  }

  @override
  void dispose() {
    _fileSubscription.cancel();
    _peopleSubscription?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MemoryMusicSession(
      memoryIDs: _pages.map((page) => page.id).toList(),
      child: ColoredBox(
        color: backgroundColorDark,
        child: PageView.builder(
          controller: _pageController,
          physics: _isMediaInteractionLocked
              ? const NeverScrollableScrollPhysics()
              : const BouncingScrollPhysics(),
          hitTestBehavior: HitTestBehavior.translucent,
          itemCount: _pages.length,
          findChildIndexCallback: (key) {
            if (key is! ValueKey<String>) return null;
            final index = _pages.indexWhere((page) => page.id == key.value);
            return index < 0 ? null : index;
          },
          onPageChanged: (index) {
            if (index < 0 ||
                index >= _pages.length ||
                index == _activePageIndex) {
              return;
            }
            Bus.instance.fire(PauseVideoEvent());
            setState(() {
              _activePageIndex = index;
              _advancing = false;
              _isMediaInteractionLocked = false;
            });
          },
          itemBuilder: (context, index) => _pages[index].widget(
            onNextMemory: index < _pages.length - 1
                ? () async {
                    _advancing = true;
                    await _pageController.nextPage(
                      duration: const Duration(milliseconds: 675),
                      curve: Curves.easeOutQuart,
                    );
                    _advancing = false;
                  }
                : null,
            onPreviousMemory: index > 0
                ? () => _pageController.previousPage(
                    duration: const Duration(milliseconds: 675),
                    curve: Curves.easeOutQuart,
                  )
                : null,
          ),
        ),
      ),
    );
  }
}
