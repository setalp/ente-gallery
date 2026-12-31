import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:intl/intl.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/gallery_type.dart";
import "package:photos/models/ml/face/person.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/services/memory_lane/memory_lane_service.dart";
import "package:photos/services/search_service.dart";
import "package:photos/ui/viewer/actions/file_selection_overlay_bar.dart";
import "package:photos/ui/viewer/gallery/gallery.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_actions.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_widget.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";
import "package:photos/ui/viewer/people/memory_lane_page_v2.dart";
import "package:photos/ui/viewer/people/people_page.dart";
import "package:photos/ui/viewer/people/person_face_widget.dart";
import "package:photos/ui/viewer/people/save_or_edit_person.dart";
import "package:photos/ui/viewer/people/save_person_banner.dart";
import "package:photos/utils/file_sort_util.dart";

class ClusterPage extends StatefulWidget {
  final List<EnteFile> searchResult;
  final bool enableGrouping;
  final String tagPrefix;
  final String? coverHeroTag;
  final String clusterID;
  final PersonEntity? personID;
  final VoidCallback? onFilesChanged;

  static const GalleryType appBarType = GalleryType.cluster;
  static const GalleryType overlayType = GalleryType.cluster;

  const ClusterPage(
    this.searchResult, {
    this.enableGrouping = true,
    this.tagPrefix = "",
    this.coverHeroTag,
    required this.clusterID,
    this.personID,
    this.onFilesChanged,
    super.key,
  });

  @override
  State<ClusterPage> createState() => _ClusterPageState();
}

class _ClusterPageState extends State<ClusterPage> {
  final _selectedFiles = SelectedFiles();
  final _coverAppBarKey = GlobalKey();
  late List<EnteFile> files;
  late final ValueNotifier<Set<String>> _timelineNotifier;
  late final VoidCallback _timelineListener;

  @override
  void initState() {
    super.initState();
    files = List<EnteFile>.from(widget.searchResult);
    sortFilesByGalleryTime(files);
    _timelineNotifier = MemoryLaneService.instance.readyPersonIds;
    _timelineListener = () {
      if (mounted) setState(() {});
    };
    _timelineNotifier.addListener(_timelineListener);
    if (widget.personID == null) {
      unawaited(
        MemoryLaneService.instance.ensureTimelineReachability(
          widget.clusterID,
          isCluster: true,
        ),
      );
    }
  }

  @override
  void dispose() {
    _selectedFiles.dispose();
    _timelineNotifier.removeListener(_timelineListener);
    super.dispose();
  }

  bool get _memoryLaneReady =>
      widget.personID == null &&
      MemoryLaneService.instance.hasReadyTimelineSync(
        widget.clusterID,
        isCluster: true,
      );

  Future<void> _handleSavePerson() async {
    final result = await routeToPage(
      context,
      SaveOrEditPerson(widget.clusterID),
    );
    if (mounted && result is PersonEntity) {
      unawaited(
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => PeoplePage(person: result, searchResult: null),
          ),
        ),
      );
    }
  }

  Future<void> _openMemoryLanePage() async {
    if (_memoryLaneReady) {
      await openMemoryLanePage(
        context,
        personId: widget.clusterID,
        person: null,
        isCluster: true,
      );
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final appBar = GalleryAppBarWidget.sliverConfig(
      ClusterPage.appBarType,
      context.strings.memoryCount(
        count: files.length,
        formattedCount: NumberFormat().format(files.length),
      ),
      _selectedFiles,
      coverAppBarKey: _coverAppBarKey,
      coverHeroTag: widget.coverHeroTag,
      files: files,
      coverWidget: files.isEmpty
          ? null
          : PersonFaceWidget(
              clusterID: widget.clusterID,
              cachedPixelWidth:
                  (MediaQuery.sizeOf(context).width *
                          MediaQuery.devicePixelRatioOf(context))
                      .ceil(),
            ),
      actionsBuilder: ({required onCover, foregroundColor}) {
        if (!_memoryLaneReady) return [];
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
                value: _openMemoryLanePage,
                label: context.strings.facesTimelineAppBarTitle,
                leadingWidget: const HugeIcon(
                  icon: HugeIcons.strokeRoundedSparkles,
                  size: IconSizes.small,
                ),
              ),
            ],
            onSelected: (action) => action(),
          ),
        ];
      },
    );
    final gallery = Gallery(
      appBar: appBar,
      asyncLoader: (start, end, {limit, asc}) async {
        // The cover and count use the full cluster, including newly indexed files.
        final result = await SearchService.instance.localFaceFiles(
          widget.clusterID,
          start,
          end,
          asc: asc,
        );
        if (mounted) {
          if (_selectedFiles.files.isNotEmpty) {
            _selectedFiles.retainFiles(result.files.toSet());
          }
          if (files.length != result.files.length) {
            widget.onFilesChanged?.call();
          }
          setState(() => files = result.files);
        }
        return result;
      },
      reloadEvent: Bus.instance.on<LocalPhotosUpdatedEvent>(),
      forceReloadEvents: [Bus.instance.on<PeopleChangedEvent>()],
      tagPrefix: widget.tagPrefix + widget.tagPrefix,
      selectedFiles: _selectedFiles,
      enableFileGrouping: widget.enableGrouping,
      initialFiles: files,
      header: widget.personID == null && files.isNotEmpty
          ? SavePersonBanner(
              faceWidget: PersonFaceWidget(clusterID: widget.clusterID),
              text: context.strings.savePerson,
              subText: context.strings.findThemQuickly,
              onTap: _handleSavePerson,
            )
          : null,
    );
    return GalleryBoundariesProvider(
      child: GalleryFilesState(
        child: Scaffold(
          body: SelectionState(
            selectedFiles: _selectedFiles,
            child: Stack(
              alignment: Alignment.bottomCenter,
              children: [
                gallery,
                FileSelectionOverlayBar(
                  ClusterPage.overlayType,
                  _selectedFiles,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
