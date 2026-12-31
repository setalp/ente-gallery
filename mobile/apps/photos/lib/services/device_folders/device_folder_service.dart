import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/cache/image_cache.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/device_files_db.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/local_date_time.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/module/metadata/asset_date_times.dart';
import 'package:photos/module/metadata/local_file.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/services/sync/import/local_assets.dart';
import 'package:photos/services/sync/local_sync_service.dart';
import 'package:photos/services/sync/sync_service.dart';
import 'package:photos/utils/file_sort_util.dart';

export 'package:ente_photos_platform/src/device_folders.dart';

class DeviceFolderService {
  DeviceFolderService({
    DeviceFoldersClient? client,
    Future<void> Function()? onChanged,
    LocalOrganizationService? organization,
    Future<Map<String, int>> Function(List<String>)? indexedCreationTimes,
    bool observeMedia = false,
  }) : client = client ?? DeviceFoldersClient.instance,
       _onChanged = onChanged ?? _refreshIndex,
       _organization = organization ?? LocalOrganizationService.instance,
       _indexedCreationTimes =
           indexedCreationTimes ?? FilesDB.instance.getLocalCreationTimes {
    if (observeMedia) {
      // The process-wide service shares the initial page and full gallery load.
      Bus.instance.on<LocalPhotosUpdatedEvent>().listen((event) {
        // Metadata can change the newest photo, but never folder membership.
        if (!event.isMetadataUpdate) {
          _datesKey = null;
          _dates = null;
        }
        if (event.affectsFolderCovers) _covers = {};
      });
    }
  }
  static final instance = DeviceFolderService(observeMedia: true);
  static final _logger = Logger('DeviceFolders');
  final DeviceFoldersClient client;
  String? _datesKey;
  Map<String, MediaFolder> _covers = {};
  Future<({List<FolderAssetDate> native, Map<String, int> indexed})>? _dates;

  final Future<void> Function() _onChanged;
  final LocalOrganizationService _organization;
  final Future<Map<String, int>> Function(List<String>) _indexedCreationTimes;

  Future<List<MediaFolder>> list({List<String>? destinationFor}) async {
    final cached = _covers;
    final revision = cached.values.firstOrNull?.revision;
    final folders = destinationFor == null
        ? await client.list(revision: revision)
        : await client.destinations(destinationFor, revision: revision);
    final ids = folders.expand((f) => f.assetDates.map((a) => a.id)).toList();
    Map<String, int> indexed = {};
    if (ids.isNotEmpty) {
      try {
        indexed = await _indexedCreationTimes(ids);
      } catch (e, s) {
        // MediaStore browsing remains available while the local index opens.
        _covers = {};
        _logger.warning(
          'Using media dates while the index is unavailable',
          e,
          s,
        );
      }
    }
    final result = folders.map((folder) {
      if (folder.assetDates.isEmpty) {
        final previous = cached[folder.id];
        if (previous == null ||
            folder.count == 0 ||
            previous.revision != folder.revision) {
          return folder;
        }
        return folder.withCover(previous.coverID, previous.newestPhotoTime);
      }
      String? cover;
      int? newest;
      for (final date in folder.assetDates) {
        final time = _creationTime(date, indexed);
        if (newest == null ||
            time > newest ||
            (time == newest && date.id.compareTo(cover!) < 0)) {
          cover = date.id;
          newest = time;
        }
      }
      return folder.withCover(cover, newest ?? 0);
    }).toList();
    // Don't publish stale covers if the index changed during the query.
    if (identical(_covers, cached)) {
      _covers = {
        for (final item in result)
          if (item.revision?.isNotEmpty == true) item.id: item,
      };
    }
    return result;
  }

  Future<Map<String, int>> creationTimes(MediaFolder folder) async {
    final native = await client.assetDates(folder: folder);
    final indexed = await _indexedCreationTimes(
      native.map((date) => date.id).toList(),
    );
    return {for (final date in native) date.id: _creationTime(date, indexed)};
  }

  static int _creationTime(FolderAssetDate date, Map<String, int> indexed) =>
      indexed[date.id] ?? phoneWallClock(_fallbackDates(date).creationTime);

  static AssetDateTimes _fallbackDates(FolderAssetDate date) =>
      resolveAssetDateTimes(
        AssetEntity(
          id: date.id,
          typeInt: 1,
          width: 0,
          height: 0,
          title: date.title,
          createDateSecond: date.createdSeconds,
          modifiedDateSecond: date.modifiedSeconds,
        ),
      );

  static Future<void> _refreshIndex() async {
    Bus.instance.fire(LocalPhotosUpdatedEvent([], source: 'folder_transfer'));
    try {
      await SyncService.instance.sync();
    } finally {
      Bus.instance.fire(
        LocalPhotosUpdatedEvent([], source: 'folder_transfer_complete'),
      );
    }
  }

  Future<MediaFolder> create(
    String name, {
    String volume = 'external_primary',
  }) async {
    final folder = await client.create(name, volume: volume);
    Bus.instance.fire(LocalPhotosUpdatedEvent([], source: 'folder_created'));
    return folder;
  }

  Future<FolderTransferResult> transfer(
    Map<String, String?> identities,
    MediaFolder folder, {
    required bool copy,
  }) async {
    Future<FolderTransferResult> transferFiles() =>
        client.transfer(identities, folder, copy: copy);
    final result = copy
        ? await transferFiles()
        : await LocalSyncService.instance.performMove<FolderTransferResult>(
            transferFiles,
            (result) => result.movedRevisions,
          );
    if (result.transferred.isNotEmpty || result.retainedCopies.isNotEmpty) {
      final moved = {
        if (!copy)
          for (final entry in result.transferred.entries)
            if (entry.key != entry.value) entry.key,
      };
      await _afterMutation(moved, recoverMoves: moved.isNotEmpty);
    }
    return result;
  }

  Future<FolderMutationResult> mutate(FolderMutationPreview preview) async {
    final result = preview.action == 'rename'
        ? await LocalSyncService.instance.performMove<FolderMutationResult>(
            () => client.mutate(preview),
            (result) => result.movedRevisions,
          )
        : await client.mutate(preview);
    if (result.completed && result.directoryRemoved) {
      await ritualsService.recoverFolderChanges();
    }
    // A partial rename can create a folder or retain a copy even if no move completed.
    if (!result.cancelled) {
      // Renames may keep the old ID. Only a native move receipt proves it changed.
      await _afterMutation(
        preview.action == 'trash' ? result.affectedIDs.toSet() : {},
        recoverMoves: preview.action == 'rename',
      );
    }
    return result;
  }

  Future<void> _afterMutation(
    Set<String> removed, {
    required bool recoverMoves,
  }) async {
    // Same-volume moves and renames preserve media IDs but change file paths.
    FileLruCache.clearAll();
    // A failed index refresh must never turn native success into a reported failure.
    try {
      if (recoverMoves) {
        await reconcileCompletedMoves(moved: removed);
      } else {
        await _removeFromIndex(removed);
      }
    } catch (e, s) {
      _logger.warning('Could not reconcile folder changes', e, s);
    }
    try {
      await _onChanged();
    } catch (e, s) {
      _logger.warning('Could not refresh folder index', e, s);
    }
  }

  Future<void> reconcileCompletedMoves({Set<String> moved = const {}}) async {
    var moves = <CompletedFolderMove>[];
    try {
      moves = await client.completedMoves();
    } finally {
      // Even if the journal is unavailable, the transfer result confirms moves.
      await _removeFromIndex({
        ...moved,
        for (final move in moves)
          if (move.sourceID != move.destinationID) move.sourceID,
      });
    }
    if (moves.isEmpty) return;
    final acknowledged = await _organization.applyCompletedMoves(
      moves,
      keys: OfflineFilesDB.instance,
    );
    if (acknowledged.isNotEmpty) await client.acknowledgeMoves(acknowledged);
  }

  Future<void> _removeFromIndex(Set<String> removed) =>
      LocalSyncService.instance.removeUnavailableFiles(removed, _organization);

  Future<FileLoadResult> loadFiles(
    int start,
    int end, {
    MediaFolder? folder,
    List<String>? ids,
    int? limit,
    bool? asc,
  }) async {
    assert((folder == null) != (ids == null));
    final key = folder?.id ?? ids!.join(',');
    if (_datesKey != key || _dates == null) {
      _datesKey = key;
      _dates = () async {
        final native = await client.assetDates(folder: folder, ids: ids);
        return (
          native: native,
          indexed: await _indexedCreationTimes(
            native.map((date) => date.id).toList(),
          ),
        );
      }();
    }
    final ({List<FolderAssetDate> native, Map<String, int> indexed}) dates;
    try {
      dates = await _dates!;
    } catch (_) {
      _datesKey = null;
      _dates = null;
      rethrow;
    }
    final order = asc == true ? 1 : -1;
    final fallback = <({String id, int created, int modified})>[];
    for (final date in dates.native) {
      if (dates.indexed.containsKey(date.id)) continue;
      final resolved = _fallbackDates(date);
      if (resolved.creationTime >= start && resolved.creationTime <= end) {
        fallback.add((
          id: date.id,
          created: phoneWallClock(resolved.creationTime),
          modified: resolved.modificationTime,
        ));
      }
    }
    fallback.sort((a, b) {
      final result = a.created.compareTo(b.created);
      return order * (result == 0 ? a.modified.compareTo(b.modified) : result);
    });
    final indexed = await FilesDB.instance.getLocalFilesPage(
      dates.indexed.keys.toList(),
      start,
      end,
      limit: limit,
      asc: asc,
    );
    final files = indexed.files;
    final hasMore =
        indexed.hasMore ||
        (limit != null && files.length + fallback.length > limit);
    if (fallback.isNotEmpty) {
      final page = limit == null ? fallback : fallback.take(limit);
      final assets = await loadLocalAssetsById(page.map((date) => date.id));
      for (final date in page) {
        final asset = assets[date.id];
        if (asset != null) files.add(fileFromAsset(folder?.name ?? '', asset));
      }
      sortFilesByGalleryTime(files, ascending: asc ?? false);
    }
    if (limit != null && files.length > limit) {
      files.removeRange(limit, files.length);
    }
    if (folder != null) {
      for (final file in files) {
        file.deviceFolder = folder.name;
      }
    }
    return FileLoadResult(files, hasMore);
  }
}
