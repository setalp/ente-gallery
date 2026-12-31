import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/material.dart';
import "package:logging/logging.dart";
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import "package:photos/events/people_changed_event.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/models/gallery_type.dart';
import "package:photos/models/ml/face/person.dart";
import "package:photos/models/search/search_result.dart";
import 'package:photos/models/selected_files.dart';
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/services/machine_learning/ml_service.dart";
import 'package:photos/services/memory_lane/memory_lane_service.dart';
import "package:photos/services/search_service.dart";
import 'package:photos/ui/viewer/actions/file_selection_overlay_bar.dart';
import 'package:photos/ui/viewer/gallery/gallery.dart';
import "package:photos/ui/viewer/gallery/gallery_app_bar_actions.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_config.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_widget.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";
import "package:photos/ui/viewer/people/memory_lane_banner.dart";
import "package:photos/ui/viewer/people/memory_lane_page_v2.dart";
import "package:photos/ui/viewer/people/person_face_widget.dart";
import "package:photos/ui/viewer/people/save_or_edit_person.dart";
import "package:photos/utils/dialog_util.dart";

class PeoplePage extends StatefulWidget {
  final String tagPrefix;
  final String? coverHeroTag;
  final PersonEntity person;
  final SearchResult? searchResult;

  static const GalleryType appBarType = GalleryType.peopleTag;
  static const GalleryType overlayType = GalleryType.peopleTag;

  const PeoplePage({
    this.tagPrefix = "",
    this.coverHeroTag,
    required this.person,
    required this.searchResult,
    super.key,
  });

  @override
  State<PeoplePage> createState() => _PeoplePageState();
}

class _PeoplePageState extends State<PeoplePage> {
  final Logger _logger = Logger("_PeoplePageState");
  final Logger _timelineLogger = Logger("MemoryLaneInteractions");
  final _selectedFiles = SelectedFiles();
  final _coverAppBarKey = GlobalKey();
  List<EnteFile>? files;
  late PersonEntity _person;

  late final StreamSubscription<LocalPhotosUpdatedEvent> _filesUpdatedEvent;
  late final StreamSubscription<PeopleChangedEvent> _peopleChangedEvent;
  ValueNotifier<Set<String>>? _timelineNotifier;
  VoidCallback? _timelineListener;
  bool _memoryLanePrewarmStarted = false;

  bool get _memoryLaneEnabled => MemoryLaneService.instance.isFeatureEnabled;

  @override
  void initState() {
    super.initState();
    _person = widget.person;
    files = widget.searchResult == null
        ? null
        : List.of(widget.searchResult!.resultFiles());
    _peopleChangedEvent = Bus.instance.on<PeopleChangedEvent>().listen((event) {
      if (event.person?.remoteID == _person.remoteID) {
        setState(() => _person = event.person!);
      }
    });

    _filesUpdatedEvent = Bus.instance.on<LocalPhotosUpdatedEvent>().listen((
      event,
    ) {
      if (files != null && event.removeUnavailableFiles(files!)) {
        setState(() {});
      }
    });
    _timelineNotifier = MemoryLaneService.instance.readyPersonIds;
    _timelineListener = () {
      if (!mounted) return;
      setState(() {});
      _maybePrewarmMemoryLane();
    };
    _timelineNotifier!.addListener(_timelineListener!);
    unawaited(
      MemoryLaneService.instance.ensureTimelineReachability(_person.remoteID),
    );
  }

  Future<List<EnteFile>> _loadPersonFiles() async {
    final sortedFiles = await SearchService.instance.getFilesForPerson(
      await PersonService.instance.getPerson(_person.remoteID),
    );
    files = sortedFiles;
    if (mounted) {
      if (_selectedFiles.files.isNotEmpty) {
        _selectedFiles.retainFiles(sortedFiles.toSet());
      }
      setState(() {});
    }
    return sortedFiles;
  }

  @override
  void dispose() {
    _selectedFiles.dispose();
    _filesUpdatedEvent.cancel();
    _peopleChangedEvent.cancel();
    if (_timelineListener != null && _timelineNotifier != null) {
      _timelineNotifier!.removeListener(_timelineListener!);
    }
    super.dispose();
  }

  void _maybePrewarmMemoryLane() {
    if (_memoryLanePrewarmStarted || !_memoryLaneEnabled) {
      return;
    }
    final bool memoryLaneReady = MemoryLaneService.instance
        .hasReadyTimelineSync(_person.remoteID);
    if (!memoryLaneReady) {
      return;
    }
    _memoryLanePrewarmStarted = true;
    unawaited(
      MemoryLaneService.instance.prewarmTimelineFrames(
        _person.remoteID,
        frameCount: 6,
      ),
    );
  }

  Future<void> _editPerson() async {
    await routeToPage(
      context,
      SaveOrEditPerson(null, person: _person, isEditing: true),
    );
  }

  Future<void> _openMemoryLanePage() async {
    _timelineLogger.info("banner_tap person=${_person.remoteID}");
    if (MemoryLaneService.instance.hasReadyTimelineSync(_person.remoteID)) {
      await openMemoryLanePage(
        context,
        personId: _person.remoteID,
        person: _person,
      );
    }
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _resetPerson() async {
    await showChoiceDialog(
      context,
      title: context.strings.areYouSureYouWantToResetThisPerson,
      body: context.strings.allPersonGroupingWillReset,
      firstButtonLabel: context.strings.yesResetPerson,
      firstButtonOnTap: () async {
        try {
          await PersonService.instance.deletePerson(_person.remoteID);
          MLService.instance.triggerML();
          if (!mounted) return;
          Navigator.of(context).pop();
        } catch (e, s) {
          _logger.severe('Resetting person failed', e, s);
        }
      },
    );
  }

  Future<void> _updatePerson({bool? pin, bool? hide}) async {
    try {
      await PersonService.instance.updateAttributes(
        _person.remoteID,
        isPinned: pin,
        hideFromMemories: hide,
      );
    } catch (error) {
      if (mounted) await showGenericErrorDialog(context: context, error: error);
    }
  }

  @override
  Widget build(BuildContext context) {
    _logger.info("Building for ${_person.data.name}");
    final bool featureEnabled = _memoryLaneEnabled;
    final bool memoryLaneReady = MemoryLaneService.instance
        .hasReadyTimelineSync(_person.remoteID);
    final bool hasSeenMemoryLane = localSettings.hasSeenMemoryLane(
      _person.remoteID,
    );
    final bool showMemoryLaneBanner = memoryLaneReady && !hasSeenMemoryLane;

    final isPinned = _person.data.isPinned;
    final hideFromMemories = _person.data.hideFromMemories;
    final appBar = GalleryAppBarWidget.sliverConfig(
      GalleryType.peopleTag,
      _person.data.isMe
          ? context.strings.accountOwnerPersonAppbarTitle(
              title: _person.data.name,
            )
          : _person.data.name,
      _selectedFiles,
      coverAppBarKey: _coverAppBarKey,
      coverHeroTag: widget.coverHeroTag,
      files: files ?? const [],
      coverWidget: files == null || files!.isEmpty
          ? null
          : PersonFaceWidget(
              personId: _person.remoteID,
              cachedPixelWidth:
                  (MediaQuery.sizeOf(context).width *
                          MediaQuery.devicePixelRatioOf(context))
                      .ceil(),
            ),
      actionsBuilder: ({required onCover, foregroundColor}) {
        final overflowMenuAction = onCover
            ? galleryAppBarActionsSheetAction
            : galleryAppBarPopupMenuAction;
        return [
          overflowMenuAction<Future<void> Function()>(
            tooltip: context.strings.more,
            icon: HugeIcon(
              icon: HugeIcons.strokeRoundedMoreVertical,
              color: foregroundColor,
            ),
            optionsBuilder: () => [
              EntePopupMenuOption(
                value: _editPerson,
                label: context.strings.editPerson,
                leadingWidget: const HugeIcon(
                  icon: HugeIcons.strokeRoundedEdit03,
                  size: IconSizes.small,
                ),
              ),
              EntePopupMenuOption(
                value: () => _updatePerson(pin: !isPinned),
                label: isPinned
                    ? context.strings.unpinPerson
                    : context.strings.pinPerson,
                leadingWidget: HugeIcon(
                  icon: isPinned
                      ? HugeIcons.strokeRoundedPinOff
                      : HugeIcons.strokeRoundedPin,
                  size: IconSizes.small,
                ),
              ),
              EntePopupMenuOption(
                value: () => _updatePerson(hide: !hideFromMemories),
                label: hideFromMemories
                    ? context.strings.showInMemories
                    : context.strings.hideFromMemories,
                leadingWidget: HugeIcon(
                  icon: hideFromMemories
                      ? HugeIcons.strokeRoundedView
                      : HugeIcons.strokeRoundedViewOffSlash,
                  size: IconSizes.small,
                ),
              ),
              if (memoryLaneReady)
                EntePopupMenuOption(
                  value: _openMemoryLanePage,
                  label: context.strings.facesTimelineAppBarTitle,
                  leadingWidget: const HugeIcon(
                    icon: HugeIcons.strokeRoundedSparkles,
                    size: IconSizes.small,
                  ),
                ),
              EntePopupMenuOption(
                value: _resetPerson,
                label: context.strings.removePersonLabel,
                leadingWidget: const HugeIcon(
                  icon: HugeIcons.strokeRoundedDelete01,
                  size: IconSizes.small,
                ),
              ),
            ],
            onSelected: (action) => action(),
          ),
        ];
      },
    );

    final personGallery = _Gallery(
      appBar: appBar,
      tagPrefix: widget.tagPrefix,
      selectedFiles: _selectedFiles,
      personFiles: files ?? const <EnteFile>[],
      loadPersonFiles: _loadPersonFiles,
      personEntity: _person,
      memoryLaneEnabled: featureEnabled,
      showTimelineBanner: showMemoryLaneBanner,
      onTimelineTap: () => unawaited(_openMemoryLanePage()),
    );

    return GalleryBoundariesProvider(
      child: GalleryFilesState(
        child: Scaffold(
          body: SelectionState(
            selectedFiles: _selectedFiles,
            child: Stack(
              alignment: Alignment.bottomCenter,
              children: [
                personGallery,
                FileSelectionOverlayBar(PeoplePage.overlayType, _selectedFiles),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Gallery extends StatefulWidget {
  final GalleryAppBarConfig appBar;
  final String tagPrefix;
  final SelectedFiles selectedFiles;
  final List<EnteFile> personFiles;
  final Future<List<EnteFile>> Function() loadPersonFiles;
  final PersonEntity personEntity;
  final bool memoryLaneEnabled;
  final bool showTimelineBanner;
  final VoidCallback? onTimelineTap;

  const _Gallery({
    required this.appBar,
    required this.tagPrefix,
    required this.selectedFiles,
    required this.personFiles,
    required this.loadPersonFiles,
    required this.personEntity,
    required this.memoryLaneEnabled,
    this.showTimelineBanner = false,
    this.onTimelineTap,
  });

  @override
  State<_Gallery> createState() => _GalleryState();
}

class _GalleryState extends State<_Gallery> {
  final Logger _timelineLogger = Logger("MemoryLaneBanner");
  bool _loggedTimelineImpression = false;

  @override
  void didUpdateWidget(covariant _Gallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.showTimelineBanner && oldWidget.showTimelineBanner) {
      _loggedTimelineImpression = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.showTimelineBanner && !_loggedTimelineImpression) {
      _timelineLogger.info(
        "banner_impression person=${widget.personEntity.remoteID}",
      );
      _loggedTimelineImpression = true;
    }
    return Gallery(
      appBar: widget.appBar,
      asyncLoader: (creationStartTime, creationEndTime, {limit, asc}) async {
        final result = await widget.loadPersonFiles();
        return Future.value(FileLoadResult(result, false));
      },
      reloadEvent: Bus.instance.on<LocalPhotosUpdatedEvent>(),
      forceReloadEvents: [Bus.instance.on<PeopleChangedEvent>()],
      tagPrefix: widget.tagPrefix + widget.tagPrefix,
      selectedFiles: widget.selectedFiles,
      initialFiles: widget.personFiles.isNotEmpty
          ? [widget.personFiles.first]
          : [],
      header: MemoryLaneBannerSection(
        showBanner: widget.memoryLaneEnabled && widget.showTimelineBanner,
        personId: widget.personEntity.remoteID,
        onTap: widget.memoryLaneEnabled ? widget.onTimelineTap : null,
      ),
    );
  }
}
