import "dart:async";
import "dart:io" show File;

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/cupertino.dart";
import "package:flutter/foundation.dart" show kDebugMode;
import "package:logging/logging.dart";
import "package:path_provider/path_provider.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/memories_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/memories_changed_event.dart";
import "package:photos/events/memories_setting_changed.dart";
import "package:photos/events/memory_seen_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/locale.dart";
import "package:photos/main.dart" show isIOSBackgroundRefresh, isProcessBg;
import "package:photos/models/file/file.dart";
import "package:photos/models/memories/memories_cache.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/models/memories/memory_spec.dart";
import "package:photos/models/memories/people_memory.dart";
import "package:photos/models/memories/smart_memory.dart";
import "package:photos/models/memories/smart_memory_constants.dart";
import "package:photos/models/memories/special_memory.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/app_lifecycle_service.dart";
import "package:photos/services/language_service.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/services/memories/memory_sources.dart"
    show getVisibleMemoryFiles;
import "package:photos/services/notification_service.dart";
import "package:photos/services/sync/local_sync_service.dart";
import "package:photos/ui/home/memories/all_memories_page.dart";
import "package:photos/utils/cache_util.dart";
import "package:photos/utils/ml_util.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:synchronized/synchronized.dart";

class MemoriesCacheService {
  static const _lastMemoriesCacheUpdateTimeKey = "lastMemoriesCacheUpdateTime";
  static const _lastBackgroundUpdateKey = "memories.backgroundUpdate_offline";
  static const _invalidatedAtKey = "memories.invalidatedAt_offline";
  static const _showAnyMemoryKey = "memories.enabled";
  static const _shouldUpdateCacheKey = "memories.shouldUpdateCache";
  static const _unwatchedSessionsKey = "memories.unwatchedSessions";
  static const _unwatchedSessionsBeforeRefresh = 3;
  static const _minCacheAgeBeforeUnwatchedRefresh = Duration(days: 1);
  static const _minTimeAwayForNewSession = Duration(minutes: 30);
  static const _minSessionDuration = Duration(seconds: 20);
  static const _tripMemoryCarryForwardLimit = kTripSurfaceSlots;

  // Avoid competing with other startup work.
  static const _kCacheUpdateDelay = Duration(seconds: 20);

  final SharedPreferences _prefs;
  static final Logger _logger = Logger("MemoriesCacheService");

  MemoriesDB get _memoriesDB => MemoriesDB.localGalleryInstance;

  List<SmartMemory>? _cachedMemories;
  List<SmartMemory>? get currentMemoriesSync => _cachedMemories;
  bool _reloadPending = false;
  bool _shouldUpdate = false;
  bool _pendingInitialOfflineCacheUpgrade = false;
  bool _isRunningDeferredInitialOfflineCacheUpgrade = false;
  final _localImportDebouncer = Debouncer(
    const Duration(milliseconds: 250),
    executionInterval: const Duration(seconds: 4),
  );

  Timer? _sessionCountTimer;

  final _memoriesUpdateLock = Lock();
  final _memoriesGetLock = Lock();

  MemoriesCacheService(this._prefs) {
    _logger.info("MemoriesCacheService constructor");

    Future.delayed(_kCacheUpdateDelay, () {
      _checkIfTimeToUpdateCache();
      // Schedule independently of ML so non-ML memories also refresh.
      unawaited(updateCache());
      _memoriesDB.clearMemoriesSeenBeforeTime(
        DateTime.now()
            .subtract(kMemoriesUpdateFrequency)
            .microsecondsSinceEpoch,
      );
    });

    Bus.instance.on<PeopleChangedEvent>().listen((event) {
      if (event.mayChangeMembership) {
        _invalidateResidentCards((m) => m is PeopleMemory);
      }
    });
    Bus.instance.on<LocalPhotosUpdatedEvent>().listen((event) {
      if (event.isRemoval) {
        unawaited(_invalidateDeletedFiles(event.updatedFiles));
      } else if (event.affectsSemanticResults &&
          !event.isMetadataUpdate &&
          event.updatedFiles.isNotEmpty) {
        _invalidateResidentCards(
          (m) =>
              _needsMl(m) &&
              m.memories.any(
                (item) => event.affectsContentOf(item.file.localID),
              ),
        );
      }
      if (_pendingInitialOfflineCacheUpgrade &&
          event.isMetadataUpdate &&
          LocalSyncService.instance.hasCompletedFirstImport()) {
        unawaited(
          _runDeferredInitialOfflineCacheUpgrade(trigger: event.source),
        );
      }

      final hasLoadedEmptyMemories = _cachedMemories?.isEmpty ?? false;
      if (!hasLoadedEmptyMemories) {
        return;
      }
      if (enableSmartMemories) queueUpdateCache();
      _localImportDebouncer.run(() async {
        // The first scan arrives in batches. Show quick memories as soon as
        // files exist, rather than waiting for the startup timer or an ML run.
        try {
          if (!showAnyMemories) return;
          await _memoriesGetLock.synchronized(() async {
            if (_cachedMemories?.isNotEmpty ?? false) return;
            _cachedMemories = null;
            await _calculateRegularFillers();
          });
          if (enableSmartMemories &&
              LocalSyncService.instance.hasCompletedFirstImport()) {
            await updateCache();
          }
        } catch (e, s) {
          _logger.warning(
            'Could not refresh memories during local import',
            e,
            s,
          );
        }
      });
    });

    Bus.instance.on<SyncStatusUpdate>().listen((event) {
      if (event.status != SyncStatus.completedFirstGalleryImport) {
        return;
      }
      unawaited(
        _runDeferredInitialOfflineCacheUpgrade(
          trigger: "completedFirstGalleryImport",
        ),
      );
    });
  }

  String get _lastCacheUpdateKey =>
      "${_lastMemoriesCacheUpdateTimeKey}_offline";

  String get _shouldUpdateKey => "${_shouldUpdateCacheKey}_offline";

  int get lastMemoriesCacheUpdateTime {
    return _prefs.getInt(_lastCacheUpdateKey) ?? 0;
  }

  int get _invalidatedAt => _prefs.getInt(_invalidatedAtKey) ?? 0;

  bool get _diskCacheInvalid => _invalidatedAt > lastMemoriesCacheUpdateTime;

  bool get showAnyMemories {
    return _prefs.getBool(_showAnyMemoryKey) ?? true;
  }

  Future<void> setShowAnyMemories(bool value) async {
    await _prefs.setBool(_showAnyMemoryKey, value);
    Bus.instance.fire(MemoriesSettingChanged());
    if (!value) {
      await Future.wait([_clearAllScheduledOnThisDayNotifications()]);
    } else {
      queueUpdateCache();
    }
  }

  bool get enableSmartMemories => localSettings.isSmartMemoriesEnabled;

  void _checkIfTimeToUpdateCache() {
    if (!enableSmartMemories) {
      return;
    }
    _shouldUpdate = _prefs.getBool(_shouldUpdateKey) ?? _shouldUpdate;
    if (_diskCacheInvalid || _timeToUpdateCache()) {
      queueUpdateCache();
    }
  }

  bool _timeToUpdateCache() {
    return lastMemoriesCacheUpdateTime <
        DateTime.now()
            .subtract(kMemoriesUpdateFrequency)
            .microsecondsSinceEpoch;
  }

  int get _unwatchedSessions => _prefs.getInt(_unwatchedSessionsKey) ?? 0;

  void onAppOpened() {
    _sessionCountTimer?.cancel();
    final timeAway = AppLifecycleService.instance.foregroundedAt.difference(
      DateTime.fromMicrosecondsSinceEpoch(
        AppLifecycleService.instance.getLastAppOpenTime(),
      ),
    );
    if (timeAway < _minTimeAwayForNewSession) {
      return;
    }
    _sessionCountTimer = Timer(_minSessionDuration, () async {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      await _prefs.setInt(_unwatchedSessionsKey, _unwatchedSessions + 1);
      await updateCache();
    });
  }

  void onMemoriesOpened() {
    _sessionCountTimer?.cancel();
    if (_prefs.containsKey(_unwatchedSessionsKey)) {
      unawaited(_prefs.remove(_unwatchedSessionsKey));
    }
  }

  bool _shouldRefreshUnwatchedMemories() {
    final cacheAge = DateTime.now().difference(
      DateTime.fromMicrosecondsSinceEpoch(lastMemoriesCacheUpdateTime),
    );
    return _unwatchedSessions >= _unwatchedSessionsBeforeRefresh &&
        cacheAge >= _minCacheAgeBeforeUnwatchedRefresh &&
        cacheAge < kMemoriesUpdateFrequency;
  }

  Future markMemoryAsSeen(Memory memory, bool lastInList) async {
    memory.markSeen();
    onMemoriesOpened();
    final localId = memory.file.localID;
    int? seenTimeKey;
    if (localId != null && localId.isNotEmpty) {
      seenTimeKey = _localIdToIntIdCache[localId] ??= await OfflineFilesDB
          .instance
          .getOrCreateLocalIntId(localId);
    }
    await _memoriesDB.markMemoryAsSeen(
      memory,
      DateTime.now().microsecondsSinceEpoch,
      seenTimeKey: seenTimeKey,
    );
    final cached = _cachedMemories;
    if (cached != null && seenTimeKey != null) {
      for (final smartMemory in cached) {
        for (final mem in smartMemory.memories) {
          if (mem.file.localID == localId) mem.markSeen();
        }
      }
    }
    if (lastInList) Bus.instance.fire(MemorySeenEvent());
  }

  void queueUpdateCache() {
    _shouldUpdate = true;
    _prefs.setBool(_shouldUpdateKey, true).ignore();
  }

  // Recheck membership and pending edits when the displayed cards change.
  void _invalidateResidentCards(bool Function(SmartMemory) affected) {
    if (!(_cachedMemories?.any(affected) ?? _memoriesUpdateLock.locked)) {
      return;
    }
    _reloadPending = true;
    Bus.instance.fire(MemoriesChangedEvent());
  }

  Future<void> _invalidateDeletedFiles(List<EnteFile> deletedFiles) async {
    final localIds = deletedFiles
        .map((file) => file.localID)
        .nonNulls
        .where((id) => id.isNotEmpty)
        .toSet();
    if (localIds.isEmpty) return;
    // The viewer shares these frames and can prune them during the ID lookup.
    bool deleted(Memory frame) => localIds.contains(frame.file.localID);
    var changed =
        _cachedMemories?.any((card) => card.memories.any(deleted)) ?? false;
    final ids = await OfflineFilesDB.instance.ensureLocalIntIds(localIds);
    _localIdToIntIdCache.addAll(ids);
    await _memoriesUpdateLock.synchronized(() async {
      final current = _cachedMemories;
      if (current != null) {
        for (final card in current) {
          final before = card.memories.length;
          card.memories.removeWhere(deleted);
          if (before != card.memories.length) changed = true;
        }
        if (changed) {
          _cachedMemories = current.where((m) => m.isShowable).toList();
        }
      }
      try {
        if (await _pruneFiles(ids.values.toSet())) changed = true;
      } catch (e, s) {
        _logger.warning("Could not remove deleted files from memories", e, s);
        queueUpdateCache();
      }
      if (changed) await _notifyCacheChanged();
    });
  }

  // Prune before acknowledging the ML queue, even if indexing stops here.
  Future<void> removeEditedFiles(List<int> ids) =>
      _memoriesUpdateLock.synchronized(() async {
        final edited = ids.toSet();
        final changed = await _pruneFiles(edited, mlOnly: true);
        bool affected(SmartMemory card) =>
            _needsMl(card) &&
            card.memories.any(
              (m) => edited.contains(_localIdToIntIdCache[m.file.localID]),
            );
        if (changed ||
            isProcessBg ||
            (_cachedMemories?.any(affected) ?? false)) {
          _reloadPending = true;
          await _notifyCacheChanged();
        }
      });

  Future<bool> _pruneFiles(Set<int> ids, {bool mlOnly = false}) async {
    final cache = await _readCacheFromDisk();
    if (cache == null) return false;
    final emptied = <ToShowMemory>{};
    var changed = false;
    for (final card in cache.toShowMemories) {
      if (mlOnly && !_requiresMl(card)) continue;
      final before = card.fileLocalIntIDs.length;
      card.fileLocalIntIDs.removeWhere(ids.contains);
      if (before == card.fileLocalIntIDs.length) continue;
      changed = true;
      if (card.fileLocalIntIDs.isEmpty) emptied.add(card);
    }
    if (!changed) return false;
    cache.toShowMemories.removeWhere(emptied.contains);
    await _writeCache(cache);
    for (final card in emptied) {
      await NotificationService.instance.clearAllScheduledNotifications(
        containingPayload: card.id,
        logLines: false,
      );
    }
    return true;
  }

  bool _shouldDeferInitialOfflineCacheUpgrade() {
    return !LocalSyncService.instance.hasCompletedFirstImport();
  }

  Future<void> _runDeferredInitialOfflineCacheUpgrade({
    required String trigger,
  }) async {
    if (!_pendingInitialOfflineCacheUpgrade ||
        _isRunningDeferredInitialOfflineCacheUpgrade) {
      return;
    }

    _isRunningDeferredInitialOfflineCacheUpgrade = true;
    try {
      _logger.info(
        "Running deferred initial offline memories cache upgrade after $trigger",
      );
      await updateCache(forced: true);
    } catch (e, s) {
      _logger.warning("Could not read the initial memories cache", e, s);
      queueUpdateCache();
    } finally {
      _isRunningDeferredInitialOfflineCacheUpgrade = false;
      Bus.instance.fire(MemoriesChangedEvent());
    }
  }

  static bool _mlType(MemoryType type) =>
      type == MemoryType.people || type == MemoryType.clip;

  static bool _needsMl(SmartMemory memory) =>
      _mlType(memory.type) || (memory is SpecialMemory && memory.needsMl);

  // A worker sends no deleted IDs. Check only the open viewer's files and
  // keep date-based cards available while face analysis is pending.
  static Future<Set<String>> refreshViewerCards(
    List<SmartMemory> cards,
    LocalPhotosUpdatedEvent event,
  ) async {
    final background = event.type == EventType.backgroundSync;
    final affected = background ? cards : cards.where(_needsMl);
    try {
      final ids = await OfflineFilesDB.instance.getLocalIntIdsForLocalIds(
        affected
            .expand((m) => m.memories)
            .map((m) => m.file.localID)
            .nonNulls
            .where(event.affectsContentOf),
      );
      if (!background && ids.isEmpty) return {};
      final files = await getVisibleMemoryFiles(
        ids.values,
        requireIndexed: false,
      );
      final pending = await FilesDB.instance.pendingEditIds(ids.values);
      bool unavailable(Memory frame) {
        final file = files[ids[frame.file.localID]];
        return file == null || file.generatedID != frame.file.generatedID;
      }

      bool edited(Memory frame) {
        final id = ids[frame.file.localID];
        if (id == null) return false;
        final file = files[id];
        return pending.contains(id) ||
            file == null ||
            !frame.file.hasSameContentRevision(file);
      }

      final invalid = <String>{};
      for (final card in affected) {
        if (background) card.memories.removeWhere(unavailable);
        if (!card.isShowable || (_needsMl(card) && card.memories.any(edited))) {
          invalid.add(card.id);
        }
      }
      return invalid;
    } catch (e, s) {
      _logger.warning("Could not verify open memories", e, s);
      return {
        for (final card in affected)
          if (_needsMl(card)) card.id,
      };
    }
  }

  Future<void> purgeMlOnlyMemoriesFromCache() => _purgeMemories(
    remove: _needsMl,
    prune: (cache) {
      final now = DateTime.now().microsecondsSinceEpoch;
      final before = cache.toShowMemories.length;
      cache.toShowMemories.removeWhere((memory) {
        if (memory.type == MemoryType.people) {
          if (memory.shouldShowNow()) {
            cache.peopleShownLogs.add(
              PeopleShownLog.fromOldCacheMemory(memory),
            );
          }
        } else if (memory.type == MemoryType.clip) {
          if (memory.shouldShowNow()) {
            cache.clipShownLogs.add(ClipShownLog.fromOldCacheMemory(memory));
          }
        } else if (_requiresMl(memory)) {
          if (SpecialShownLog.ofStarted(memory, now: now) case final log?) {
            cache.specialShownLogs.add(log);
          }
        } else {
          return false;
        }
        return true;
      });
      return before != cache.toShowMemories.length;
    },
  );

  static bool _requiresMl(ToShowMemory memory) {
    final spec = memory.spec;
    return _mlType(memory.type) || (spec is SpecialMemorySpec && spec.needsMl);
  }

  Future<void> purgePersonFromMemoriesCache(
    String? personID, {
    required bool isCurrentUser,
    Iterable<String> clusterIDs = const [],
  }) async {
    final personIDs = {?personID, for (final id in clusterIDs) 'cluster:$id'};
    bool shouldPurge(String? id, PeopleMemoryType? type) =>
        _isExcluded(id, type, personIDs, isCurrentUser);

    await _purgeMemories(
      remove: (memory) =>
          memory is PeopleMemory &&
          shouldPurge(memory.personID, memory.peopleMemoryType),
      prune: (cache) {
        final before = cache.toShowMemories.length;
        final logs = cache.peopleShownLogs.length;
        cache.toShowMemories.removeWhere(
          (memory) =>
              memory.type == MemoryType.people &&
              shouldPurge(memory.personID, memory.peopleMemoryType),
        );
        cache.peopleShownLogs.removeWhere(
          (log) => personIDs.contains(log.personID),
        );
        return before != cache.toShowMemories.length ||
            logs != cache.peopleShownLogs.length;
      },
    );
  }

  Future<void> _purgeMemories({
    required bool Function(SmartMemory) remove,
    required bool Function(MemoriesCache) prune,
  }) => _memoriesUpdateLock.synchronized(() async {
    final current = _cachedMemories;
    final filtered = current?.where((memory) => !remove(memory)).toList();
    final changed = current?.length != filtered?.length;
    if (changed) _cachedMemories = filtered;
    try {
      final cache = await _readCacheFromDisk();
      if (cache != null && prune(cache)) {
        await _writeCache(cache);
        await _notifyCacheChanged();
        return;
      }
    } catch (e, s) {
      // The person edit or ML setting already committed. Never hydrate the
      // stale file again, even if the app restarts before the next rebuild.
      _logger.warning("Could not purge cached memories", e, s);
      queueUpdateCache();
      await _notifyCacheChanged(invalidated: true);
      return;
    }
    // A worker may have no disk entry even though the foreground has cards.
    if (changed || isProcessBg) await _notifyCacheChanged();
  });

  static bool _isExcluded(
    String? id,
    PeopleMemoryType? type,
    Set<String> hidden,
    bool hideMe,
  ) => hidden.contains(id) || (hideMe && (type?.includesCurrentUser ?? false));

  // Never mutate a playing card. Retire it if any frame lost its subject.
  static Future<Set<String>> invalidPeopleCards(
    List<PeopleMemory> cards,
  ) async {
    final visible = <SmartMemory>[...cards];
    await _filterVisible(visible, forViewer: true);
    return {
      for (final card in cards)
        if (!visible.contains(card)) card.id,
    };
  }

  // A worker can publish a snapshot taken before a person was hidden.
  // Check the current roster on hydration and on in-memory reads.
  static Future<bool> _filterVisible(
    List<SmartMemory> memories, {
    Map<int, EnteFile>? files,
    bool forViewer = false,
  }) async {
    var complete = true;
    if (memories.any((m) => m is PeopleMemory) && hasGrantedMLConsent) {
      final hidden = <String>{};
      try {
        final people = await PersonService.instance.getPersonsMap();
        final me = people.values
            .where((p) => p.data.isMe && p.data.canShowInMemories)
            .firstOrNull;
        for (final person in people.values) {
          if (person.data.canShowInMemories) continue;
          hidden.add(person.remoteID);
          hidden.addAll(person.data.assigned.map((id) => 'cluster:$id'));
        }
        memories.removeWhere(
          (m) =>
              m is PeopleMemory &&
              ((!m.personID.startsWith("cluster:") &&
                      !people.containsKey(m.personID)) ||
                  _isExcluded(
                    m.personID,
                    m.peopleMemoryType,
                    hidden,
                    me == null || me.remoteID == m.personID,
                  )),
        );
        // A late worker result can still show a face moved to another group.
        // Batch the membership lookup for hydration or a regroup.
        if (files != null || forViewer) {
          final groups = {
            for (final card in memories.whereType<PeopleMemory>())
              card:
                  people[card.personID]?.data.assigned ??
                  [card.personID.substring('cluster:'.length)],
          };
          if (groups.isNotEmpty) {
            final membership = await MLDataDB.localGalleryInstance
                .getFileIdToClusterIDSetForCluster({
                  ...groups.values.expand((ids) => ids),
                  if (groups.keys.any(
                    (m) => m.peopleMemoryType == PeopleMemoryType.youAndThem,
                  ))
                    ...?me?.data.assigned,
                });
            final keys = files == null
                ? await OfflineFilesDB.instance.getLocalIntIdsForLocalIds(
                    groups.keys
                        .expand((m) => m.memories)
                        .map((m) => m.file.localID)
                        .nonNulls,
                  )
                : {
                    for (final entry in files.entries)
                      entry.value.localID: entry.key,
                  };
            for (final entry in groups.entries) {
              bool missing(Memory item) {
                final ids = membership[keys[item.file.localID]];
                return ids == null ||
                    !entry.value.any(ids.contains) ||
                    (entry.key.peopleMemoryType ==
                            PeopleMemoryType.youAndThem &&
                        !me!.data.assigned.any(ids.contains));
              }

              final card = entry.key;
              if (forViewer) {
                if (card.memories.any(missing)) memories.remove(card);
              } else {
                card.memories.removeWhere(missing);
              }
            }
            memories.removeWhere((m) => !m.isShowable);
          }
        }
      } catch (e, s) {
        _logger.warning("Cannot verify people in memories", e, s);
        memories.removeWhere((m) => m is PeopleMemory);
        complete = false;
      }
    }
    if (!hasGrantedMLConsent) {
      memories.removeWhere(_needsMl);
    }
    return complete;
  }

  Future<List<SmartMemory>> getMemories({bool onlyUseCache = false}) async {
    _logger.info("getMemories called");
    if (!showAnyMemories) {
      _logger.info('Showing memories is disabled in settings, showing none');
      return [];
    }
    return _memoriesGetLock.synchronized(() async {
      if (!_reloadPending && (_cachedMemories?.isNotEmpty ?? false)) {
        final cached = _cachedMemories!;
        final currentMemories = cached
            .where((memory) => memory.shouldShowNow())
            .toList();
        if (currentMemories.isNotEmpty) {
          await _filterVisible(currentMemories);
          if (!showAnyMemories ||
              _reloadPending ||
              !identical(cached, _cachedMemories)) {
            return [];
          }
          _logger.info("Found memories in memory cache");
          return currentMemories;
        }
        _logger.info(
          "In-memory memories not valid for current window, refreshing cache",
        );
      } else if (onlyUseCache && !_reloadPending) {
        _logger.info("Only using cache, no memories found");
        return [];
      }
      try {
        if (!enableSmartMemories) {
          await _calculateRegularFillers();
          return _cachedMemories!;
        }
        final cacheFileExists = await _cacheFileExists();
        // A concurrent purge must also filter the hydrated in-memory copy.
        await _memoriesUpdateLock.synchronized(() async {
          await _loadCache(await _readCacheFromDisk());
        });
        if (_reloadPending) return _cachedMemories ?? [];
        if (_cachedMemories == null || _cachedMemories!.isEmpty) {
          final shouldRefreshEmptyCache =
              _cachedMemories == null ||
              _shouldUpdate ||
              _timeToUpdateCache() ||
              lastMemoriesCacheUpdateTime == 0;
          if (onlyUseCache) {
            _logger.info("Only using cache, no memories found");
            return [];
          }
          if (!shouldRefreshEmptyCache) {
            _logger.info("Found fresh empty memories cache");
            return [];
          }
          if (!cacheFileExists || _shouldDeferInitialOfflineCacheUpgrade()) {
            _logger.info(
              "No disk cache (fresh install): serving simple memories, "
              "smart memories will upgrade in background",
            );
            _cachedMemories = await smartMemoriesService.calcSimpleMemories();
            if (_shouldDeferInitialOfflineCacheUpgrade()) {
              _pendingInitialOfflineCacheUpgrade = true;
              _logger.info(
                "Deferring initial offline memories cache upgrade until first import metadata is ready",
              );
            } else {
              unawaited(updateCache(forced: true));
            }
            return _cachedMemories!;
          }
          _logger.warning(
            "No memories found in cache, force updating cache. Possible severe caching issue",
          );
          await updateCache(forced: true);
        } else {
          _logger.info("Found memories in cache");
        }
        if (_cachedMemories == null || _cachedMemories!.isEmpty) {
          _logger.severe(
            "No memories found in (computed) cache, getting fillers",
          );
          await _calculateRegularFillers();
        }
        return _cachedMemories!;
      } catch (e, s) {
        _logger.severe("Error in getMemories", e, s);
        return [];
      }
    });
  }

  Future<void> _calculateRegularFillers() async {
    if (_cachedMemories == null) {
      _cachedMemories = await smartMemoriesService.calcSimpleMemories();
      Bus.instance.fire(MemoriesChangedEvent());
    }
    return;
  }

  // All callers hold the update lock. A change during hydration also needs a retry.
  Future<bool> _loadCache(MemoriesCache? cache) async {
    _cachedMemories = null;
    _reloadPending = false;
    if (cache == null) {
      return true;
    }
    final result = await _hydrate(cache);
    if (_reloadPending) result.memories.removeWhere(_needsMl);
    _cachedMemories = result.memories;
    _reloadPending |= !result.complete;
    return !_reloadPending;
  }

  Future<void> _writeCache(MemoriesCache cache) async => writeToJsonFile(
    await _getCachePath(),
    cache,
    MemoriesCache.encodeToJsonString,
  );

  Future<MemoriesCache?> _readCacheFromDisk() async {
    if (_diskCacheInvalid) return null;
    _logger.info("Reading memories cache result from disk");
    return decodeJsonFile<MemoriesCache>(
      await _getCachePath(),
      MemoriesCache.decodeFromJsonString,
    );
  }

  Future<void> _backfillInitialMemoriesNotification(
    MemoriesCache? cache,
  ) async {
    if (cache == null ||
        localSettings.initialMemoriesNotificationScheduledAt() != null) {
      return;
    }
    if (cache.peopleShownLogs.isNotEmpty || cache.clipShownLogs.isNotEmpty) {
      await localSettings.markInitialMemoriesNotificationScheduled();
    }
  }

  static Future<List<SmartMemory>> fromCacheToMemories(
    MemoriesCache cache,
  ) async => (await _hydrate(cache)).memories;

  static Future<({List<SmartMemory> memories, bool complete})> _hydrate(
    MemoriesCache cache,
  ) async {
    try {
      _logger.info('Processing disk cache memories to smart memories');
      final List<SmartMemory> memories = [];
      final List<(ToShowMemory, SmartMemory)> typedMemories = [];
      final seenTimes = await MemoriesDB.localGalleryInstance.getSeenTimes();
      final visible = cache.toShowMemories
          .where((memory) => memory.shouldShowNow())
          .toList();
      final files = await getVisibleMemoryFiles(
        visible.expand((memory) => memory.fileLocalIntIDs),
        requireIndexed: false,
      );
      for (final entry in files.entries) {
        _localIdToIntIdCache[entry.value.localID!] = entry.key;
      }
      // A move can queue reindexing without affecting date-based cards.
      final pending = hasGrantedMLConsent && visible.any(_requiresMl)
          ? await FilesDB.instance.pendingEditIds(files.keys)
          : const <int>{};
      for (final memory in visible) {
        final filterEdits = pending.isNotEmpty && _requiresMl(memory);
        final hydratedMemories = [
          for (final id in memory.fileLocalIntIDs)
            if (files[id] case final file?
                when !filterEdits || !pending.contains(id))
              Memory.fromFile(file, seenTimes, seenTimeKey: id),
        ];
        final smartMemory = memory.toSmartMemory(hydratedMemories);
        if (smartMemory.isShowable) {
          memories.add(smartMemory);
          if (memory.hasTypedSpec) {
            typedMemories.add((memory, smartMemory));
          }
        }
      }
      if (typedMemories.isNotEmpty) {
        final locale = await getLocale();
        final languageCode = locale?.languageCode ?? "en";
        final s = await LanguageService.locals;
        for (final typedMemory in typedMemories) {
          try {
            typedMemory.$2.title = typedMemory.$2.createTitle(s, languageCode);
          } catch (_) {
            typedMemory.$2.title = typedMemory.$1.title;
          }
        }
      }
      final complete = await _filterVisible(memories, files: files);
      _logger.info('Processing of disk cache memories done');
      return (memories: memories, complete: complete);
    } catch (e, s) {
      _logger.severe("Error converting cache to memories", e, s);
      rethrow;
    }
  }

  static bool hasEnoughIndexingForInitialRefresh(int indexed, int pending) {
    final total = indexed + pending;
    return indexed >= 0 &&
        pending >= 0 &&
        total > 0 &&
        100 * indexed / total >= 90;
  }

  Future<bool> shouldRefreshAfterIndexing() async {
    if (!showAnyMemories ||
        !enableSmartMemories ||
        _shouldDeferInitialOfflineCacheUpgrade()) {
      return false;
    }
    return _shouldForceInitialMemoriesRefresh();
  }

  Future<bool> _shouldForceInitialMemoriesRefresh() async {
    if (localSettings.hasForcedInitialMemoriesRefresh() ||
        localSettings.initialMemoriesNotificationScheduledAt() != null) {
      return false;
    }
    try {
      final oldCache = await _readCacheFromDisk();
      await _backfillInitialMemoriesNotification(_processOldCache(oldCache));
      if (localSettings.initialMemoriesNotificationScheduledAt() != null ||
          !await memoriesComputer.isMlReady()) {
        return false;
      }
      final indexStatus = await getIndexStatus();
      return hasEnoughIndexingForInitialRefresh(
        indexStatus.indexedItems,
        indexStatus.pendingItems,
      );
    } catch (e, s) {
      _logger.warning(
        "Failed to check eligibility for initial memories refresh",
        e,
        s,
      );
      return false;
    }
  }

  Future<void> _showMemoriesReadyNotification(
    List<SmartMemory> memories, {
    MlRunControl? control,
  }) async {
    if (!memories.any(
      (m) => (m.type == .people || m.type == .clip) && m.shouldShowNow(),
    )) {
      return;
    }
    if (localSettings.initialMemoriesNotificationScheduledAt() != null) return;
    final notifications = NotificationService.instance;
    if (!await notifications.hasGrantedPermissions()) return;
    final strings = await LanguageService.locals;
    if (!showAnyMemories) return;
    if (control?.stopRequested ?? false) return;
    if (AppLifecycleService.instance.isForeground) {
      await localSettings.markInitialMemoriesNotificationScheduled();
      return;
    }
    try {
      await notifications.showNotification(
        strings.memoriesReadyNotificationTitle,
        strings.memoriesReadyNotificationBody,
        id: 314159265,
        channelID: "memoriesReady",
        channelName: strings.memories,
      );
    } catch (e, s) {
      _logger.warning("Failed to show memories ready notification", e, s);
      return;
    }
    await localSettings.markInitialMemoriesNotificationScheduled();
  }

  Future<void> updateCache({bool forced = false, MlRunControl? control}) async {
    if (isIOSBackgroundRefresh) return;
    if (!showAnyMemories) {
      return;
    }
    if (!enableSmartMemories) {
      if (forced) _cachedMemories = null;
      await _calculateRegularFillers();
      return;
    }
    // Never persist an empty/partial first-import cache on the startup timer.
    if (_shouldDeferInitialOfflineCacheUpgrade()) return;
    _checkIfTimeToUpdateCache();

    return _memoriesUpdateLock.synchronized(() async {
      final forceInitialMemoriesRefresh =
          await _shouldForceInitialMemoriesRefresh();
      final refreshUnwatched = _shouldRefreshUnwatchedMemories();
      final shouldUpdate =
          _shouldUpdate ||
          forced ||
          forceInitialMemoriesRefresh ||
          refreshUnwatched;
      if (!shouldUpdate) {
        _logger.info(
          "No update needed (shouldUpdate: $_shouldUpdate, forced: $forced, "
          "forceInitialMemoriesRefresh: $forceInitialMemoriesRefresh)",
        );
        return;
      }
      _logger.info(
        "Updating memories cache (shouldUpdate: $_shouldUpdate, forced: "
        "$forced, forceInitialMemoriesRefresh: $forceInitialMemoriesRefresh, "
        "refreshUnwatched: $refreshUnwatched)",
      );
      try {
        final EnteWatch? w = kDebugMode
            ? EnteWatch("MemoriesCacheService")
            : null;
        w?.start();
        final oldCache = await _readCacheFromDisk();
        w?.log("gotten old cache");
        final MemoriesCache newCache = _processOldCache(
          oldCache,
          retireCurrentMemories: refreshUnwatched,
        );
        w?.log("processed old cache");
        await _backfillInitialMemoriesNotification(newCache);
        final now = DateTime.now();
        final next = now.add(kMemoriesUpdateFrequency);
        final mlReady =
            forceInitialMemoriesRefresh || await memoriesComputer.isMlReady();
        final periodResults = await smartMemoriesService
            .calcCurrentAndNextSmartMemories(
              now,
              next,
              newCache,
              mlEnabled: mlReady,
            );
        final nowResult = periodResults.current;
        final nextResult = periodResults.next;
        if (nowResult.failed || nextResult.failed) {
          // A simple fallback is for display only. Retain the smart cache and
          // leave the post-indexing refresh eligible for the next attempt.
          queueUpdateCache();
          if (_cachedMemories?.isNotEmpty ?? false) return;
          await _loadCache(oldCache);
          if (_cachedMemories?.isEmpty ?? true) {
            _cachedMemories = await smartMemoriesService.calcSimpleMemories();
          }
          if (_cachedMemories!.isNotEmpty) {
            Bus.instance.fire(MemoriesChangedEvent());
          }
          return;
        }
        final carriedForwardTripEntries = List<ToShowMemory>.from(
          newCache.toShowMemories,
        );
        w?.log("calculated new memories");
        final localIdToIntId = await _buildLocalIntIdMapForMemories([
          ...nowResult.memories,
          ...nextResult.memories,
        ]);
        final nowEntries = nowResult.memories
            .map((memory) => _toCacheMemory(memory, now, localIdToIntId))
            .toList();
        // Keep carried trips with other trips instead of moving them to the
        // front.
        int tripInsertIdx = nowEntries.indexWhere(
          (e) => e.type == MemoryType.trips,
        );
        if (tripInsertIdx < 0) {
          tripInsertIdx = nowEntries.indexWhere(
            (e) =>
                e.type != MemoryType.onThisDay &&
                e.type != MemoryType.special &&
                e.type != MemoryType.people,
          );
          if (tripInsertIdx < 0) {
            tripInsertIdx = nowEntries.length;
          }
        }
        newCache.toShowMemories
          ..clear()
          ..addAll(nowEntries.sublist(0, tripInsertIdx))
          ..addAll(carriedForwardTripEntries)
          ..addAll(nowEntries.sublist(tripInsertIdx));
        for (final nextMemory in nextResult.memories) {
          newCache.toShowMemories.add(
            _toCacheMemory(nextMemory, next, localIdToIntId),
          );
        }
        final nowMicros = now.microsecondsSinceEpoch;
        final dedupedMemories = _dedupeTripCacheEntriesInOrder(
          List<ToShowMemory>.from(newCache.toShowMemories),
          nowMicros: nowMicros,
        );
        newCache.toShowMemories
          ..clear()
          ..addAll(dedupedMemories);
        newCache.baseLocations.addAll(nowResult.baseLocations);
        w?.log("added memories to cache");
        if (!await _loadCache(newCache)) {
          // A strip notification here could force the same failing rebuild.
          queueUpdateCache();
          return;
        }
        if (!showAnyMemories ||
            !enableSmartMemories ||
            (mlReady && !hasGrantedMLConsent)) {
          _cachedMemories = null;
          return;
        }
        await _scheduleOnThisDayNotifications([
          ...nowResult.memories,
          ...nextResult.memories,
        ]);
        await _writeCache(newCache);
        w?.log("cacheWritten");
        await _cacheUpdated();
        if (forceInitialMemoriesRefresh) {
          await localSettings.markForcedInitialMemoriesRefresh();
        }
        await _showMemoriesReadyNotification(
          _cachedMemories!,
          control: control,
        );
        w?.logAndReset('_cacheUpdated method done');
      } catch (e, s) {
        _logger.severe("Error updating memories cache", e, s);
      }
    });
  }

  Future<void> refreshCache({int since = 0}) async {
    if ((_prefs.getInt(_lastBackgroundUpdateKey) ?? 0) <= since) return;
    await _memoriesUpdateLock.synchronized(() async {
      // A failed reload must retire the old cards and leave the handoff pending.
      _cachedMemories = null;
      try {
        if (showAnyMemories && enableSmartMemories) {
          // Serve verified cards but leave the worker checkpoint pending.
          if (!await _loadCache(await _readCacheFromDisk())) {
            throw Exception("Could not verify People memories");
          }
        }
      } finally {
        Bus.instance.fire(MemoriesChangedEvent());
      }
    });
  }

  static final Map<String, int> _localIdToIntIdCache = {};

  static Future<Map<String, int>> _buildLocalIntIdMapForMemories(
    List<SmartMemory> memories,
  ) async {
    final localIds = <String>{};
    for (final memory in memories) {
      for (final mem in memory.memories) {
        final localId = mem.file.localID;
        if (localId != null && localId.isNotEmpty) {
          localIds.add(localId);
        }
      }
    }
    if (localIds.isEmpty) return {};
    final mapping = await OfflineFilesDB.instance.ensureLocalIntIds(localIds);
    _localIdToIntIdCache.addAll(mapping);
    return mapping;
  }

  static ToShowMemory _toCacheMemory(
    SmartMemory memory,
    DateTime calcTime,
    Map<String, int> localIdToIntId,
  ) {
    final localIntIds = memory.memories
        .map((m) => m.file.localID)
        .whereType<String>()
        .map((localId) => localIdToIntId[localId])
        .whereType<int>()
        .toList();
    return ToShowMemory.fromSmartMemory(
      memory,
      calcTime,
      fileLocalIntIDs: localIntIds,
    );
  }

  static bool _shouldPreferTripCacheEntry(
    ToShowMemory candidate,
    ToShowMemory existing, {
    required int nowMicros,
  }) {
    final candidateActive = candidate.isRelevantAt(nowMicros);
    final existingActive = existing.isRelevantAt(nowMicros);
    if (candidateActive != existingActive) {
      return candidateActive;
    }
    if (candidate.firstTimeToShow != existing.firstTimeToShow) {
      return candidate.firstTimeToShow < existing.firstTimeToShow;
    }
    if (candidate.lastTimeToShow != existing.lastTimeToShow) {
      return candidate.lastTimeToShow > existing.lastTimeToShow;
    }
    return candidate.calculationTime > existing.calculationTime;
  }

  static List<ToShowMemory> _dedupeTripCacheEntriesInOrder(
    List<ToShowMemory> memories, {
    required int nowMicros,
  }) {
    final preferredEntries = <String, ToShowMemory>{};
    for (final memory in memories) {
      if (memory.type != MemoryType.trips) continue;
      final identityKey = memory.tripIdentityKey;
      final existing = preferredEntries[identityKey];
      if (existing == null ||
          _shouldPreferTripCacheEntry(memory, existing, nowMicros: nowMicros)) {
        preferredEntries[identityKey] = memory;
      }
    }

    final emittedKeys = <String>{};
    final result = <ToShowMemory>[];
    for (final memory in memories) {
      if (memory.type != MemoryType.trips) {
        result.add(memory);
        continue;
      }
      final identityKey = memory.tripIdentityKey;
      if (emittedKeys.contains(identityKey)) {
        continue;
      }
      if (preferredEntries[identityKey] == memory) {
        result.add(memory);
        emittedKeys.add(identityKey);
      }
    }
    return result;
  }

  static List<ToShowMemory> _activeTripEntriesForTime(
    Iterable<ToShowMemory> memories, {
    required int timestamp,
  }) {
    final activeTrips = memories
        .where(
          (memory) =>
              _shouldCarryForwardTripEntry(memory) &&
              memory.isRelevantAt(timestamp),
        )
        .toList();
    final dedupedActiveTrips = _dedupeTripCacheEntriesInOrder(
      activeTrips,
      nowMicros: timestamp,
    );
    dedupedActiveTrips.sort((a, b) {
      final firstCompare = a.firstTimeToShow.compareTo(b.firstTimeToShow);
      if (firstCompare != 0) {
        return firstCompare;
      }
      return a.lastTimeToShow.compareTo(b.lastTimeToShow);
    });
    return dedupedActiveTrips
        .take(_tripMemoryCarryForwardLimit)
        .toList(growable: false);
  }

  static bool _shouldCarryForwardTripEntry(ToShowMemory memory) {
    if (memory.type != MemoryType.trips) {
      return false;
    }
    // Drop old trips without keys to avoid duplicates after migration.
    final tripKey = memory.tripKey;
    return tripKey != null && tripKey.isNotEmpty;
  }

  Future<String> _getCachePath() async {
    return (await getApplicationSupportDirectory()).path +
        "/cache/memories_cache_offline";
  }

  Future<bool> _cacheFileExists() async {
    return File(await _getCachePath()).existsSync();
  }

  Future<void> _cacheUpdated() async {
    if (_cachedMemories?.isNotEmpty ?? false) {
      _pendingInitialOfflineCacheUpgrade = false;
    }
    _shouldUpdate = false;
    unawaited(_prefs.setBool(_shouldUpdateKey, false));
    unawaited(_prefs.remove(_unwatchedSessionsKey));
    await _notifyCacheChanged(rebuilt: true);
  }

  Future<void> _notifyCacheChanged({
    bool invalidated = false,
    bool rebuilt = false,
  }) async {
    final now = DateTime.now().microsecondsSinceEpoch;
    try {
      if (invalidated) await _prefs.setInt(_invalidatedAtKey, now);
      if (rebuilt) await _prefs.setInt(_lastCacheUpdateKey, now);
      if (isProcessBg) {
        await _prefs.setInt(
          _lastBackgroundUpdateKey,
          DateTime.now().microsecondsSinceEpoch,
        );
      }
    } catch (e, s) {
      _logger.warning("Could not persist memories cache timestamp", e, s);
    }
    Bus.instance.fire(MemoriesChangedEvent());
  }

  MemoriesCache _processOldCache(
    MemoriesCache? oldCache, {
    bool retireCurrentMemories = false,
  }) {
    final List<PeopleShownLog> peopleShownLogs = [];
    final List<ClipShownLog> clipShownLogs = [];
    final List<TripsShownLog> tripsShownLogs = [];
    final List<SpecialShownLog> specialShownLogs = [];
    final List<ToShowMemory> toShowMemories = [];
    if (oldCache != null) {
      final now = DateTime.now();
      final nowMicros = now.microsecondsSinceEpoch;
      for (final peopleLog in oldCache.peopleShownLogs) {
        if (now.difference(
              DateTime.fromMicrosecondsSinceEpoch(peopleLog.lastTimeShown),
            ) <
            maxShowTimeout) {
          peopleShownLogs.add(peopleLog);
        }
      }
      for (final tripsLog in oldCache.tripsShownLogs) {
        if (now.difference(
              DateTime.fromMicrosecondsSinceEpoch(tripsLog.lastTimeShown),
            ) <
            maxShowTimeout) {
          tripsShownLogs.add(tripsLog);
        }
      }
      for (final clipLog in oldCache.clipShownLogs) {
        if (now.difference(
              DateTime.fromMicrosecondsSinceEpoch(clipLog.lastTimeShown),
            ) <
            maxShowTimeout) {
          clipShownLogs.add(clipLog);
        }
      }
      for (final specialLog in oldCache.specialShownLogs) {
        if (now.difference(
              DateTime.fromMicrosecondsSinceEpoch(specialLog.lastTimeShown),
            ) <
            kSpecialShowTimeout) {
          specialShownLogs.add(specialLog);
        }
      }
      toShowMemories.addAll(
        _activeTripEntriesForTime(
          oldCache.toShowMemories,
          timestamp: nowMicros,
        ),
      );
      for (final oldMemory in oldCache.toShowMemories) {
        if (SpecialShownLog.ofStarted(oldMemory, now: nowMicros)
            case final specialLog?) {
          specialShownLogs.add(specialLog);
        }
        if (oldMemory.isOld) {
          if (oldMemory.type == MemoryType.people) {
            peopleShownLogs.add(PeopleShownLog.fromOldCacheMemory(oldMemory));
          } else if (oldMemory.type == MemoryType.clip) {
            clipShownLogs.add(ClipShownLog.fromOldCacheMemory(oldMemory));
          } else if (oldMemory.type == MemoryType.trips) {
            tripsShownLogs.add(TripsShownLog.fromOldCacheMemory(oldMemory));
          }
        } else if (retireCurrentMemories && oldMemory.shouldShowNow()) {
          if (oldMemory.type == MemoryType.people) {
            peopleShownLogs.add(
              PeopleShownLog(
                oldMemory.personID!,
                oldMemory.peopleMemoryType!,
                nowMicros,
              ),
            );
          } else if (oldMemory.type == MemoryType.clip) {
            clipShownLogs.add(
              ClipShownLog(oldMemory.clipMemoryType!, nowMicros),
            );
          }
        }
      }
    }
    return MemoriesCache(
      toShowMemories: toShowMemories,
      peopleShownLogs: peopleShownLogs,
      clipShownLogs: clipShownLogs,
      tripsShownLogs: tripsShownLogs,
      specialShownLogs: specialShownLogs,
      baseLocations: [],
    );
  }

  Future<void> clearMemoriesCache({bool fromDisk = true}) =>
      _memoriesUpdateLock.synchronized(() async {
        _localIdToIntIdCache.clear();
        if (fromDisk) {
          final file = File(await _getCachePath());
          if (file.existsSync()) {
            await file.delete();
          }
        }
        _cachedMemories = null;
        if (fromDisk) await _notifyCacheChanged();
      });

  Future<List<SmartMemory>> getMemoriesForWidget({
    required bool onThisDay,
    required bool pastYears,
    required bool smart,
    required bool hasAnyWidgets,
  }) async {
    if (!onThisDay && !pastYears && !smart) {
      _logger.info('No memories requested, returning empty list');
      return [];
    }
    final allMemories = await getMemories(onlyUseCache: !hasAnyWidgets);
    if (onThisDay && pastYears && smart) {
      return allMemories;
    }
    final filteredMemories = <SmartMemory>[];
    for (final memory in allMemories) {
      if (!memory.shouldShowNow()) continue;
      if (memory.type == MemoryType.onThisDay) {
        if (!onThisDay) continue;
      } else if (memory.type == MemoryType.filler) {
        if (!pastYears) continue;
      } else {
        if (!smart) continue;
      }
      filteredMemories.add(memory);
    }
    return filteredMemories;
  }

  Future<void> goToMemoryFromGeneratedFileID(
    int generatedFileID, {
    BuildContext? context,
  }) async {
    final allMemories = await getMemories();
    if (allMemories.isEmpty) return;
    int memoryIdx = 0;
    int fileIdx = 0;
    bool found = false;
    memoryLoop:
    for (final memory in allMemories) {
      for (final mem in memory.memories) {
        if (mem.file.generatedID == generatedFileID) {
          found = true;
          break memoryLoop;
        }
        fileIdx++;
      }
      memoryIdx++;
      fileIdx = 0;
    }
    if (!found) {
      _logger.warning(
        "Could not find memory with generatedFileID: $generatedFileID",
      );
      return;
    }
    if (context != null && !context.mounted) return;
    await openAllMemoriesPage(
      allMemories: allMemories,
      initialPageIndex: memoryIdx,
      initialFileIndex: fileIdx,
      isFromWidgetOrNotifications: true,
      context: context,
    );
  }

  Future<void> goToOnThisDayMemory({BuildContext? context}) async {
    final allMemories = await getMemories();
    if (allMemories.isEmpty) return;
    int memoryIdx = 0;
    bool found = false;
    memoryLoop:
    for (final memory in allMemories) {
      if (memory.type == MemoryType.onThisDay && memory.memories.isNotEmpty) {
        found = true;
        break memoryLoop;
      }
      memoryIdx++;
    }
    if (!found) {
      _logger.warning("Could not find onThisDay memory");
      return;
    }
    if (context != null && !context.mounted) return;
    await openAllMemoriesPage(
      allMemories: allMemories,
      initialPageIndex: memoryIdx,
      isFromWidgetOrNotifications: true,
      context: context,
    );
  }

  Future<void> setOnThisDayNotifications(bool value) async {
    if (localSettings.isOnThisDayNotificationsEnabled == value) return;
    await localSettings.setOnThisDayNotificationsEnabled(value);
    _logger.info("Turning onThisDayNotifications ${value ? "on" : "off"}");
    if (value) {
      queueUpdateCache();
    } else {
      await _clearAllScheduledOnThisDayNotifications();
    }
  }

  Future<void> _scheduleOnThisDayNotifications(
    List<SmartMemory> allMemories,
  ) async {
    if (!localSettings.isOnThisDayNotificationsEnabled) {
      _logger.info(
        "On this day notifications are disabled, skipping scheduling",
      );
      return;
    }
    await _clearAllScheduledOnThisDayNotifications();
    final scheduledDates = <DateTime>{};
    for (final memory in allMemories) {
      if (memory.type != MemoryType.onThisDay) {
        continue;
      }
      final numberOfMemories = memory.memories.length;
      if (numberOfMemories < 5) continue;
      final firstDateToShow = DateTime.fromMicrosecondsSinceEpoch(
        memory.firstDateToShow,
      );
      final scheduleTime = DateTime(
        firstDateToShow.year,
        firstDateToShow.month,
        firstDateToShow.day,
        8,
      );
      if (scheduleTime.isBefore(DateTime.now())) {
        _logger.info(
          "Skipping scheduling notification for memory ${memory.id} because the date is in the past (date: $scheduleTime)",
        );
        continue;
      }
      if (scheduledDates.contains(scheduleTime)) {
        _logger.info(
          "Skipping scheduling notification for memory ${memory.id} because the date is already scheduled (date: $scheduleTime)",
        );
        continue;
      }
      final s = await LanguageService.locals;
      await NotificationService.instance.scheduleNotification(
        s.onThisDay,
        message: s.lookBackOnYourMemories,
        id: memory.id.hashCode,
        channelID: "onThisDay",
        channelName: s.onThisDay,
        payload: memory.id,
        dateTime: scheduleTime,
        timeoutDurationAndroid: const Duration(hours: 16),
      );
      scheduledDates.add(scheduleTime);
      _logger.info(
        "Scheduled notification for memory ${memory.id} on date: $scheduleTime",
      );
    }
  }

  Future<void> _clearAllScheduledOnThisDayNotifications() async {
    _logger.info('Clearing all scheduled On This Day notifications');
    await NotificationService.instance.clearAllScheduledNotifications(
      containingPayload: "onThisDay",
    );
  }
}
