import "dart:async";

import 'package:flutter/material.dart';
import 'package:photos/core/event_bus.dart';
import "package:photos/events/magic_sort_change_event.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/models/gallery_type.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/services/search_service.dart';
import 'package:photos/ui/viewer/actions/file_selection_overlay_bar.dart';
import 'package:photos/ui/viewer/gallery/gallery.dart';
import 'package:photos/ui/viewer/gallery/gallery_app_bar_widget.dart';
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";
import "package:photos/utils/file_sort_util.dart";

class MagicResultScreen extends StatefulWidget {
  // Files must be ordered from most to least relevant.
  final List<EnteFile> files;
  final String name;
  final String heroTag;
  final bool enableGrouping;
  final Map<String, int> fileIdToPosMap;

  static const GalleryType appBarType = GalleryType.magic;
  static const GalleryType overlayType = GalleryType.magic;

  const MagicResultScreen(
    this.files, {
    required this.name,
    this.enableGrouping = false,
    this.fileIdToPosMap = const {},
    this.heroTag = "",
    super.key,
  });

  @override
  State<MagicResultScreen> createState() => _MagicResultScreenState();
}

class _MagicResultScreenState extends State<MagicResultScreen> {
  final _selectedFiles = SelectedFiles();
  final _coverAppBarKey = GlobalKey();
  late final List<EnteFile> files;
  late final String? _coverHeroTag;
  late final StreamSubscription<MagicSortChangeEvent> _magicSortChangeEvent;
  late final Map<String, int> _relevance;
  bool _enableGrouping = false;

  @override
  void initState() {
    super.initState();
    files = List.of(widget.files);
    _coverHeroTag = files.isEmpty ? null : widget.heroTag + files.first.tag;
    _enableGrouping = widget.enableGrouping;
    _relevance = widget.fileIdToPosMap.isNotEmpty
        ? widget.fileIdToPosMap
        : relevanceOrder(files);
    // EXIF corrections can change dates without reordering the cached results.
    if (_enableGrouping) sortFilesByGalleryTime(files, relevance: _relevance);

    _magicSortChangeEvent = Bus.instance.on<MagicSortChangeEvent>().listen((
      event,
    ) {
      final recent = event.sortType == MagicSortType.mostRecent;
      if (recent == _enableGrouping) return;
      if (recent) {
        sortFilesByGalleryTime(files, relevance: _relevance);
      } else {
        files.sort(
          (a, b) => _relevance[a.localID]!.compareTo(_relevance[b.localID]!),
        );
      }
      setState(() => _enableGrouping = recent);
    });
  }

  @override
  void dispose() {
    _magicSortChangeEvent.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appBar = GalleryAppBarWidget.sliverConfig(
      MagicResultScreen.appBarType,
      widget.name,
      _selectedFiles,
      coverAppBarKey: _coverAppBarKey,
      cover: files.firstOrNull,
      coverHeroTag: _coverHeroTag,
      files: files,
      magicSortType: _enableGrouping
          ? MagicSortType.mostRecent
          : MagicSortType.mostRelevant,
    );
    final gallery = Gallery(
      key: ValueKey(_enableGrouping),
      appBar: appBar,
      asyncLoader: files.loadInRange,
      reloadEvent: SearchService.instance
          .resultUpdates(
            files,
            original: widget.files,
            semantic: true,
            relevance: _relevance,
            sortOnTime: _enableGrouping,
          )
          .map((event) {
            setState(() {});
            return event;
          }),
      tagPrefix: "${widget.heroTag}_files",
      selectedFiles: _selectedFiles,
      enableFileGrouping: _enableGrouping,
      initialFiles: files.isNotEmpty ? [files.first] : const [],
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
                  MagicResultScreen.overlayType,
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
