import "dart:async";
import "dart:math";
import "dart:typed_data";

import "package:collection/collection.dart";
import 'package:flutter/material.dart';
import "package:flutter_animate/flutter_animate.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/memories_changed_event.dart";
import "package:photos/events/memories_setting_changed.dart";
import "package:photos/events/memory_seen_event.dart";
import "package:photos/events/ml_consent_changed_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/models/memories/smart_memory.dart";
import "package:photos/models/memories/special_memory.dart";
import "package:photos/models/memory_lane/memory_lane_models.dart";
import "package:photos/models/ml/face/person.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/memory_lane/memory_lane_cache_service.dart";
import "package:photos/services/memory_lane/memory_lane_service.dart";
import "package:photos/ui/home/memories/all_memories_page.dart";
import "package:photos/ui/home/memories/crafting_memories_card.dart";
import 'package:photos/ui/home/memories/memory_card.dart';
import "package:photos/ui/home/memories/memory_card_constants.dart";
import "package:photos/ui/home/memories/memory_cover_util.dart";
import "package:photos/ui/home/memories/memory_lane_card.dart";
import "package:photos/ui/home/memories/specials/special_memory_card.dart";

class MemoryCardWrapper {
  final String id;
  final Widget Function() widget;

  const MemoryCardWrapper({required this.id, required this.widget});
}

class MemoriesStripWidget extends StatefulWidget {
  const MemoriesStripWidget({super.key});

  @override
  State<MemoriesStripWidget> createState() => _MemoriesStripWidgetState();
}

class _MemoriesStripWidgetState extends State<MemoriesStripWidget> {
  late StreamSubscription<MemoriesSettingChanged> _memoriesSettingSubscription;
  late StreamSubscription<MemoriesChangedEvent> _memoriesChangedSubscription;
  late StreamSubscription<MemorySeenEvent> _memorySeenSubscription;
  late StreamSubscription<MLConsentChangedEvent> _mlConsentChangedSubscription;
  late StreamSubscription<PeopleChangedEvent> _peopleChangedSubscription;
  late StreamSubscription<LocalPhotosUpdatedEvent>
  _localPhotosUpdatedSubscription;
  late double _cardWidth;

  // Delay cover warming past startup; generations invalidate stale work.
  Timer? _warmTimer;
  int _warmGeneration = 0;
  int _fetchMemoriesGeneration = 0;
  int _memoryLaneGeneration = 0;
  String? _lastWarmSignature;
  MemoryLanePersonTimeline? _memoryLane;
  MemoryLaneSchedule? _memoryLaneSchedule;
  Uint8List? _oldestMemoryLaneFace;
  Uint8List? _newestMemoryLaneFace;
  PersonEntity? _memoryLanePerson;
  final _scrollController = ScrollController();
  bool _shouldShowCraftingMemories = false;
  List<SmartMemory> _memories = [];
  bool _memoriesLoaded = false;

  @override
  void initState() {
    super.initState();
    // The regular strip must not wait for ML-dependent memory-lane work.
    unawaited(_fetchMemories());
    _fetchMemoryLane().ignore();
    unawaited(_fetchCraftingMemoriesShouldShow().catchError((Object _) {}));

    _memoriesSettingSubscription = Bus.instance
        .on<MemoriesSettingChanged>()
        .listen((_) {
          _reloadMemoryLane();
          unawaited(_fetchMemories());
        });
    _memoriesChangedSubscription = Bus.instance
        .on<MemoriesChangedEvent>()
        .listen((_) => _fetchMemories());
    _memorySeenSubscription = Bus.instance.on<MemorySeenEvent>().listen(
      (_) => _fetchMemories(),
    );
    _mlConsentChangedSubscription = Bus.instance
        .on<MLConsentChangedEvent>()
        .listen(_onMLConsentChanged);
    _peopleChangedSubscription = Bus.instance.on<PeopleChangedEvent>().listen(
      (_) => _reloadMemoryLane(),
    );
    _localPhotosUpdatedSubscription = Bus.instance
        .on<LocalPhotosUpdatedEvent>()
        .listen((event) {
          if (event.affectsSemanticResults) _reloadMemoryLane();
        });
    MemoryLaneService.instance.readyPersonIds.addListener(
      _onMemoryLaneReadyTimelinesChanged,
    );
  }

  @override
  void dispose() {
    _memoriesSettingSubscription.cancel();
    _memoriesChangedSubscription.cancel();
    _memorySeenSubscription.cancel();
    _mlConsentChangedSubscription.cancel();
    _peopleChangedSubscription.cancel();
    _localPhotosUpdatedSubscription.cancel();
    _warmTimer?.cancel();
    _scrollController.dispose();
    MemoryLaneService.instance.readyPersonIds.removeListener(
      _onMemoryLaneReadyTimelinesChanged,
    );
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    const defaultWidth = 145.011;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final screenHeight = MediaQuery.sizeOf(context).height;
    if (screenWidth < screenHeight) {
      _cardWidth = min(
        screenWidth * (defaultWidth / 376.0),
        defaultWidth * 1.5,
      );
    } else {
      _cardWidth = min(screenHeight * .3, defaultWidth * 1.5);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!memoriesCacheService.showAnyMemories) {
      _cancelPendingWarm();
      return const SizedBox.shrink();
    }
    return Builder(
      builder: (context) {
        final cardHeight = _cardWidth / kMemoryCardAspectRatio;
        if (!_memoriesLoaded) {
          return SizedBox(height: cardHeight + 24);
        }
        if (_memories.isEmpty && _memoryLane == null) {
          return const SizedBox.shrink();
        }
        final cards = _buildCards(_memories, cardHeight);
        return Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 10),
          child: SizedBox(
            height: cardHeight + 2,
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.symmetric(
                horizontal: kMemoryCardStripGap / 2.0,
              ),
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              scrollDirection: Axis.horizontal,
              itemCount: cards.length,
              itemBuilder: (context, i) => KeyedSubtree(
                key: ValueKey(cards[i].id),
                child: cards[i].widget(),
              ),
            ),
          ),
        ).animate().fadeIn(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOutCirc,
        );
      },
    );
  }

  List<SmartMemory> _sortMemories(List<SmartMemory> memories) {
    final showable = memories.where((memory) => memory.isShowable).toList();
    final indexedMemories = showable.indexed.sorted((a, b) {
      final aIsSeen = a.$2.memories.every((item) => item.isSeen());
      final bIsSeen = b.$2.memories.every((item) => item.isSeen());
      if (aIsSeen == bIsSeen) return a.$1.compareTo(b.$1);
      return aIsSeen ? 1 : -1;
    });

    return indexedMemories.map((entry) => entry.$2).toList();
  }

  List<MemoryCardWrapper> _buildCards(
    List<SmartMemory> memories,
    double cardHeight,
  ) {
    final memoryLane = _memoryLane;
    final memoryLanePerson = _memoryLanePerson;
    final schedule = _memoryLaneSchedule;
    final oldestMemoryLaneFace = _oldestMemoryLaneFace;
    final newestMemoryLaneFace = _newestMemoryLaneFace;
    final hasMemoryLane =
        MemoryLaneService.instance.isFeatureEnabled &&
        memoryLane != null &&
        (memoryLane.isCluster || memoryLanePerson != null) &&
        oldestMemoryLaneFace != null &&
        newestMemoryLaneFace != null;
    final hasSeenMemoryLane =
        hasMemoryLane && schedule?.lastCompletelySeenAt != null;
    final hasContent = memories.isNotEmpty || memoryLane != null;
    final cardBuilders = <MemoryCardWrapper Function(VoidCallback onTap)>[
      if (hasMemoryLane)
        (onTap) => MemoryCardWrapper(
          id: "memoryLane_${memoryLane.personId}",
          widget: () => MemoryLaneCardWidget(
            personId: memoryLane.personId,
            isSeen: hasSeenMemoryLane,
            oldestFace: oldestMemoryLaneFace,
            face: newestMemoryLaneFace,
            personName: memoryLanePerson?.data.name ?? "",
            size: Size(_cardWidth, cardHeight),
            onTap: onTap,
          ),
        ),
      for (final memory in memories)
        (onTap) => MemoryCardWrapper(
          id: memory.id,
          widget: () => switch (memory) {
            SpecialMemory() => SpecialMemoryCard(
              memory: memory,
              width: _cardWidth,
              height: cardHeight,
              onTap: onTap,
            ),
            _ => MemoryCardWidget(
              memory: memory,
              width: _cardWidth,
              height: cardHeight,
              onTap: onTap,
            ),
          },
        ),
    ];
    final cards = cardBuilders.indexed
        .map(
          (entry) => entry.$2(() async {
            await openAllMemoriesPage(
              context: context,
              allMemories: memories,
              memoryLane: hasMemoryLane ? memoryLane : null,
              memoryLanePerson: hasMemoryLane ? memoryLanePerson : null,
              isFromMemoriesStrip: true,
              memoryLaneSchedule: hasMemoryLane ? schedule : null,
              initialPageIndex: entry.$1,
            );
            if (mounted && hasMemoryLane) _fetchMemoryLane().ignore();
          }),
        )
        .toList();
    final memoryLaneCard = hasMemoryLane ? cards.first : null;
    final memoryLaneIndex = getMemoryLaneInsertionIndex(memories);
    return [
      if (_shouldShowCraftingMemories && hasContent)
        MemoryCardWrapper(
          id: "craftingMemories",
          widget: () => CraftingMemoriesCardWidget(
            width: cardHeight / 2,
            height: cardHeight,
            onShouldShowChanged: (shouldShow) {
              if (!mounted || shouldShow == _shouldShowCraftingMemories) {
                return;
              }
              setState(() {
                _shouldShowCraftingMemories = shouldShow;
              });
            },
          ),
        ),
      ...cards.skip(hasMemoryLane ? 1 : 0).take(memoryLaneIndex),
      if (memoryLaneCard != null && !hasSeenMemoryLane) memoryLaneCard,
      ...cards.skip((hasMemoryLane ? 1 : 0) + memoryLaneIndex),
      if (memoryLaneCard != null && hasSeenMemoryLane) memoryLaneCard,
    ];
  }

  Future<void> _fetchCraftingMemoriesShouldShow() async {
    final show = await CraftingMemoriesCardWidget.shouldShow();
    if (mounted) setState(() => _shouldShowCraftingMemories = show);
  }

  Future<void> _fetchMemories() async {
    final fetchGeneration = ++_fetchMemoriesGeneration;
    try {
      final memories = _sortMemories(await memoriesCacheService.getMemories());
      if (!mounted || fetchGeneration != _fetchMemoriesGeneration) {
        return;
      }
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      if (memories.isEmpty || !memoriesCacheService.showAnyMemories) {
        _cancelPendingWarm();
        setState(() {
          _memories = [];
          _memoriesLoaded = true;
        });

        return;
      }
      _scheduleWarmCovers(memories);
      setState(() {
        _memories = memories;
        _memoriesLoaded = true;
      });
    } catch (_) {
      if (mounted && fetchGeneration == _fetchMemoriesGeneration) {
        _cancelPendingWarm();
        setState(() {
          _memories = [];
          _memoriesLoaded = true;
        });
      }
    }
  }

  void _scheduleWarmCovers(List<SmartMemory> memories) {
    final warmSignature = _warmSignature(memories);
    if (warmSignature == _lastWarmSignature) return;
    _lastWarmSignature = warmSignature;
    _warmGeneration++;
    final gen = _warmGeneration;
    _warmTimer?.cancel();
    _warmTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || gen != _warmGeneration) return;
      final itemLists = memories.map((e) => e.memories).toList(growable: false);
      unawaited(
        warmMemoryCovers(
          itemLists,
          stillActive: () => mounted && gen == _warmGeneration,
        ),
      );
    });
  }

  String _warmSignature(List<SmartMemory> memories) {
    return memories
        .map((e) => e.memories)
        .take(kMemoryCoverWarmCap)
        .where((items) => items.isNotEmpty)
        .map((items) {
          final file = items[getNextMemoryIndex(items)].file;
          return '${file.uploadedFileID ?? ""}|'
              '${file.generatedID ?? ""}|'
              '${file.localID ?? ""}|'
              '${file.fileType.name}';
        })
        .join(',');
  }

  // Invalidate in-flight work and allow the same dataset to be scheduled again.
  void _cancelPendingWarm() {
    _warmTimer?.cancel();
    _warmTimer = null;
    _warmGeneration++;
    _lastWarmSignature = null;
  }

  Future<void> _fetchMemoryLane() async {
    final generation = ++_memoryLaneGeneration;
    if (!hasGrantedMLConsent || !memoriesCacheService.showAnyMemories) return;
    PersonEntity? person;
    late final MemoryLaneSchedule schedule;
    final timeline = await MemoryLaneService.instance
        .getScheduledMemoriesStripTimeline(
          onVerified: (subject, slot) {
            person = subject;
            schedule = slot;
          },
        );
    if (!mounted || generation != _memoryLaneGeneration) return;
    if (timeline == null) {
      _hideMemoryLane();
      return;
    }
    if (identical(timeline, _memoryLane)) {
      setState(() {
        _memoryLaneSchedule = schedule;
        _memoryLanePerson = person;
      });
      return;
    }
    final faceCrops = await MemoryLaneService.instance
        .getOldestAndNewestFaceCrops(timeline);
    if (faceCrops == null ||
        !await MemoryLaneCacheService.instance.isCurrentSchedule(
          schedule,
          timeline,
        ) ||
        !mounted ||
        generation != _memoryLaneGeneration ||
        !hasGrantedMLConsent) {
      return;
    }
    _memoryLaneSchedule = schedule;
    _memoryLane = timeline;
    _oldestMemoryLaneFace = faceCrops.oldest;
    _newestMemoryLaneFace = faceCrops.newest;
    _memoryLanePerson = person;
    setState(() {});
  }

  void _hideMemoryLane() {
    _memoryLaneGeneration++;
    if (_memoryLane == null) return;
    setState(() {
      _memoryLane = null;
      _memoryLaneSchedule = null;
      _oldestMemoryLaneFace = null;
      _newestMemoryLaneFace = null;
      _memoryLanePerson = null;
    });
  }

  void _onMLConsentChanged(MLConsentChangedEvent event) {
    if (!mounted) return;
    if (event.enabled) {
      _fetchMemoryLane().ignore();
    } else {
      _hideMemoryLane();
    }
  }

  void _reloadMemoryLane() {
    if (!mounted) return;
    // Discard both a displayed card and any in-flight cover before a re-read.
    _hideMemoryLane();
    _fetchMemoryLane().ignore();
  }

  Future<void> _onMemoryLaneReadyTimelinesChanged() async {
    if (!mounted || !hasGrantedMLConsent) return;
    final ready = MemoryLaneService.instance.readyPersonIds.value;
    final timeline = _memoryLane;
    if (timeline != null) {
      final generation = _memoryLaneGeneration;
      if (ready.contains(timeline.personId) &&
          await MemoryLaneCacheService.instance.isCurrentSchedule(
            _memoryLaneSchedule!,
            timeline,
          )) {
        return;
      }
      if (!mounted || generation != _memoryLaneGeneration) return;
      _hideMemoryLane();
    }
    if (ready.isNotEmpty) _fetchMemoryLane().ignore();
  }
}
