import 'package:flutter/material.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/gallery_type.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/ui/viewer/actions/file_selection_overlay_bar.dart';
import "package:photos/ui/viewer/gallery/component/group/type.dart";
import 'package:photos/ui/viewer/gallery/gallery.dart';
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";

class HomeGalleryWidget extends StatelessWidget {
  final Widget? header;
  final Widget? footer;
  final SelectedFiles selectedFiles;
  final GroupType? groupType;

  const HomeGalleryWidget({
    super.key,
    this.header,
    this.footer,
    this.groupType,
    required this.selectedFiles,
  });

  Future<List<EnteFile>?> _resolveNewLocalFiles(
    LocalPhotosAddedEvent event,
  ) async {
    final files = event.updatedFiles;
    if (files.any(
      (file) =>
          file.localID == null ||
          file.creationTime == null ||
          file.modificationTime == null,
    )) {
      return null;
    }

    if (await FilesDB.instance.ordersByLocalDateTime()) {
      for (final file in files) {
        file.localDateTime = file.metadataWallClock;
      }
    }
    return files;
  }

  @override
  Widget build(BuildContext context) {
    final gallery = Gallery(
      asyncLoader: (creationStartTime, creationEndTime, {limit, asc}) =>
          FilesDB.instance.getHomeFiles(
            creationStartTime,
            creationEndTime,
            limit: limit,
            asc: asc,
          ),
      reloadEvent: Bus.instance.on<LocalPhotosUpdatedEvent>(),
      tagPrefix: "home_gallery",
      selectedFiles: selectedFiles,
      header: header,
      footer: footer,
      reloadDebounceTime: const Duration(seconds: 2),
      reloadDebounceExecutionInterval: const Duration(seconds: 5),
      priorityReloadDebounceTime: const Duration(milliseconds: 200),
      newLocalFilesResolver: _resolveNewLocalFiles,
      galleryType: GalleryType.homepage,
      groupType: groupType,
      showGallerySettingsCTA: true,
    );
    return GalleryBoundariesProvider(
      child: GalleryFilesState(
        child: SelectionState(
          selectedFiles: selectedFiles,
          child: Stack(
            alignment: Alignment.bottomCenter,
            children: [
              gallery,
              FileSelectionOverlayBar(GalleryType.homepage, selectedFiles),
            ],
          ),
        ),
      ),
    );
  }
}
