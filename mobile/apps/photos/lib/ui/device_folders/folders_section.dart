import 'package:ente_components/ente_components.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/device_collection.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/module/metadata/local_file.dart';
import 'package:photos/services/device_folders/device_folder_service.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/ui/collections/device/device_folders_vertical_grid_view.dart';
import 'package:photos/ui/device_folders/folder_actions.dart';
import 'package:photos/ui/device_folders/folder_page.dart';
import 'package:photos/ui/viewer/file/no_thumbnail_widget.dart';
import 'package:photos/ui/viewer/file/thumbnail_widget.dart';
import 'package:photos/ui/viewer/gallery/empty_state.dart';

/// Physical-folder data and actions for the existing Ente folder grid/list.
class FoldersSection extends StatelessWidget {
  const FoldersSection({
    required this.query,
    required this.sortKey,
    required this.sortDirection,
    required this.viewType,
    this.leadingItemBuilder,
    this.isActive = true,
    super.key,
  });
  final String query;
  final AlbumSortKey sortKey;
  final AlbumSortDirection sortDirection;
  final AlbumViewType viewType;
  final bool isActive;
  final Widget Function(double? sideOfThumbnail)? leadingItemBuilder;

  Future<List<DeviceCollection>> _load() async {
    final folders = await DeviceFolderService.instance.list();
    return folders.map(DeviceCollection.fromFolder).toList();
  }

  @override
  Widget build(BuildContext context) => DeviceFolderVerticalGridSliver(
    isActive: isActive,
    searchQuery: query,
    sortKey: sortKey,
    sortDirection: sortDirection,
    albumViewType: viewType,
    leadingItemBuilder: leadingItemBuilder,
    loadCollections: _load,
    onOpen: (collection) => routeToPage(
      context,
      FolderPage(collection.folder!),
      useFadeTransition: true,
    ),
    matchesQuery: (collection, query) => collection.matchesQuery(query),
    coverBuilder: (collection, radius) => FolderCover(
      collection.name,
      collection.folder!.coverID,
      borderRadius: radius,
    ),
    emptyStateSliver: SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: EmptyState(text: context.strings.noResultsFound),
      ),
    ),
    errorBuilder: (error, retry) => SliverToBoxAdapter(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(folderError(context, error)),
          ),
          ButtonComponent(onTap: retry, label: context.strings.retry),
        ],
      ),
    ),
  );
}

class FolderCover extends StatefulWidget {
  const FolderCover(
    this.name,
    this.coverID, {
    this.borderRadius = 20,
    super.key,
  });
  final String name;
  final String? coverID;
  final double borderRadius;
  @override
  State<FolderCover> createState() => _FolderCoverState();
}

class _FolderCoverState extends State<FolderCover> {
  late Stream<EnteFile?> _cover = _load();

  Stream<EnteFile?> _load() {
    final id = widget.coverID;
    if (id == null) return Stream.value(null);
    // Queue edits during the initial lookup, just like a background refresh.
    return Stream<LocalPhotosUpdatedEvent?>.multi((events) {
      events.add(null);
      events.onCancel = Bus.instance
          .on<LocalPhotosUpdatedEvent>()
          .listen(events.add)
          .cancel;
    }).asyncExpand((event) {
      if (event == null || event.type == EventType.backgroundSync) {
        return _readCover(id).asStream();
      }
      // The parent resolves cover changes by date. EXIF cannot change pixels.
      if (event.isRemoval || event.isMetadataUpdate) return null;
      final update = event.updatedFiles
          .where((file) => file.localID == id)
          .firstOrNull;
      return update == null ? null : Stream.value(update);
    });
  }

  Future<EnteFile?> _readCover(String id) async {
    // MediaStore alone cannot distinguish edits that preserve the timestamp.
    try {
      final rows = await FilesDB.instance.getLocalFiles([id], limit: 1);
      if (rows.isNotEmpty) return rows.first;
    } catch (error) {
      Logger('FolderCover').fine('Local index unavailable', error);
    }
    final asset = await AssetEntity.fromId(id);
    return asset == null ? null : fileFromAsset(widget.name, asset);
  }

  @override
  void didUpdateWidget(FolderCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverID != widget.coverID) _cover = _load();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<EnteFile?>(
    stream: _cover,
    builder: (context, snapshot) {
      final file = snapshot.data;
      return file == null
          ? NoThumbnailWidget(
              borderRadius: widget.borderRadius,
              addBorder: false,
            )
          : ThumbnailWidget(file, shouldShowFavoriteIcon: false);
    },
  );
}
