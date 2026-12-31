import 'dart:async';
import 'dart:io';

import 'package:computer/computer.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Int64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/memories_db.dart';
import 'package:photos/db/ml/db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/models/memories/memories_cache.dart';
import 'package:photos/models/memories/people_memory.dart';
import 'package:photos/models/memories/smart_memory.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/machine_learning/face_ml/person/person_service.dart';
import 'package:photos/services/machine_learning/ml_result.dart';
import 'package:photos/services/memories_cache_service.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/src/rust/api/memories_api.dart' as rust;
import 'package:photos/src/rust/api/ml_db_api.dart'
    show FaceWithoutEmbedding, MlStore;
import 'package:photos/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

final api = TestMemoriesApi();
late final Directory directory;
late final SharedPreferences prefs;

void setUpMemories({TestMemoriesApi? rustApi}) {
  TestWidgetsFlutterBinding.ensureInitialized();

  final paths = PathProviderPlatform.instance;
  setUpAll(() async {
    EntePhotosRust.initMock(api: rustApi ?? api);
    directory = await Directory.systemTemp.createTemp('memories_');
    PathProviderPlatform.instance = _Paths(directory.path);
    SharedPreferences.setMockInitialValues({
      LocalSettings.kCuratedMemoriesEnabled: false,
    });
    prefs = await SharedPreferences.getInstance();
    await Configuration.instance.init(prefs);
    ServiceLocator.instance.init(prefs);
  });
  tearDownAll(() async {
    await (await FilesDB.instance.sqliteAsyncDB).close();
    await (await OfflineFilesDB.instance.asyncDB).close();
    await (await MemoriesDB.localGalleryInstance.database).close();
    PathProviderPlatform.instance = paths;
    await directory.delete(recursive: true);
  });
}

MemoriesCacheService createCache({bool useSingleton = false}) {
  final timers = <Timer>[];
  final cache = runZoned(
    () => useSingleton ? memoriesCacheService : MemoriesCacheService(prefs),
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        final timer = parent.createTimer(zone, duration, callback);
        timers.add(timer);
        return timer;
      },
    ),
  );
  void cancelTimers() {
    for (final timer in timers) {
      timer.cancel();
    }
    timers.clear();
  }

  // A slow widget suite must not trigger the delayed startup refresh.
  cancelTimers();
  addTearDown(() async {
    await cache.clearMemoriesCache(fromDisk: false);
    cancelTimers();
  });
  return cache;
}

File get spotlightsFile =>
    File('${directory.path}/cache/memories_cache_offline');

Future<String> seedPerson(String name, List<String> clusters) async {
  final person = await entityService.addOrUpdate(EntityType.cgroup, {
    'name': name,
    'assigned': clusters,
  });
  addTearDown(() async {
    await entityService.deleteEntry(person.id);
    PersonService.instance.clearCache();
  });
  PersonService.instance.clearCache();
  return person.id;
}

Future<String> seedSpotlights({
  PeopleMemoryType type = PeopleMemoryType.spotlight,
}) async {
  if (!Computer.shared().isRunning) {
    await Computer.shared().turnOn(workersCount: 1);
    addTearDown(Computer.shared().turnOff);
  }
  final personId = await seedPerson('Alice', ['1', '2']);
  await prefs.setBool(LocalSettings.kCuratedMemoriesEnabled, true);
  final db = await FilesDB.instance.sqliteAsyncDB;
  await db.execute(
    "INSERT INTO files (local_id, creation_time, title, modification_time, file_type) "
    "VALUES ('spotlight', 1000000, 'photo.jpg', 0, 0)",
  );
  final key = await OfflineFilesDB.instance.getOrCreateLocalIntId('spotlight');
  final store = await MLDataDB.localGalleryInstance.store as TestMlStore;
  for (final group in ['1', '2', '11']) {
    store.faces[group] = {'${key}_${group}0_200_500_600'};
  }
  addTearDown(() async {
    await prefs.setBool(LocalSettings.kCuratedMemoriesEnabled, false);
    await db.execute("DELETE FROM files WHERE local_id = 'spotlight'");
  });
  final ids = [personId, 'cluster:1', 'cluster:2', 'cluster:11'];
  final now = DateTime.now();
  final cache = MemoriesCache(
    toShowMemories: [
      for (final id in ids)
        ToShowMemory(
          id,
          [key],
          MemoryType.people,
          now.microsecondsSinceEpoch,
          now.add(const Duration(days: 1)).microsecondsSinceEpoch,
          id,
          now.microsecondsSinceEpoch,
          personID: id,
          peopleMemoryType: type,
        ),
    ],
    peopleShownLogs: [for (final id in ids) PeopleShownLog(id, type, 1)],
    clipShownLogs: [],
    tripsShownLogs: [],
    specialShownLogs: [],
    baseLocations: [],
  );
  final file = spotlightsFile;
  await file.create(recursive: true);
  await file.writeAsString(MemoriesCache.encodeToJsonString(cache));
  return personId;
}

class LookupGate {
  final _entered = Completer<void>();
  final _resume = Completer<void>();

  Future<void> get entered =>
      _entered.future.timeout(const Duration(seconds: 3));

  Future<void> wait() {
    if (!_entered.isCompleted) _entered.complete();
    return _resume.future;
  }

  void resume() => _resume.complete();
}

class TestMlStore extends Fake implements MlStore {
  final counts = <String, int>{};
  final faces = <String, Set<String>>{};
  final owners = <String, String>{};
  String? failOnce;
  bool failNextMembership = false;
  LookupGate? pauseScan;
  LookupGate? pauseFaces;
  LookupGate? pauseNextMembership;
  final faceLookups = <int>[];
  final indexedFaces = <int>{};

  @override
  Future<void> deleteClip({required Int64List fileIds}) async {}

  @override
  Future<Map<int, int>> faceIndexedFileIds({
    required int minimumMlVersion,
  }) async => {for (final id in indexedFaces) id: minimumMlVersion};

  @override
  Future<Map<int, int>> clipIndexedFileWithVersion() async => {};

  @override
  Future<List<FaceWithoutEmbedding>> getFacesForGivenFileId({
    required int fileUploadId,
  }) async {
    faceLookups.add(fileUploadId);
    return [
      FaceWithoutEmbedding(
        faceId: '${fileUploadId}_100_200_500_600',
        fileId: fileUploadId,
        score: 0.96,
        detectionJson:
            '{"box":{"x":0.1,"y":0.2,"width":0.4,"height":0.4},'
            '"landmarks":[{"x":0.2,"y":0.3},{"x":0.4,"y":0.3},{"x":0.3,"y":0.4},'
            '{"x":0.2,"y":0.5},{"x":0.4,"y":0.5}]}',
        blur: 100,
        imageHeight: 1024,
        imageWidth: 1024,
      ),
    ];
  }

  @override
  Future<Map<int, Set<String>>> getFileIdToClusterIdSetForCluster({
    required Set<String> clusterIds,
  }) async {
    if (failNextMembership) {
      failNextMembership = false;
      throw StateError('Membership unavailable');
    }
    final result = <int, Set<String>>{};
    for (final id in clusterIds) {
      for (final face in faces[id] ?? const <String>{}) {
        (result[tryGetFileIdFromFaceId(face)!] ??= {}).add(id);
      }
    }
    return result;
  }

  @override
  Future<Map<String, String>> getClusterIdToPersonId() async => Map.of(owners);

  @override
  Future<Map<String, String?>> getFaceIdsToClusterIds({
    required List<String> faceIds,
  }) async {
    final gate = pauseNextMembership;
    pauseNextMembership = null;
    if (gate != null) await gate.wait();
    final membership = {
      for (final group in faces.entries)
        for (final face in group.value) face: group.key,
    };
    return {for (final face in faceIds) face: membership[face]};
  }

  @override
  Future<Map<String, int>> clusterIdToFaceCount() async => counts;

  @override
  Future<Set<String>> getFaceIdsForPerson({required String personId}) async {
    processed.add(personId);
    await pauseFaces?.wait();
    if (personId == failOnce) {
      failOnce = null;
      throw StateError('Face lookup unavailable');
    }
    return {
      ...?faces[personId],
      for (final group in owners.entries)
        if (group.value == personId) ...?faces[group.key],
    };
  }

  final clusters = <String>{};
  final processed = <String>[];
  int scans = 0;

  @override
  Future<Set<String>> getClustersForMemoryLane({
    required Set<String> assigned,
  }) async {
    scans++;
    final snapshot = clusters.difference(assigned);
    await pauseScan?.wait();
    return snapshot;
  }

  @override
  Future<List<String>> getFaceIdsForCluster({required String clusterId}) async {
    processed.add(clusterId);
    await pauseFaces?.wait();
    return faces[clusterId]?.toList() ?? [];
  }
}

class TestMemoriesApi extends Fake implements EntePhotosRustApi {
  final store = TestMlStore();

  @override
  Future<MlStore> crateApiMlDbApiMlStoreOpen({required String path}) async =>
      store;

  int computations = 0;

  @override
  bool crateApiMemoriesApiIsScreenshotName({required String name}) =>
      name == 'Screenshots';

  @override
  Future<List<rust.Memory>> crateApiMemoriesApiComputeSimpleMemories({
    required rust.MemoriesRequest request,
    required rust.Period period,
  }) async {
    computations++;
    expect(request.files, isEmpty);
    return [];
  }
}

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getTemporaryPath() async => path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}
