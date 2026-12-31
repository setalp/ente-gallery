import "dart:async";
import "dart:math" show min;

import "package:collection/collection.dart";
import "package:computer/computer.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/foundation.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/ml_consent_changed_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/file/local_date_time.dart";
import "package:photos/models/memory_lane/memory_lane_models.dart";
import "package:photos/models/ml/face/face_with_embedding.dart";
import "package:photos/models/ml/face/person.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/graph_face_clustering.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/services/machine_learning/ml_result.dart";
import "package:photos/services/memories/memory_sources.dart"
    show getVisibleMemoryFiles;
import "package:photos/services/memory_lane/memory_lane_cache_service.dart";
import "package:photos/utils/face/face_thumbnail_cache.dart";

class MemoryLaneService {
  MemoryLaneService._internal();

  static final MemoryLaneService instance = MemoryLaneService._internal();

  static const _minimumYears = 2;
  static const _minimumFacesPerYear = 4;
  static const _recomputeCooldown = Duration(hours: 2);
  static const _timelineLogicVersion = 5;
  static const _minimumFaceSidePixels = 128;

  final Logger _logger = Logger("MemoryLaneService");
  final MemoryLaneCacheService _cacheService = MemoryLaneCacheService.instance;
  MLDataDB get _mlDataDB => MLDataDB.localGalleryInstance;
  final TaskQueue<_TimelineRequest, void> _precomputeQueue = TaskQueue(
    maxConcurrentTasks: 1,
    taskTimeout: const Duration(minutes: 5),
    maxQueueSize: 1000,
  );
  final TaskQueue<String, void> _cropReadinessQueue = TaskQueue(
    maxConcurrentTasks: 1,
    taskTimeout: const Duration(minutes: 5),
    maxQueueSize: 1000,
  );

  final ValueNotifier<Set<String>> readyPersonIds = ValueNotifier<Set<String>>(
    {},
  );

  final Map<String, _TimelineRequest> _pendingRequests = {};
  final Set<String> _cropReadinessInFlight = {};
  MemoryLanePersonTimeline? _failedRepair;
  final _backfillDebouncer = Debouncer(
    const Duration(seconds: 15),
    executionInterval: const Duration(seconds: 15),
    leading: true,
  );
  final _fileRefresh = Debouncer(
    const Duration(milliseconds: 250),
    executionInterval: const Duration(seconds: 2),
    leading: true,
  );
  final _changedDates = <String>{};
  int _fileVersion = 0;
  int _rosterVersion = 0;
  (int, int) get _revision => (_rosterVersion, _fileVersion);
  int _lastFullScan = 0;
  bool _forceFullScan = false;
  int _pendingCountChecks = 1;
  Set<String> _topNClusters = {};

  bool get isFeatureEnabled => hasGrantedMLConsent;
  bool _initialized = false;
  bool _hasRoster = false;

  Future<void> init() async {
    if (_initialized) {
      return;
    }
    try {
      await _cacheService.init();
      await _cacheService.ensureComputeLogVersion(_timelineLogicVersion);
      Bus.instance.on<PeopleChangedEvent>().listen(_handlePeopleChange);
      Bus.instance.on<LocalPhotosUpdatedEvent>().listen((event) {
        if (event.affectsSemanticResults && isFeatureEnabled) {
          _changedDates.addAll(event.changedDateIDs);
          _fileVersion++;
          // The initial scan includes these changes once the roster is known.
          if (_hasRoster) _fileRefresh.run(_refreshReadyPersonIds);
        }
      });
      Bus.instance.on<MLConsentChangedEvent>().listen((event) {
        _rosterVersion++;
        if (!event.enabled) {
          _hasRoster = false;
          _failedRepair = null;
          _changedDates.clear();
          if (readyPersonIds.value.isNotEmpty) readyPersonIds.value = {};
          for (final id in _pendingRequests.keys.toList()) {
            _cancelRequest(id);
          }
        }
        _backfillDebouncer.cancelDebounce();
        _fileRefresh.cancelDebounce();
        _pendingCountChecks++;
        if (event.enabled) unawaited(_queueFullRecompute());
      });
      _initialized = true;
      await _queueFullRecompute();
    } catch (e, s) {
      _logger.severe("Initialization failed", e, s);
    }
  }

  Future<void> _queueFullRecompute({bool force = false}) async {
    if (!isFeatureEnabled) {
      return;
    }
    // A targeted edit can supersede this snapshot without replacing the
    // scan. Keep its outstanding work until one full pass succeeds.
    _forceFullScan |= force;
    final scan = ++_lastFullScan;
    for (var attempt = 0; attempt < 2; attempt++) {
      final version = ++_rosterVersion;
      await _scanRoster(version, force: _forceFullScan);
      if (scan != _lastFullScan || !isFeatureEnabled) return;
      if (version == _rosterVersion) {
        _forceFullScan = false;
        return;
      }
    }
    _backfillDebouncer.run(_queueFullRecompute);
  }

  Future<void> _scanRoster(int version, {required bool force}) async {
    final pending = _pendingCountChecks;
    final checkCounts = pending > 0 && !force;
    final persons = PersonService.isInitialized
        ? await PersonService.instance.getPersons()
        : const <PersonEntity>[];
    final assigned = <String>{
      for (final person in persons) ...person.data.assigned,
    };
    final cache = await _cacheService.getCache();
    Set<String> clusters;
    try {
      clusters = await _mlDataDB.getClustersForMemoryLane(assigned);
    } catch (e, s) {
      _logger.severe("getClustersForMemoryLane failed:", e, s);
      clusters = cache.timelines.entries
          .where(
            (entry) => entry.value.isCluster && !assigned.contains(entry.key),
          )
          .map((entry) => entry.key)
          .toSet();
    }
    // A manual assignment can absorb a cluster while the scan is running.
    if (version != _rosterVersion) return;
    _topNClusters = clusters;
    _hasRoster = true;
    await _refreshReadyPersonIds(roster: persons);
    if (version != _rosterVersion) return;

    // Incremental joins report absorbed groups, not the receiving person.
    // Check all named groups in one read before bypassing the cooldown.
    final now = DateTime.now().microsecondsSinceEpoch;
    Map<String, int>? counts;
    if (checkCounts && assigned.isNotEmpty && cache.computeLog.isNotEmpty) {
      try {
        counts = await _mlDataDB.clusterIdToFaceCount();
      } catch (e, s) {
        _pendingCountChecks++;
        _logger.warning("Loading face counts failed", e, s);
      }
    }
    if (version != _rosterVersion) return;
    // Joins reported during the scan still need their own count check.
    _pendingCountChecks -= pending;
    for (final person in persons) {
      if (person.data.isIgnored) continue;
      final id = person.remoteID;
      if (!force && _inCooldown(cache, id, now)) {
        if (counts == null) continue;
        final count = person.data.assigned
            .map((group) => counts![group] ?? 0)
            .sum;
        if (count == cache.computeLog[id]!.faceCount) continue;
      }
      // A pending first computation may already have read the pre-join faces.
      schedulePersonRecompute(id, force: force || checkCounts);
    }
    final active = {
      ..._topNClusters,
      for (final person in persons)
        if (!person.data.isIgnored) person.remoteID,
    };
    for (final timeline in cache.allTimelines) {
      if (!active.contains(timeline.personId)) {
        unawaited(_invalidateTimeline(timeline.personId));
      }
    }
    for (final cluster in _topNClusters) {
      if (!force && _inCooldown(cache, cluster, now)) continue;
      schedulePersonRecompute(cluster, isCluster: true, force: force);
    }
  }

  void schedulePersonRecompute(
    String personId, {
    bool isCluster = false,
    bool force = false,
  }) {
    if (personId.isEmpty) {
      return;
    }
    if (_pendingRequests.containsKey(personId)) {
      if (!force) return;
      _cancelRequest(personId);
    }
    final request = _TimelineRequest(force);
    _pendingRequests[personId] = request;
    _precomputeQueue
        .addTask(request, () async {
          try {
            await _recomputeTimelineForPerson(
              personId,
              isCluster: isCluster,
              request: request,
            );
          } finally {
            if (identical(_pendingRequests[personId], request)) {
              _pendingRequests.remove(personId);
            }
          }
        })
        .catchError((e, s) {
          if (identical(_pendingRequests[personId], request)) {
            _pendingRequests.remove(personId);
          }
          if (e is! TaskQueueCancelledException) {
            _logger.severe("Recompute failed for $personId", e, s);
          }
        });
  }

  Future<void> ensureTimelineReachability(
    String personId, {
    bool isCluster = false,
  }) async {
    if (!isFeatureEnabled ||
        personId.isEmpty ||
        (isCluster && !_topNClusters.contains(personId))) {
      return;
    }
    final result = await _verifiedTimeline(personId, isCluster: isCluster);
    if (result == null) {
      schedulePersonRecompute(personId, isCluster: isCluster);
      return;
    }
    final version = _revision;
    if (result.person?.data.canShowInMemories ?? true) {
      await _scheduleTimelinesForMemoriesStrip({personId}, only: personId);
    }
    if (version == _revision && isFeatureEnabled) {
      readyPersonIds.value = {...readyPersonIds.value, personId};
    }
  }

  Future<MemoryLanePersonTimeline?> getTimeline(
    String personId, {
    bool isCluster = false,
    bool forMemories = false,
  }) async => (await _verifiedTimeline(
    personId,
    isCluster: isCluster,
    forMemories: forMemories,
  ))?.timeline;

  Future<({MemoryLanePersonTimeline timeline, PersonEntity? person})?>
  _verifiedTimeline(
    String personId, {
    required bool isCluster,
    bool forMemories = false,
  }) async {
    // A file update can supersede the check even when this timeline is intact.
    for (var attempt = 0; attempt < 2 && isFeatureEnabled; attempt++) {
      final version = _revision;
      final timeline = await _cacheService.getTimeline(personId);
      if (timeline == null ||
          timeline.isCluster != isCluster ||
          !timeline.isEligible ||
          timeline.entries.isEmpty) {
        return null;
      }
      final visible = await _visibleTimelines([
        timeline,
      ], forMemories: forMemories);
      final present = visible.containsKey(personId);
      final ready = present && await _areTimelineFaceCropsCached(timeline);
      final latest = await _cacheService.getTimeline(personId);
      if (version != _revision || !identical(latest, timeline)) continue;
      if (!isFeatureEnabled) return null;
      if (ready) return (timeline: timeline, person: visible[personId]);
      if (present) {
        _removeReady(personId);
        _queueTimelineCropReadiness(personId);
      } else if (!forMemories && !_pendingRequests.containsKey(personId)) {
        await _invalidateTimeline(personId);
        schedulePersonRecompute(personId, isCluster: isCluster, force: true);
      }
      break;
    }
    return null;
  }

  Future<MemoryLanePersonTimeline?> getScheduledMemoriesStripTimeline({
    void Function(PersonEntity?, MemoryLaneSchedule)? onVerified,
  }) async {
    if (!isFeatureEnabled) return null;
    final schedule = await _cacheService.getCurrentMemoriesStripSchedule();
    if (schedule == null) return null;
    final result = await _verifiedTimeline(
      schedule.personID,
      isCluster: schedule.isCluster,
      forMemories: true,
    );
    if (result == null ||
        !await _cacheService.isCurrentSchedule(schedule, result.timeline)) {
      return null;
    }
    onVerified?.call(result.person, schedule);
    return result.timeline;
  }

  Future<bool> isTimelineVisible(
    MemoryLanePersonTimeline timeline, {
    bool forMemories = false,
    LocalPhotosUpdatedEvent? change,
  }) async {
    try {
      if (change != null && change.type != EventType.backgroundSync) {
        final ids = timeline.entries.map((e) => e.fileId).toSet();
        final local = await OfflineFilesDB.instance.getLocalIdsForIntIds(ids);
        if (local.length != ids.length) return false;
        if (!local.values.any(
          (id) =>
              change.affectsContentOf(id) || change.changedDateIDs.contains(id),
        )) {
          return true;
        }
        if (change.isRemoval) return false;
      }
      final visible = await _visibleTimelines([
        timeline,
      ], forMemories: forMemories);
      return visible.containsKey(timeline.personId);
    } catch (e, s) {
      _logger.warning("Could not verify Memory Lane subject", e, s);
      return false;
    }
  }

  // The graph can retain a group's ID and count while replacing its faces.
  // Resolve only the files and faces selected for the requested timelines.
  Future<Map<String, PersonEntity?>> _visibleTimelines(
    List<MemoryLanePersonTimeline> timelines, {
    bool forMemories = false,
    List<PersonEntity>? roster,
    Set<String>? datesChanged,
  }) async {
    if (!isFeatureEnabled) return {};
    // Ineligible timelines have no entries. Map corrected photos back to
    // their subjects so restoring a year can bypass the compute cooldown.
    final correctedFaces = <String>{};
    if (datesChanged != null && _changedDates.isNotEmpty) {
      final ids = await OfflineFilesDB.instance.getLocalIntIdsForLocalIds(
        _changedDates,
      );
      for (final id in ids.values) {
        final faces = await _mlDataDB.getFacesForGivenFileID(id);
        if (faces != null) {
          correctedFaces.addAll(faces.map((face) => face.faceID));
        }
      }
    }
    if (timelines.isEmpty && correctedFaces.isEmpty) return {};
    final entries = timelines.expand((timeline) => timeline.entries);
    final named = [
      for (final t in timelines)
        if (!t.isCluster) t.personId,
    ];
    final persons = <String, PersonEntity>{
      if (named.isNotEmpty && PersonService.isInitialized)
        for (final person
            in roster ?? await PersonService.instance.getCertainPersons(named))
          person.remoteID: person,
    };
    final files = await getTimelineFiles(entries.map((e) => e.fileId).toSet());
    final groups = await _mlDataDB.getFaceIdsToClusterIds({
      ...correctedFaces,
      for (final e in entries) e.faceId,
    });
    final owners = await _mlDataDB.getClusterIDToPersonID();
    for (final face in correctedFaces) {
      final group = groups[face];
      if (group != null) datesChanged?.add(owners[group] ?? group);
    }
    final visible = <String, PersonEntity?>{};
    for (final timeline in timelines) {
      final id = timeline.personId;
      final person = persons[id]?.data;
      if (!timeline.isCluster &&
          (person == null ||
              (forMemories ? !person.canShowInMemories : person.isIgnored))) {
        continue;
      }
      final cutoff = _eligibleCreationTimeCutoffMicros(person?.birthDate);
      if (timeline.entries.any((entry) {
        final file = files[entry.fileId];
        if (file != null && file.captureWallClock != entry.creationTimeMicros) {
          datesChanged?.add(id);
          return true;
        }
        return file == null ||
            (cutoff != null && file.captureWallClock < cutoff);
      })) {
        continue;
      }
      if (_timelineFacesMissing(timeline, groups, owners)) continue;
      visible[id] = persons[id];
    }
    return visible;
  }

  bool _timelineFacesMissing(
    MemoryLanePersonTimeline timeline,
    Map<String, String?> groups,
    Map<String, String> owners,
  ) => timeline.entries.any((entry) {
    final group = groups[entry.faceId];
    if (group == null || tryGetFileIdFromFaceId(entry.faceId) != entry.fileId) {
      return true;
    }
    return timeline.isCluster
        ? group != timeline.personId || owners.containsKey(group)
        : owners[group] != timeline.personId;
  });

  bool hasReadyTimelineSync(String personId, {bool isCluster = false}) {
    if (!isFeatureEnabled) {
      return false;
    }
    return readyPersonIds.value.contains(personId);
  }

  Future<bool> _areTimelineFaceCropsCached(
    MemoryLanePersonTimeline timeline,
  ) async {
    if (!timeline.isEligible || timeline.entries.isEmpty) {
      return false;
    }
    return areFullFaceCropsCached(
      timeline.entries.map((entry) => entry.faceId),
      useTempCache: false,
    );
  }

  void _queueTimelineCropReadiness(String personId) {
    if (!_cropReadinessInFlight.add(personId)) return;
    _cropReadinessQueue
        .addTask(personId, () async {
          try {
            await _repairTimelineCropReadiness(personId);
          } finally {
            _cropReadinessInFlight.remove(personId);
          }
        })
        .catchError((e, s) {
          _cropReadinessInFlight.remove(personId);
          _logger.warning("Crop repair task failed for $personId", e, s);
        });
  }

  Future<void> _repairTimelineCropReadiness(String personId) async {
    if (!isFeatureEnabled) {
      return;
    }
    final timeline = await _cacheService.getTimeline(personId);
    if (timeline == null ||
        !timeline.isEligible ||
        timeline.entries.isEmpty ||
        !await isTimelineVisible(timeline)) {
      _removeReady(personId);
      return;
    }
    final fileIds = timeline.entries.map((entry) => entry.fileId).toSet();
    final filesById = await getTimelineFiles(fileIds);
    final cropsReady = await _ensureFaceCrops(
      personId,
      timeline.entries,
      filesById,
    );
    if (!cropsReady) {
      _logger.warning("Crop repair failed for $personId");
      final slot = await _cacheService.getCurrentMemoriesStripSchedule();
      if (slot?.personID == personId && isFeatureEnabled) {
        // A replacement may already be scheduled, or still computing.
        _failedRepair = timeline;
        await _refreshReadyPersonIds();
        return;
      }
    }
    await _refreshReadyPersonIds(only: personId);
  }

  void _removeReady(String id) {
    if (readyPersonIds.value.contains(id)) {
      readyPersonIds.value = {...readyPersonIds.value}..remove(id);
    }
  }

  void _cancelRequest(String id) {
    final pending = _pendingRequests.remove(id);
    if (pending != null) {
      pending.isRevoked = true;
      _precomputeQueue.removeTask(pending);
    }
  }

  Future<void> _invalidateTimeline(String id) async {
    _cancelRequest(id);
    _removeReady(id);
    await _cacheService.removeTimeline(id);
  }

  void _handlePeopleChange(PeopleChangedEvent event) {
    if (!isFeatureEnabled) return;
    if (event.person != null ||
        event.type == PeopleEventType.removedFaceFromCluster) {
      _rosterVersion++;
    }
    unawaited(_processPeopleChange(event));
  }

  Future<void> _processPeopleChange(PeopleChangedEvent event) async {
    final person = event.person;
    if (person == null) {
      if (event.type == PeopleEventType.removedFaceFromCluster) {
        await _invalidateTimeline(event.source);
        if (_topNClusters.contains(event.source)) {
          schedulePersonRecompute(event.source, isCluster: true, force: true);
        }
      } else if (event.type == PeopleEventType.regroupedFaces) {
        _backfillDebouncer.cancelDebounce();
        await _queueFullRecompute(force: true);
      } else {
        if (event.mayHavePersonJoins) _pendingCountChecks++;
        _backfillDebouncer.run(_queueFullRecompute);
      }
      return;
    }
    for (final id in person.data.assigned) {
      if (_topNClusters.remove(id)) {
        await _invalidateTimeline(id);
      }
    }
    if (person.data.hideFromMemories) {
      await _cacheService.updateMemoriesStripSchedule({
        person.remoteID,
        ...person.data.assigned,
      }, null);
    }
    if (person.data.isIgnored ||
        event.type == PeopleEventType.removedFaceFromCluster) {
      await _invalidateTimeline(person.remoteID);
    }
    if (!person.data.canShowInMemories) {
      _fileRefresh.run(_refreshReadyPersonIds);
      if (person.data.isIgnored) return;
    }
    final logEntry = await _cacheService.getComputeLogEntry(person.remoteID);
    if (logEntry == null ||
        event.type == PeopleEventType.addedClusterToPerson ||
        _pendingRequests.containsKey(person.remoteID) ||
        (logEntry.birthDate ?? "") != (person.data.birthDate ?? "")) {
      _removeReady(person.remoteID);
      schedulePersonRecompute(person.remoteID, force: true);
    }
  }

  bool _inCooldown(MemoryLaneCachePayload cache, String id, int now) {
    if (cache.computeLog[id]?.logicVersion != _timelineLogicVersion) {
      return false;
    }
    // A worker can regroup faces while Gallery is closed, retaining the ID.
    final updated = cache[id]?.updatedAtMicros ?? 0;
    return updated > now - _recomputeCooldown.inMicroseconds &&
        updated >= GraphFaceClustering.lastRegroupedAt;
  }

  Future<void> _recomputeTimelineForPerson(
    String personId, {
    required bool isCluster,
    required _TimelineRequest request,
  }) async {
    if (!isFeatureEnabled || request.isRevoked) {
      return;
    }
    if (!isCluster && !PersonService.isInitialized) {
      _logger.warning(
        "Recompute skipped for $personId: PersonService unavailable",
      );
      return;
    }

    final person = isCluster
        ? null
        : await PersonService.instance.getPerson(personId);
    if (!isCluster) {
      if (person == null || person.data.isIgnored) {
        await _invalidateTimeline(personId);
        return;
      }
    }

    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    if (!request.force &&
        _inCooldown(await _cacheService.getCache(), personId, nowMicros)) {
      return;
    }

    final faceIds = isCluster
        ? await _mlDataDB.getFaceIDsForCluster(personId)
        : await _mlDataDB.getFaceIDsForPerson(personId);
    final (timeline, filesById) = await _computeTimeline(
      faceIds,
      personId,
      nowMicros,
      _eligibleCreationTimeCutoffMicros(person?.data.birthDate),
      isCluster: isCluster,
    );
    if (request.isRevoked || !isFeatureEnabled) return;
    if (timeline.isEligible && !await isTimelineVisible(timeline)) {
      return;
    }
    await _cacheService.upsertTimelineAndLog(
      timeline,
      MemoryLaneComputeLogEntry(
        personId: personId,
        name: person?.data.name,
        birthDate: person?.data.birthDate,
        faceCount: faceIds.length,
        lastComputedMicros: nowMicros,
        logicVersion: _timelineLogicVersion,
        isCluster: isCluster,
      ),
      () =>
          isFeatureEnabled &&
          (!isCluster || _topNClusters.contains(personId)) &&
          !request.isRevoked &&
          identical(_pendingRequests[personId], request),
    );
    if (!timeline.isEligible) {
      // A confirmed withdrawal may leave today's slot open for another subject.
      final slots = (await _cacheService.getCache()).memoriesStripSchedule;
      await _refreshReadyPersonIds(
        only: slots.containsKey(personId) ? null : personId,
      );
      return;
    }
    final cropsReady = await _ensureFaceCrops(
      personId,
      timeline.entries,
      filesById,
    );
    if (request.isRevoked || !isFeatureEnabled) return;
    await _refreshReadyPersonIds(only: personId);
    if (!cropsReady) {
      _logger.warning("Crop repair failed for $personId");
      _queueTimelineCropReadiness(personId);
    }
  }

  Future<(MemoryLanePersonTimeline, Map<int, EnteFile>)> _computeTimeline(
    Iterable<String> faceIds,
    String personId,
    int nowMicros,
    int? minCreationTimeMicros, {
    required bool isCluster,
  }) async {
    if (faceIds.isEmpty) {
      return (
        MemoryLanePersonTimeline(
          personId: personId,
          isEligible: false,
          updatedAtMicros: nowMicros,
          entries: const [],
          isCluster: isCluster,
        ),
        const <int, EnteFile>{},
      );
    }

    final List<int> uniqueFileIds = faceIds
        .map(getFileIdFromFaceId<int>)
        .toSet()
        .toList();
    final fileMap = await getTimelineFiles(uniqueFileIds);
    final faces = <_TimelineFaceData>[];
    final facesByFileId = <int, Map<String, FaceWithoutEmbedding>>{};
    for (final faceId in faceIds) {
      final fileId = getFileIdFromFaceId<int>(faceId);
      final file = fileMap[fileId];
      if (file == null || file.fileType == FileType.video) {
        continue;
      }
      if ((file.creationTime ?? 0) <= 0) {
        continue;
      }
      Map<String, FaceWithoutEmbedding>? facesForFile = facesByFileId[fileId];
      if (facesForFile == null) {
        final fetchedFaces = await _mlDataDB.getFacesForGivenFileID(fileId);
        if (fetchedFaces == null) {
          facesForFile = {};
        } else {
          facesForFile = {for (final face in fetchedFaces) face.faceID: face};
        }
        facesByFileId[fileId] = facesForFile;
      }
      final faceDetails = facesForFile[faceId];
      if (faceDetails != null && _isTooSmallForMemoryLane(faceDetails)) {
        continue;
      }
      final faceScore = faceDetails?.score ?? 0.0;
      final blurScore = faceDetails?.blur ?? 0.0;
      final captureTime = file.captureWallClock;
      faces.add(
        _TimelineFaceData(
          faceId: faceId,
          fileId: fileId,
          creationTimeMicros: captureTime,
          year: wallClockDateTime(captureTime).year,
          score: faceScore,
          blur: blurScore,
        ),
      );
    }

    if (minCreationTimeMicros != null) {
      faces.removeWhere(
        (face) => face.creationTimeMicros < minCreationTimeMicros,
      );
    }

    if (faces.isEmpty) {
      return (
        MemoryLanePersonTimeline(
          personId: personId,
          isEligible: false,
          updatedAtMicros: nowMicros,
          entries: const [],
          isCluster: isCluster,
        ),
        fileMap,
      );
    }

    final selectionResult = await Computer.shared().compute(
      _selectTimelineEntriesTask,
      param: {
        "faces": faces.map((face) => face.toJson()).toList(),
        "minYears": _minimumYears,
        "minFaces": _minimumFacesPerYear,
        "minCreationTime": minCreationTimeMicros,
      },
      taskName: "faces_timeline_select",
    );

    if (!(selectionResult["isEligible"] as bool)) {
      return (
        MemoryLanePersonTimeline(
          personId: personId,
          isEligible: false,
          updatedAtMicros: nowMicros,
          entries: const [],
          isCluster: isCluster,
        ),
        fileMap,
      );
    }

    final entriesJson = (selectionResult["entries"] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    final entries = entriesJson
        .map(
          (entryJson) => MemoryLaneEntry(
            faceId: entryJson["faceId"] as String,
            fileId: entryJson["fileId"] as int,
            creationTimeMicros: entryJson["creationTime"] as int,
            year: entryJson["year"] as int,
          ),
        )
        .toList();

    return (
      MemoryLanePersonTimeline(
        personId: personId,
        isEligible: true,
        updatedAtMicros: nowMicros,
        entries: entries,
        isCluster: isCluster,
      ),
      fileMap,
    );
  }

  bool _isTooSmallForMemoryLane(FaceWithoutEmbedding face) {
    final imageWidth = face.fileInfo?.imageWidth ?? 0;
    final imageHeight = face.fileInfo?.imageHeight ?? 0;
    if (imageWidth <= 0 || imageHeight <= 0) {
      return false;
    }
    final box = face.detection.box;
    final shortSidePixels = min(
      box.width * imageWidth,
      box.height * imageHeight,
    );
    return shortSidePixels < _minimumFaceSidePixels;
  }

  Future<bool> _ensureFaceCrops(
    String personId,
    List<MemoryLaneEntry> entries,
    Map<int, EnteFile> fileMap,
  ) async {
    if (entries.isEmpty) {
      return false;
    }
    final byFile = groupBy(entries, (entry) => entry.fileId);
    var allCropsReady = true;
    for (final group in byFile.entries) {
      if (group.value.isEmpty) {
        continue;
      }
      final file = fileMap[group.key];
      if (file == null) {
        allCropsReady = false;
        _logger.warning("Missing file ${group.key} for $personId crops");
        continue;
      }
      final faces = await _mlDataDB.getFacesForGivenFileID(group.key) ?? [];
      if (faces.isEmpty) {
        allCropsReady = false;
        _logger.warning("No faces for $personId file ${group.key}");
        continue;
      }
      final selectedFaces = group.value
          .map(
            (entry) =>
                faces.firstWhereOrNull((face) => face.faceID == entry.faceId),
          )
          .whereType<FaceWithoutEmbedding>()
          .toList();
      if (selectedFaces.length != group.value.length) {
        allCropsReady = false;
        _logger.warning("Missing faces for $personId file ${group.key}");
        continue;
      }
      final cropMap = await getCachedFaceCrops(
        file,
        selectedFaces,
        useFullFile: true,
        useTempCache: false,
      );
      if (cropMap == null) {
        allCropsReady = false;
        continue;
      }
      if (selectedFaces.any((face) => (cropMap[face.faceID] ?? []).isEmpty)) {
        allCropsReady = false;
        _logger.warning("Missing crop for $personId file ${group.key}");
        continue;
      }
    }
    return allCropsReady;
  }

  Future<void> prewarmTimelineFrames(
    String personId, {
    bool isCluster = false,
    int frameCount = 6,
  }) async {
    if (!isFeatureEnabled) {
      return;
    }
    try {
      final timeline = await getTimeline(personId, isCluster: isCluster);
      if (timeline == null) return;
      final entries = timeline.entries.take(frameCount).toList();
      if (entries.isEmpty) {
        return;
      }
      final uniqueFileIds = entries
          .map((entry) => entry.fileId)
          .toSet()
          .toList();
      final filesById = await getTimelineFiles(uniqueFileIds);
      final Map<int, Future<List<FaceWithoutEmbedding>?>> facesFutures = {};
      for (final entry in entries) {
        final file = filesById[entry.fileId];
        if (file == null) {
          continue;
        }
        final facesFuture = facesFutures.putIfAbsent(
          entry.fileId,
          () => _mlDataDB.getFacesForGivenFileID(entry.fileId),
        );
        final faces = await facesFuture;
        final face = faces?.firstWhereOrNull(
          (element) => element.faceID == entry.faceId,
        );
        if (face == null) {
          continue;
        }
        await getCachedFaceCrops(
          file,
          [face],
          useFullFile: true,
          useTempCache: false,
        );
      }
    } catch (e, s) {
      _logger.fine("Prewarm failed for $personId", e, s);
    }
  }

  Future<void> _refreshReadyPersonIds({
    String? only,
    List<PersonEntity>? roster,
  }) async {
    final version = _revision;
    final current = <String>{};
    final eligible = <String>{};
    final datesChanged = <String>{};
    final repair = <String>{};
    try {
      final cache = await _cacheService.getCache();
      final timelines = only == null ? cache.allTimelines : [?cache[only]];
      final candidates = timelines
          .where((t) => t.isEligible && t.entries.isNotEmpty)
          .toList();
      final visible = await _visibleTimelines(
        candidates,
        roster: roster,
        datesChanged:
            only == null &&
                (cache.timelines.isNotEmpty || _pendingRequests.isNotEmpty)
            ? datesChanged
            : null,
      );
      for (final t in candidates) {
        if (version != _revision) break;
        final id = t.personId;
        if (!visible.containsKey(id)) continue;
        final canShow =
            visible[id]?.data.canShowInMemories ?? _topNClusters.contains(id);
        if (await _areTimelineFaceCropsCached(t)) {
          current.add(id);
          if (canShow) eligible.add(id);
        } else if (canShow) {
          repair.add(id);
        }
      }
      if (only == null &&
          version == _revision &&
          !identical(
            cache.timelines,
            (await _cacheService.getCache()).timelines,
          )) {
        _fileRefresh.run(_refreshReadyPersonIds);
        return;
      }
      if (version == _revision && only == null) {
        _changedDates.clear();
        for (final id in datesChanged) {
          if (cache[id] == null && !_pendingRequests.containsKey(id)) continue;
          schedulePersonRecompute(
            id,
            isCluster: cache[id]?.isCluster ?? _topNClusters.contains(id),
            force: true,
          );
        }
      }
    } catch (e, s) {
      // Never discard a schedule because verification failed.
      _logger.warning("Could not verify Memory Lane timelines", e, s);
      if (version == _revision) {
        if (only == null) {
          readyPersonIds.value = {};
        } else {
          _removeReady(only);
        }
      }
      return;
    }
    if (!isFeatureEnabled) return;
    if (version != _revision) {
      // A targeted person change alone won't recheck the other affected files.
      if (roster == null && only == null && version.$2 == _fileVersion) {
        _fileRefresh.run(_refreshReadyPersonIds);
      }
      return;
    }
    // A temporary gap cannot reserve a new slot or erase a seen timestamp.
    final changed = await _scheduleTimelinesForMemoriesStrip(
      eligible,
      only: only,
      retain: {...repair, ...datesChanged},
    );
    if (version != _revision || !isFeatureEnabled) return;
    if (only == null) {
      if (changed || !setEquals(current, readyPersonIds.value)) {
        readyPersonIds.value = current;
      }
    } else {
      readyPersonIds.value = {...readyPersonIds.value}
        ..remove(only)
        ..addAll(current);
    }
    if (only == null && repair.isNotEmpty) {
      final slot = await _cacheService.getCurrentMemoriesStripSchedule();
      if (version != _revision) return;
      _queueTimelineCropReadiness(
        slot != null && repair.contains(slot.personID)
            ? slot.personID
            : repair.first,
      );
    }
  }

  Future<Map<int, EnteFile>> getTimelineFiles(Iterable<int> fileIds) =>
      getVisibleMemoryFiles(fileIds);

  Future<({Uint8List oldest, Uint8List newest})?> getOldestAndNewestFaceCrops(
    MemoryLanePersonTimeline timeline,
  ) async {
    if (timeline.entries.isEmpty) return null;
    final entries = [timeline.entries.first, timeline.entries.last];
    final files = await getTimelineFiles(
      entries.map((entry) => entry.fileId).toList(),
    );
    final crops = <Uint8List>[];
    for (final entry in entries) {
      final file = files[entry.fileId];
      if (file == null) return null;
      final faces = await _mlDataDB.getFacesForGivenFileID(entry.fileId);
      final face = faces?.firstWhereOrNull((f) => f.faceID == entry.faceId);
      if (face == null) return null;
      final crop = (await getCachedFaceCrops(file, [
        face,
      ], useTempCache: false))?[entry.faceId];
      if (crop == null) return null;
      crops.add(crop);
    }
    return (oldest: crops.first, newest: crops.last);
  }

  Future<bool> _scheduleTimelinesForMemoriesStrip(
    Set<String> eligibleIds, {
    String? only,
    Set<String> retain = const {},
  }) async {
    if (!isFeatureEnabled || !_hasRoster) return false;
    final scheduleWindowMicros =
        MemoryLaneSchedule.displayDuration.inMicroseconds;
    final cooldownMicros = const Duration(days: 30).inMicroseconds;
    final version = _revision;
    final cache = await _cacheService.getCache();
    if (version != _revision || !isFeatureEnabled) return false;
    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    final slots = cache.memoriesStripSchedule;
    final invalid = <String>{};
    for (final entry in slots.entries) {
      final age = nowMicros - entry.value.beginShowingAt;
      // Keep display history. A targeted check can only retire its own slot.
      if (age >= cooldownMicros ||
          (age < scheduleWindowMicros &&
              (only == null || only == entry.key) &&
              !eligibleIds.contains(entry.key) &&
              !retain.contains(entry.key))) {
        invalid.add(entry.key);
      }
    }

    final valid = slots.entries.where((entry) => !invalid.contains(entry.key));
    final current = valid.firstWhereOrNull((e) {
      final age = nowMicros - e.value.beginShowingAt;
      return age >= 0 && age < scheduleWindowMicros;
    });
    final next = minBy(
      valid.where((e) => e.value.beginShowingAt > nowMicros),
      (e) => e.value.beginShowingAt,
    );
    if (current == null ||
        !identical(_failedRepair, cache[current.key]) ||
        eligibleIds.contains(current.key)) {
      _failedRepair = null;
    }
    final failed = _failedRepair;
    final active = current != null && failed == null;
    MemoryLaneSchedule? schedule;
    MemoryLaneSchedule? deferred;
    if (!active || next == null) {
      final ids =
          eligibleIds
              .where((id) => !slots.containsKey(id) || invalid.contains(id))
              .toList()
            ..shuffle();
      // Bring a verified future card forward if the current one was withdrawn.
      final id = !active && next != null && eligibleIds.contains(next.key)
          ? next.key
          : ids.firstOrNull;
      final timeline = id == null ? null : cache[id];
      if (timeline != null &&
          timeline.isEligible &&
          timeline.entries.isNotEmpty) {
        // If both slots need repairs, let the replacement finish the
        // current window and keep the failed card in cooldown history.
        final keepNext = current != null && next != null && next.key != id;
        final begin = keepNext
            ? current.value.beginShowingAt
            : active
            ? current.value.beginShowingAt + scheduleWindowMicros
            : nowMicros;
        schedule = MemoryLaneSchedule(
          personID: timeline.personId,
          isCluster: timeline.isCluster,
          beginShowingAt: begin,
          lastCompletelySeenAt: id == next?.key
              ? next?.value.lastCompletelySeenAt
              : null,
        );
        final waiting = failed == null ? next : current;
        final end = begin + scheduleWindowMicros;
        if (waiting != null &&
            waiting.key != id &&
            waiting.value.beginShowingAt < end) {
          deferred = MemoryLaneSchedule(
            personID: waiting.key,
            isCluster: waiting.value.isCluster,
            beginShowingAt: keepNext ? begin - scheduleWindowMicros : end,
            lastCompletelySeenAt: waiting.value.lastCompletelySeenAt,
          );
        }
      }
    }
    final id = schedule?.personID;
    try {
      return await _cacheService.updateMemoriesStripSchedule(
        invalid,
        schedule,
        deferred: deferred,
        isCurrent: (current) =>
            version == _revision &&
            isFeatureEnabled &&
            identical(slots, current.memoriesStripSchedule) &&
            (failed == null || identical(failed, current[failed.personId])) &&
            (id == null || identical(cache[id], current[id])),
      );
    } catch (e, s) {
      _logger.warning("Could not schedule Memory Lane", e, s);
      return false;
    }
  }
}

class _TimelineRequest {
  final bool force;
  bool isRevoked = false;

  _TimelineRequest(this.force);
}

class _TimelineFaceData {
  final String faceId;
  final int fileId;
  final int creationTimeMicros;
  final int year;
  final double score;
  final double blur;

  const _TimelineFaceData({
    required this.faceId,
    required this.fileId,
    required this.creationTimeMicros,
    required this.year,
    required this.score,
    required this.blur,
  });

  Map<String, dynamic> toJson() => {
    "faceId": faceId,
    "fileId": fileId,
    "creationTime": creationTimeMicros,
    "year": year,
    "score": score,
    "blur": blur,
  };

  factory _TimelineFaceData.fromJson(Map<String, dynamic> json) {
    return _TimelineFaceData(
      faceId: json["faceId"] as String,
      fileId: json["fileId"] as int,
      creationTimeMicros: json["creationTime"] as int,
      year: json["year"] as int,
      score: (json["score"] as num?)?.toDouble() ?? 0.0,
      blur: (json["blur"] as num?)?.toDouble() ?? 0.0,
    );
  }
}

Map<String, dynamic> _selectTimelineEntriesTask(Map<String, dynamic> param) {
  final int minYears = param["minYears"];
  final int minFacesPerYear = param["minFaces"];
  final int? minCreationTimeMicros = param["minCreationTime"];

  final faces = (param["faces"] as List<dynamic>)
      .cast<Map<String, dynamic>>()
      .map(_TimelineFaceData.fromJson)
      .toList();

  if (minCreationTimeMicros != null) {
    faces.removeWhere(
      (face) => face.creationTimeMicros < minCreationTimeMicros,
    );
  }

  if (faces.isEmpty) {
    return {"isEligible": false, "eligibleYearCount": 0};
  }

  final eligible = groupBy(faces, (face) => face.year).entries
      .where((entry) => entry.value.length >= minFacesPerYear)
      .sortedBy((a) => a.key);

  if (eligible.length < minYears) {
    return {"isEligible": false, "eligibleYearCount": eligible.length};
  }

  final selected = eligible
      .expand((entry) => _pickFacesForYear(entry.value))
      .sortedBy((face) => face.creationTimeMicros)
      .map((face) => face.toJson())
      .toList();

  final years = eligible.map((entry) => entry.key).toList();

  return {"isEligible": true, "entries": selected, "years": years};
}

List<_TimelineFaceData> _pickFacesForYear(List<_TimelineFaceData> faces) {
  if (faces.isEmpty) {
    return [];
  }

  final byQuality = faces.sorted((a, b) {
    const highScoreThreshold = 0.8;
    final aIsHighScore = a.score >= highScoreThreshold;
    final bIsHighScore = b.score >= highScoreThreshold;
    if (aIsHighScore != bIsHighScore) {
      return aIsHighScore ? -1 : 1;
    }

    final scoreComparison = b.score.compareTo(a.score);
    if (scoreComparison != 0) {
      return scoreComparison;
    }

    final blurComparison = b.blur.compareTo(a.blur);
    if (blurComparison != 0) {
      return blurComparison;
    }

    return a.creationTimeMicros.compareTo(b.creationTimeMicros);
  });

  final byDays = groupBy(byQuality, (face) {
    final date = wallClockDateTime(face.creationTimeMicros);
    return date.year * 10000 + date.month * 100 + date.day;
  });

  final picks = byDays.values.map((group) => group[0]).take(4).toList();

  if (picks.length == 4) {
    return picks;
  }

  final selectedIds = picks.map((face) => face.faceId).toSet();
  picks.addAll(
    byQuality
        .where((face) => !selectedIds.contains(face.faceId))
        .take(4 - picks.length),
  );

  return picks;
}

int? _eligibleCreationTimeCutoffMicros(String? birthDateString) {
  final birthDate = DateTime.tryParse(birthDateString ?? "");
  if (birthDate == null) {
    return null;
  }
  final year = birthDate.year + 3;
  final lastDay = DateTime.utc(year, birthDate.month + 1, 0).day;
  return DateTime.utc(
    year,
    birthDate.month,
    birthDate.day.clamp(1, lastDay),
  ).microsecondsSinceEpoch;
}
