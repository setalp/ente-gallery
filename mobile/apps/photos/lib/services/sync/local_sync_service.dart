import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:logging/logging.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/cache/image_cache.dart";
import "package:photos/core/cache/thumbnail_in_memory_cache.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/common/conflict_algo.dart";
import "package:photos/db/device_files_db.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/backup_folders_updated_event.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/main.dart" show isProcessBg;
import "package:photos/models/file/file.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/app_lifecycle_service.dart";
import "package:photos/services/local_organization/local_organization_service.dart";
import "package:photos/services/machine_learning/ml_service.dart";
import "package:photos/services/sync/import/diff.dart";
import "package:photos/services/sync/import/local_assets.dart";
import "package:photos/services/sync/import/model.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:synchronized/synchronized.dart";
import "package:tuple/tuple.dart";

class LocalSyncService {
  final _logger = Logger("LocalSyncService");
  final _db = FilesDB.instance;
  late SharedPreferences _prefs;
  final Lock _lock = Lock();

  static const kDbUpdationTimeKey = "db_updation_time";
  static const kHasCompletedFirstImportKey = "has_completed_firstImport";

  LocalSyncService._privateConstructor();

  static final LocalSyncService instance =
      LocalSyncService._privateConstructor();

  Future<void> init(SharedPreferences preferences) async {
    _prefs = preferences;
    if (!AppLifecycleService.instance.isForeground) {
      await PhotoManager.setIgnorePermissionCheck(true);
    }
  }

  Future<void> sync({bool fullScan = true}) async {
    final hasAccess = AppLifecycleService.instance.isForeground
        ? (await permissionService.getPermissionState()).hasAccess
        : permissionService.hasGrantedPermissions();
    if (!hasAccess) {
      _logger.info("Skipping local sync since permission has not been granted");
      return;
    }
    return _importFiles(fullScan);
  }

  Future<void> _importFiles(bool fullScan) async {
    // A folder move must not race an import of its old paths.
    await _lock.synchronized(() async {
      final existing = await _db.getLocalFileRevisions();
      _logger.info("${existing.length} localIDs were discovered");

      final verified = <String, int>{};
      final syncStartTime = DateTime.now().microsecondsSinceEpoch;
      final lastDBUpdationTime = _prefs.getInt(kDbUpdationTimeKey) ?? 0;
      final startTime = DateTime.now().microsecondsSinceEpoch;
      if (lastDBUpdationTime != 0) {
        await _loadAndStoreDiff(
          existing,
          verified,
          fromTime: lastDBUpdationTime,
          toTime: syncStartTime,
        );
      } else {
        Bus.instance.fire(
          SyncStatusUpdate(SyncStatus.startedFirstGalleryImport),
        );
        var startTime = 0;
        var toYear = 2010;
        var toTime = DateTime(toYear).microsecondsSinceEpoch;
        while (toTime < syncStartTime) {
          await _loadAndStoreDiff(
            existing,
            verified,
            fromTime: startTime,
            toTime: toTime,
          );
          startTime = toTime;
          toYear++;
          toTime = DateTime(toYear).microsecondsSinceEpoch;
        }
        await _loadAndStoreDiff(
          existing,
          verified,
          fromTime: startTime,
          toTime: syncStartTime,
        );
      }
      final isFirstSync = !hasCompletedFirstImport();
      final foldersChanged = await _refreshDeviceFolders(isFirstSync);
      if (isFirstSync) {
        await _prefs.setBool(kHasCompletedFirstImportKey, true);
        _logger.info("first gallery import finished");
        Bus.instance.fire(
          SyncStatusUpdate(SyncStatus.completedFirstGalleryImport),
        );
      }
      if (fullScan || isFirstSync || foldersChanged) {
        await _syncAll(existing, verified);
      }
      final endTime = DateTime.now().microsecondsSinceEpoch;
      final duration = Duration(microseconds: endTime - startTime);
      _logger.info("Load took " + duration.inMilliseconds.toString() + "ms");
    });
    // Background tasks already run ML after sync. Never wait on ML during import.
    if (!isProcessBg &&
        hasGrantedMLConsent &&
        localSettings.isMLLocalIndexingEnabled) {
      // Suspended edits on an unavailable volume should not restart indexing.
      final localIDs = await OfflineFilesDB.instance.getLocalIdsForIntIds(
        await _db.pendingEditIds(),
      );
      if (await _db.hasAnyFile(localIDs: localIDs.values)) {
        MLService.instance.triggerML();
      }
    }
  }

  Future<bool> _refreshDeviceFolders(bool isFirstSync) async {
    final List<Tuple2<AssetPathEntity, String>> result =
        await getDeviceFolderWithCountAndCoverID();
    final bool hasUpdated = await _db.updateDeviceCoverWithCount(result);
    if (hasUpdated && !isFirstSync) {
      Bus.instance.fire(BackupFoldersUpdatedEvent());
    }
    return hasUpdated;
  }

  Future<void> _syncAll(
    Map<String, int?> existing,
    Map<String, int> verified,
  ) async {
    final stopwatch = EnteWatch("localSyncAll")..start();

    final (:paths, :ambiguousIDs) = await _db.getDevicePathMappings();
    final (localAssets, changed, added) = await getAllLocalAssets(
      existing,
      paths,
      ambiguousIDs: ambiguousIDs,
      revisions: verified,
      verifyIdentities: (ids) => _verifyIdentities(ids, verified, existing),
    );
    if (changed.isNotEmpty) {
      await _refreshModifiedFiles(changed);
    }

    final localDiffResult = await getDiffFromExistingImport(
      localAssets,
      existing.keys.toSet(),
      paths,
    );
    await _removeUnavailableFiles(
      localDiffResult.missingLocalIDs,
      LocalOrganizationService.instance,
    );
    final addedPaths = localDiffResult.newPathToLocalIDs;
    final removedPaths = localDiffResult.deletePathToLocalIDs;
    if (addedPaths.isNotEmpty) {
      await _db.insertPathIDToLocalIDMapping(addedPaths);
    }
    if (removedPaths.isNotEmpty) {
      await _db.deletePathIDToLocalIDMapping(removedPaths);
    }
    final newlyDiscoveredFiles = added.values.toList();
    if (added.isNotEmpty) {
      await _db.insertMultiple(
        newlyDiscoveredFiles,
        conflictAlgorithm: SqliteAsyncConflictAlgorithm.ignore,
      );
    }
    if (addedPaths.isNotEmpty ||
        removedPaths.isNotEmpty ||
        added.isNotEmpty ||
        changed.isNotEmpty) {
      final hasOnlyNewFiles =
          added.isNotEmpty &&
          changed.isEmpty &&
          removedPaths.isEmpty &&
          addedPaths.values.expand((ids) => ids).every(added.containsKey);
      Bus.instance.fire(
        LocalPhotosUpdatedEvent.fromImport(
          updatedFiles: [...changed, ...newlyDiscoveredFiles],
          newlyInsertedFiles: newlyDiscoveredFiles,
          source: "syncAllChange",
          hasOnlyNewFiles: hasOnlyNewFiles,
        ),
      );
    }

    _logger.info("syncAll took ${stopwatch.elapsed.inMilliseconds}ms ");
  }

  // Publish same-volume generation changes before an import can mistake
  // the new path for an edit. Trigger the follow-up scan outside this lock.
  Future<T> performMove<T>(
    Future<T> Function() move,
    Map<String, (int, int)> Function(T) revisions,
  ) => _lock.synchronized(() async {
    final result = await move();
    try {
      await _db.recordMovedRevisions(revisions(result));
    } catch (e, s) {
      _logger.warning("Could not record move revisions", e, s);
    }
    return result;
  });

  Future<void> removeUnavailableFiles(
    Set<String> ids,
    LocalOrganizationService organization,
  ) async {
    if (ids.isEmpty) return;
    await _lock.synchronized(() => _removeUnavailableFiles(ids, organization));
  }

  Future<void> _removeUnavailableFiles(
    Set<String> ids,
    LocalOrganizationService organization,
  ) async {
    // A move, restored photo or reused ID can make a scan snapshot stale.
    // Only remove index rows. Favorites survive permission or storage changes.
    final present = await organization.accessibleIDs(ids.toList());
    final deleted = await _db.deleteUnSyncedLocalFiles(
      ids.difference(present).toList(),
    );
    if (deleted.isNotEmpty) {
      Bus.instance.fire(
        LocalPhotosUpdatedEvent(
          deleted,
          type: EventType.deletedFromDevice,
          source: "localSync",
        ),
      );
    }
  }

  bool hasCompletedFirstImport() {
    return _prefs.getBool(kHasCompletedFirstImportKey) ?? false;
  }

  Future<void> _loadAndStoreDiff(
    Map<String, int?> existing,
    Map<String, int> verified, {
    required int fromTime,
    required int toTime,
  }) async {
    final Tuple2<List<LocalPathAsset>, List<EnteFile>> result =
        await getLocalPathAssetsAndFiles(fromTime, toTime);

    final List<EnteFile> files = result.item2;
    if (files.isNotEmpty) {
      final ids = files.map((file) => file.localID).nonNulls;
      for (final id in await _verifyIdentities(ids, verified, existing)) {
        existing.remove(id);
      }
      final added = <EnteFile>[];
      final changed = <EnteFile>[];
      for (final file in files) {
        final id = file.localID!;
        file.mediaRevision = verified[id];
        (existing.containsKey(id) ? changed : added).add(file);
        existing[id] = file.mediaRevision;
      }
      await _db.insertLocalAssets(result.item1);

      _logger.info(
        "Loaded ${files.length} photos from " +
            DateTime.fromMicrosecondsSinceEpoch(fromTime).toString() +
            " to " +
            DateTime.fromMicrosecondsSinceEpoch(toTime).toString(),
      );
      if (changed.isNotEmpty) await _refreshModifiedFiles(changed);
      await _db.insertMultiple(
        added,
        conflictAlgorithm: SqliteAsyncConflictAlgorithm.ignore,
      );
      _logger.info('Inserted ${added.length} out of ${files.length} files');
      Bus.instance.fire(
        LocalPhotosUpdatedEvent.fromImport(
          updatedFiles: files,
          newlyInsertedFiles: added,
          source: "loadedPhoto",
          hasOnlyNewFiles: changed.isEmpty,
        ),
      );
    }
    await _prefs.setInt(kDbUpdationTimeKey, toTime);
  }

  Future<Set<String>> _verifyIdentities(
    Iterable<String> ids,
    Map<String, int> revisions,
    Map<String, int?> existing,
  ) async {
    List<EnteFile>? deleted;
    try {
      return await OfflineFilesDB.instance.verifyIdentities(
        ids,
        revisions,
        existing,
        (replaced) async {
          // A replaced ID may have already left the index during an unmount.
          (deleted ??= []).addAll(
            await _db.deleteUnSyncedLocalFiles(replaced.toList()),
          );
        },
      );
    } finally {
      // Release the identity transaction before notifying readers, even when
      // a later chunk failed and earlier chunks already changed the index.
      if (deleted case final files?) await _invalidateReplacedFiles(files);
    }
  }

  Future<void> _invalidateReplacedFiles(List<EnteFile> deleted) async {
    FileLruCache.clearAll();
    ThumbnailInMemoryLruCache.clearAll();
    for (final file in deleted) {
      await deleteFileSystemEntityIfPresent(cachedThumbnailPath(file));
    }
    await memoriesCacheService.clearMemoriesCache();
    Bus.instance.fire(
      LocalPhotosUpdatedEvent(
        deleted,
        type: EventType.deletedFromDevice,
        source: "mediaIdentityChanged",
      ),
    );
    Bus.instance.fire(PeopleChangedEvent());
  }

  Future<void> _refreshModifiedFiles(List<EnteFile> files) async {
    FileLruCache.clearAll();
    final ids = await OfflineFilesDB.instance.getLocalIntIdsForLocalIds(
      files.map((file) => file.localID!),
    );
    await _db.refreshModifiedLocalFiles(files, ids);
  }
}
