import 'package:collection/collection.dart';
import "package:flutter/material.dart";
import "package:photos/core/event_bus.dart";
import 'package:photos/db/device_files_db.dart';
import "package:photos/db/files_db.dart";
import "package:photos/events/event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/models/device_collection.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file_load_result.dart";
import "package:photos/models/gallery_type.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/ui/viewer/actions/file_selection_overlay_bar.dart";
import "package:photos/ui/viewer/gallery/empty_state.dart";
import "package:photos/ui/viewer/gallery/gallery.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_widget.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";

class DeviceFolderPage extends StatefulWidget {
  final DeviceCollection deviceCollection;
  final String? coverHeroTag;
  final GalleryLoader? loader;
  final GalleryType galleryType;
  final String? subtitle;
  final List<Widget> Function({required bool onCover, Color? foregroundColor})?
  actionsBuilder;
  final Widget emptyState;
  final List<Stream<Event>>? forceReloadEvents;
  final bool isBusy;

  const DeviceFolderPage(
    this.deviceCollection, {
    this.coverHeroTag,
    this.loader,
    this.galleryType = GalleryType.localFolder,
    this.subtitle,
    this.actionsBuilder,
    this.emptyState = const EmptyState(),
    this.forceReloadEvents,
    this.isBusy = false,
    super.key,
  });

  @override
  State<DeviceFolderPage> createState() => _DeviceFolderPageState();
}

class _DeviceFolderPageState extends State<DeviceFolderPage> {
  final _selectedFiles = SelectedFiles();
  final _coverAppBarKey = GlobalKey();
  EnteFile? _cover;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _cover = widget.deviceCollection.thumbnail;
  }

  Future<FileLoadResult> _loadFiles(
    int creationStartTime,
    int creationEndTime, {
    int? limit,
    bool? asc,
  }) async {
    final generation = ++_loadGeneration;
    final result = widget.loader != null
        ? await widget.loader!(
            creationStartTime,
            creationEndTime,
            limit: limit,
            asc: asc,
          )
        : await FilesDB.instance.getFilesInDeviceCollection(
            widget.deviceCollection,
            creationStartTime,
            creationEndTime,
            limit: limit,
            asc: asc,
          );
    if (mounted && generation == _loadGeneration) {
      if (!result.hasMore && _selectedFiles.files.isNotEmpty) {
        _selectedFiles.retainFiles(result.files.toSet());
      }
      final files = asc == true ? result.files.reversed : result.files;
      final newest = files.firstOrNull?.galleryWallClock;
      // Use the same capture-time tie break as the Folders grid.
      final cover = minBy(
        files.takeWhile((f) => f.galleryWallClock == newest),
        (f) => f.localID ?? '',
      );
      setState(() => _cover = cover);
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final showCover =
        widget.galleryType == GalleryType.localFolder ||
        widget.galleryType == GalleryType.locationTag;
    final appBar = GalleryAppBarWidget.sliverConfig(
      widget.galleryType,
      widget.deviceCollection.name,
      _selectedFiles,
      coverAppBarKey: _coverAppBarKey,
      folderLoader: showCover ? widget.loader ?? _loadFiles : null,
      cover: showCover ? _cover : null,
      subtitle: widget.subtitle,
      actionsBuilder: widget.actionsBuilder,
      coverHeroTag:
          widget.coverHeroTag ?? "device_folder:${widget.deviceCollection.id}",
    );
    final gallery = Gallery(
      key: ValueKey("device_folder:${widget.deviceCollection.id}"),
      appBar: appBar,
      asyncLoader: _loadFiles,
      reloadEvent: Bus.instance.on<LocalPhotosUpdatedEvent>(),
      forceReloadEvents: widget.forceReloadEvents,
      emptyState: widget.emptyState,
      tagPrefix: "device_folder_files:${widget.deviceCollection.id}",
      galleryType: widget.galleryType,
      selectedFiles: _selectedFiles,
      header: const SizedBox.shrink(),
      initialFiles: _initialFiles,
    );
    return GalleryBoundariesProvider(
      child: GalleryFilesState(
        child: Scaffold(
          body: SelectionState(
            selectedFiles: _selectedFiles,
            child: Stack(
              alignment: Alignment.bottomCenter,
              children: [
                AbsorbPointer(absorbing: widget.isBusy, child: gallery),
                if (widget.isBusy)
                  const Align(
                    alignment: Alignment.topCenter,
                    child: LinearProgressIndicator(),
                  )
                else
                  FileSelectionOverlayBar(widget.galleryType, _selectedFiles),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _selectedFiles.dispose();
    super.dispose();
  }

  List<EnteFile>? get _initialFiles {
    final thumbnail = widget.deviceCollection.thumbnail;
    return thumbnail != null ? [thumbnail] : null;
  }
}
