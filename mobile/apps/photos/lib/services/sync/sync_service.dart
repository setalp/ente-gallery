import 'dart:async';
import 'dart:io';

import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/cache/image_cache.dart';
import 'package:photos/core/cache/thumbnail_in_memory_cache.dart';
import 'package:photos/core/errors.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/memories_changed_event.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/events/sync_status_update_event.dart';
import 'package:photos/main.dart' show isProcessBg;
import 'package:photos/service_locator.dart';
import 'package:photos/services/machine_learning/face_ml/person/person_service.dart';
import 'package:photos/services/sync/local_sync_service.dart';
import 'package:photos/services/sync/offline_import_metadata_service.dart';

/// As in Ente's AlbumRefreshCoordinator, requests during a pass share one
/// follow-up pass. A newly imported file may already be behind the cursor.
class SyncCoordinator<T> {
  SyncCoordinator(this._refresh);

  final Future<T> Function() _refresh;
  bool _running = false;
  Completer<T>? _pending;

  Future<T> request() {
    if (_running) return (_pending ??= Completer<T>()).future;
    _running = true;
    return _runPass();
  }

  Future<T> _runPass() async {
    try {
      return await _refresh();
    } finally {
      final pending = _pending;
      _pending = null;
      _running = false;
      if (pending != null) pending.complete(request());
    }
  }
}

class SyncService {
  final _logger = Logger("SyncService");
  late final _scans = SyncCoordinator(_runSync);
  late final _externalChanges = SyncCoordinator(_applyBackgroundChanges);
  final _metadata = SyncCoordinator(
    OfflineImportMetadataService.instance.processPendingFiles,
  );
  bool _fullScan = false;
  bool _observing = false;
  int? _dataVersion;
  SyncStatusUpdate? _lastSyncStatusEvent;
  bool _isInitialized = false;

  SyncService._privateConstructor();

  static final SyncService instance = SyncService._privateConstructor();

  Future<void> init() async {
    if (_isInitialized) return;
    Bus.instance.on<SyncStatusUpdate>().listen((event) {
      _lastSyncStatusEvent = event;
    });
    _isInitialized = true;
  }

  void _observeMedia() {
    _observing = true;
    final debouncer = Debouncer(const Duration(milliseconds: 500));
    PhotoManager.addChangeCallback((_) {
      debouncer.run(() async {
        await sync(fullScan: permissionService.hasGrantedLimitedPermissions());
      });
    });
    PhotoManager.startChangeNotify();
  }

  Future<bool> sync({bool fullScan = true}) {
    if (!_isInitialized) {
      _logger.warning("Sync requested before init, skipping");
      return Future.value(false);
    }
    _fullScan |= fullScan;
    return _scans.request();
  }

  Future<bool> _runSync() async {
    final fullScan = _fullScan;
    _fullScan = false;
    try {
      if (!isProcessBg &&
          !_observing &&
          permissionService.hasGrantedPermissions()) {
        _observeMedia();
      }
      if (_dataVersion == null) await refreshBackgroundChanges();
      await LocalSyncService.instance.sync(fullScan: fullScan);
      await refreshBackgroundChanges();
      if (Platform.isAndroid) {
        final processing = _metadata.request();
        if (isProcessBg) {
          await processing;
        } else {
          unawaited(
            processing.catchError((Object error, StackTrace stack) {
              _logger.warning("Metadata processing failed", error, stack);
            }),
          );
        }
      }
      if (_lastSyncStatusEvent != null &&
          _lastSyncStatusEvent!.status !=
              SyncStatus.completedFirstGalleryImport &&
          _lastSyncStatusEvent!.status != SyncStatus.completedBackup) {
        Bus.instance.fire(SyncStatusUpdate(SyncStatus.completedBackup));
      }
      return true;
    } on DeviceStorageFullError catch (e) {
      Bus.instance.fire(SyncStatusUpdate(SyncStatus.error, error: e));
      return false;
    } catch (e, stack) {
      _logger.severe("Local indexing failed", e, stack);
      Bus.instance.fire(SyncStatusUpdate(SyncStatus.error));
      rethrow;
    } finally {
      _lastSyncStatusEvent = null;
    }
  }

  SyncStatusUpdate? getLastSyncStatusEvent() => _lastSyncStatusEvent;

  Future<void> refreshBackgroundChanges() => _externalChanges.request();

  Future<void> _applyBackgroundChanges() async {
    if (isProcessBg) return;
    // Compare on the same writer connection. SQLite changes data_version only
    // for commits from other connections, whose events this engine missed.
    final db = await FilesDB.instance.sqliteAsyncDB;
    final row = await db.writeLock((tx) => tx.get('PRAGMA data_version'));
    final version = row['data_version'] as int;
    _dataVersion ??= version;
    if (version == _dataVersion) return;

    FileLruCache.clearAll();
    ThumbnailInMemoryLruCache.clearAll();
    if (PersonService.isInitialized) PersonService.instance.clearCache();
    await memoriesCacheService.clearMemoriesCache(fromDisk: false);
    Bus.instance.fire(LocalPhotosUpdatedEvent.backgroundSync());
    Bus.instance.fire(PeopleChangedEvent());
    Bus.instance.fire(MemoriesChangedEvent());
    _dataVersion = version;
  }
}
