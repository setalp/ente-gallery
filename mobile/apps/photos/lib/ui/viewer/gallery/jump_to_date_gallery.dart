import 'package:ente_ui/components/loading_widget.dart';
import 'package:flutter/material.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/models/gallery_type.dart';
import 'package:photos/models/selected_files.dart';
import "package:photos/theme/ente_theme.dart";
import 'package:photos/ui/viewer/actions/file_selection_overlay_bar.dart';
import 'package:photos/ui/viewer/gallery/component/group/type.dart';
import 'package:photos/ui/viewer/gallery/gallery.dart';
import 'package:photos/ui/viewer/gallery/gallery_app_bar_widget.dart';
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";

class JumpToDateGallery extends StatefulWidget {
  final EnteFile fileToJumpTo;
  final String tagPrefix;

  static const GalleryType appBarType = GalleryType.searchResults;
  static const GalleryType overlayType = GalleryType.searchResults;

  const JumpToDateGallery({
    required this.fileToJumpTo,
    this.tagPrefix = "jump_to_date",
    super.key,
  });

  @override
  State<JumpToDateGallery> createState() => _JumpToDateGalleryState();
}

class _JumpToDateGalleryState extends State<JumpToDateGallery> {
  final _selectedFiles = SelectedFiles();
  final _minimumLoadTime = Future<void>.delayed(
    const Duration(milliseconds: 200),
  );
  bool _jumping = false;

  Future<FileLoadResult> _loadFiles(
    int start,
    int end, {
    int? limit,
    bool? asc,
  }) async {
    // The target may be outside the first page. Load the range once and
    // mask Gallery's initial scroll to the day before fading it in.
    final result = await FilesDB.instance.getHomeFiles(
      start,
      end,
      asc: asc,
      forDateJump: true,
    );
    if (limit != null) {
      await _minimumLoadTime;
      if (mounted) {
        setState(() => _jumping = true);
        Future<void>.delayed(const Duration(milliseconds: 300), () {
          if (mounted) setState(() => _jumping = false);
        });
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final appBar = GalleryAppBarWidget.sliverConfig(
      JumpToDateGallery.appBarType,
      "",
      _selectedFiles,
    );
    return GalleryBoundariesProvider(
      child: GalleryFilesState(
        child: Scaffold(
          body: AnimatedOpacity(
            opacity: _jumping ? 0 : 1,
            duration: _jumping
                ? Duration.zero
                : const Duration(milliseconds: 200),
            curve: Curves.easeOutQuad,
            child: SelectionState(
              selectedFiles: _selectedFiles,
              child: Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  Gallery(
                    appBar: appBar,
                    asyncLoader: _loadFiles,
                    loadingWidget: EnteLoadingWidget(
                      color: getEnteColorScheme(context).strokeMuted,
                    ),
                    reloadEvent: Bus.instance.on<LocalPhotosUpdatedEvent>(),
                    tagPrefix: widget.tagPrefix,
                    selectedFiles: _selectedFiles,
                    fileToJumpTo: widget.fileToJumpTo,
                    groupType: GroupType.day,
                  ),
                  FileSelectionOverlayBar(
                    JumpToDateGallery.overlayType,
                    _selectedFiles,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
