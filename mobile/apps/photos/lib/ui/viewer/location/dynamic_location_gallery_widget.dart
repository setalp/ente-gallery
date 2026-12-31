import "dart:math";

import "package:flutter/material.dart";
import "package:photos/core/constants.dart";
import "package:photos/db/files_db.dart";
import "package:photos/models/file_load_result.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/location_service.dart";
import "package:photos/settings/local_settings.dart";
import 'package:photos/states/location_state.dart';
import "package:photos/ui/viewer/gallery/gallery.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";

class DynamicLocationGalleryWidget extends StatefulWidget {
  final ValueNotifier<int?> memoriesCountNotifier;
  final String tagPrefix;
  const DynamicLocationGalleryWidget(
    this.memoriesCountNotifier,
    this.tagPrefix, {
    super.key,
  });

  @override
  State<DynamicLocationGalleryWidget> createState() =>
      _DynamicLocationGalleryWidgetState();
}

class _DynamicLocationGalleryWidgetState
    extends State<DynamicLocationGalleryWidget> {
  late final Future<FileLoadResult> fileLoadResult;

  @override
  void initState() {
    fileLoadResult = FilesDB.instance.fetchLocalFilesWithLocation(
      galleryLoadStartTime,
      galleryLoadEndTime,
    );
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    const galleryFilesLimit = 1000;
    final selectedRadius = InheritedLocationTagData.of(context).selectedRadius;
    final centerPoint = InheritedLocationTagData.of(context).centerPoint;
    Future<FileLoadResult> filterFiles() async {
      final FileLoadResult result = await fileLoadResult;
      if (!mounted) return FileLoadResult([], false);
      final copyOfFiles = filesInsideLocationTag(
        result.files,
        centerPoint,
        selectedRadius,
      );
      widget.memoriesCountNotifier.value = copyOfFiles.length;
      final limitedResults = copyOfFiles.take(galleryFilesLimit).toList();

      return FileLoadResult(limitedResults, result.hasMore);
    }

    return FutureBuilder(
      key: ValueKey((centerPoint, selectedRadius)),
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          return LayoutBuilder(
            builder: (context, constrains) {
              return SizedBox(
                height: _galleryHeight(
                  min(
                    (widget.memoriesCountNotifier.value ?? 0),
                    galleryFilesLimit,
                  ),
                  constrains.maxWidth,
                ),
                child: GalleryFilesState(
                  child: Gallery(
                    loadingWidget: const SizedBox.shrink(),
                    disableScroll: true,
                    asyncLoader:
                        (
                          creationStartTime,
                          creationEndTime, {
                          limit,
                          asc,
                        }) async {
                          return snapshot.data as FileLoadResult;
                        },
                    tagPrefix: widget.tagPrefix,
                    enableFileGrouping: false,
                    layoutTypeOverride: GalleryLayoutType.grid,
                    showSelectAll: false,
                  ),
                ),
              );
            },
          );
        } else {
          return const SizedBox.shrink();
        }
      },
      future: filterFiles(),
    );
  }

  double _galleryHeight(int fileCount, double widthOfGrid) {
    final photoGridSize = localSettings.getPhotoGridSize();
    final totalWhiteSpaceBetweenPhotos =
        galleryGridSpacing * (photoGridSize - 1);

    final thumbnailHeight =
        ((widthOfGrid - totalWhiteSpaceBetweenPhotos) / photoGridSize);

    final numberOfRows = (fileCount / photoGridSize).ceil();

    final galleryHeight =
        (thumbnailHeight * numberOfRows) +
        (galleryGridSpacing * (numberOfRows - 1));
    return galleryHeight + 120;
  }
}
