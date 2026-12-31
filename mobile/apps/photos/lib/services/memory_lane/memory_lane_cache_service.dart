import "dart:convert";
import "dart:io";

import "package:logging/logging.dart";
import "package:path/path.dart" as p;
import "package:path_provider/path_provider.dart";
import "package:photos/models/memory_lane/memory_lane_models.dart";
import "package:photos/utils/cache_util.dart";
import "package:synchronized/synchronized.dart";

class MemoryLaneCacheService {
  MemoryLaneCacheService._internal();

  static final MemoryLaneCacheService instance =
      MemoryLaneCacheService._internal();

  static const _cacheDirectoryName = "faces_timeline";
  static const _cacheFileName = "cache.json";

  final Logger _logger = Logger("MemoryLaneCacheService");
  final Lock _lock = Lock();

  MemoryLaneCachePayload? _cache;
  File? _cacheFile;
  bool _initialized = false;

  Future<void> init() async {
    if (_initialized) return;

    final directory = await getApplicationDocumentsDirectory();
    final cacheDirectory = Directory(
      p.join(directory.path, _cacheDirectoryName),
    );
    if (!await cacheDirectory.exists()) {
      await cacheDirectory.create(recursive: true);
    }
    final file = File(p.join(cacheDirectory.path, _cacheFileName));

    await _lock.synchronized(() async {
      _cacheFile = file;
      if (!await file.exists()) {
        await _writeCacheUnsafe(MemoryLaneCachePayload.empty());
      } else {
        await _loadCacheUnsafe();
      }
      _initialized = true;
    });
  }

  Future<MemoryLaneCachePayload> getCache() async {
    await _ensureInitialized();
    return _lock.synchronized(_loadCacheUnsafe);
  }

  Future<MemoryLanePersonTimeline?> getTimeline(String personId) async {
    final cache = await getCache();
    return cache[personId];
  }

  Future<MemoryLaneSchedule?> getCurrentMemoriesStripSchedule() async =>
      _currentSchedule(await getCache());

  MemoryLaneSchedule? _currentSchedule(MemoryLaneCachePayload cache) {
    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    for (final entry in cache.memoriesStripSchedule.entries) {
      final timeline = cache.timelines[entry.key];
      final endShowingAt =
          entry.value.beginShowingAt +
          MemoryLaneSchedule.displayDuration.inMicroseconds;
      if (entry.value.beginShowingAt <= nowMicros &&
          nowMicros < endShowingAt &&
          timeline != null &&
          timeline.isEligible &&
          timeline.entries.isNotEmpty) {
        return entry.value;
      }
    }
    return null;
  }

  Future<bool> isCurrentSchedule(
    MemoryLaneSchedule schedule,
    MemoryLanePersonTimeline timeline,
  ) async => _isCurrent(await getCache(), schedule, timeline);

  // Both the slot and its entries can be replaced for the same subject.
  bool _isCurrent(
    MemoryLaneCachePayload cache,
    MemoryLaneSchedule schedule,
    MemoryLanePersonTimeline timeline,
  ) =>
      identical(_currentSchedule(cache), schedule) &&
      identical(cache[schedule.personID], timeline);

  Future<MemoryLaneComputeLogEntry?> getComputeLogEntry(String personId) async {
    final cache = await getCache();
    return cache.computeLog[personId];
  }

  Future<bool> updateMemoriesStripSchedule(
    Set<String> invalid,
    MemoryLaneSchedule? schedule, {
    MemoryLaneSchedule? deferred,
    bool Function(MemoryLaneCachePayload)? isCurrent,
  }) async {
    if (invalid.isEmpty && schedule == null) {
      return false;
    }
    await _ensureInitialized();
    return _lock.synchronized(() async {
      final currentCache = await _loadCacheUnsafe();
      if (isCurrent != null && !isCurrent(currentCache)) return false;
      if (schedule == null &&
          !invalid.any(currentCache.memoriesStripSchedule.containsKey)) {
        return false;
      }
      final updatedCache = currentCache.copyWithoutMemoriesStripScheduleEntries(
        invalid,
      );
      for (final slot in [?schedule, ?deferred]) {
        updatedCache.memoriesStripSchedule[slot.personID] = slot;
      }
      await _writeCacheUnsafe(updatedCache, removalOnly: schedule == null);
      return identical(_cache, updatedCache);
    });
  }

  Future<void> markScheduleCompletelySeen(
    MemoryLaneSchedule schedule,
    MemoryLanePersonTimeline timeline,
  ) async {
    await _ensureInitialized();
    await _lock.synchronized(() async {
      final currentCache = await _loadCacheUnsafe();
      if (!_isCurrent(currentCache, schedule, timeline)) return;
      final updatedCache = currentCache.copyWithMemoriesStripScheduleEntry(
        schedule.personID,
        MemoryLaneSchedule(
          personID: schedule.personID,
          isCluster: schedule.isCluster,
          beginShowingAt: schedule.beginShowingAt,
          lastCompletelySeenAt: DateTime.now().microsecondsSinceEpoch,
        ),
      );
      await _writeCacheUnsafe(updatedCache);
    });
  }

  Future<void> upsertTimelineAndLog(
    MemoryLanePersonTimeline timeline,
    MemoryLaneComputeLogEntry log,
    bool Function() isCurrent,
  ) async {
    await _ensureInitialized();
    await _lock.synchronized(() async {
      final currentCache = await _loadCacheUnsafe();
      if (!isCurrent()) return;
      final updatedCache = currentCache
          .copyWithTimeline(timeline)
          .copyWithComputeLogEntry(log);
      await _writeCacheUnsafe(updatedCache);
    });
  }

  Future<void> ensureComputeLogVersion(int version) async {
    await _ensureInitialized();
    await _lock.synchronized(() async {
      final currentCache = await _loadCacheUnsafe();
      if (currentCache.computeLogVersion == version) {
        return;
      }
      final updatedCache = currentCache.copyWithComputeLog(
        entries: {},
        logVersion: version,
      );
      await _writeCacheUnsafe(updatedCache);
    });
  }

  Future<void> removeTimeline(String personId) async {
    await _ensureInitialized();
    await _lock.synchronized(() async {
      final currentCache = await _loadCacheUnsafe();
      if (!currentCache.timelines.containsKey(personId) &&
          !currentCache.memoriesStripSchedule.containsKey(personId) &&
          !currentCache.computeLog.containsKey(personId)) {
        return;
      }
      await _writeCacheUnsafe(
        currentCache.copyWithoutPerson(personId),
        removalOnly: true,
      );
    });
  }

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    await init();
  }

  Future<MemoryLaneCachePayload> _loadCacheUnsafe() async {
    if (_cache != null) return _cache!;
    final file = _cacheFile;
    if (file == null) {
      _logger.severe("Faces timeline cache accessed before initialization");
      _cache = MemoryLaneCachePayload.empty();
      return _cache!;
    }
    try {
      final contents = await file.readAsString();
      if (contents.trim().isEmpty) {
        _cache = MemoryLaneCachePayload.empty();
        return _cache!;
      }
      final decoded = jsonDecode(contents);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException("Timeline cache is not a JSON map");
      }
      _cache = MemoryLaneCachePayload.fromJson(decoded);
      return _cache!;
    } on FileSystemException {
      rethrow;
    } catch (error, stackTrace) {
      _logger.severe("Failed to read Memory Lane cache", error, stackTrace);
      await _writeCacheUnsafe(MemoryLaneCachePayload.empty());
      return _cache!;
    }
  }

  Future<void> _writeCacheUnsafe(
    MemoryLaneCachePayload payload, {
    bool removalOnly = false,
  }) async {
    final file = _cacheFile;
    if (file == null) {
      _logger.severe("Faces timeline cache file missing during write");
      return;
    }
    try {
      await writeJsonAtomically(file, payload.toEncodedJson(), flush: true);
    } on FileSystemException catch (error, stackTrace) {
      _logger.severe("Failed to write Memory Lane cache", error, stackTrace);
      // A hidden person must disappear even if the cache is unwritable.
      if (!removalOnly) rethrow;
    }
    _cache = payload;
  }
}
