import 'dart:async';
import 'dart:io';

import 'package:computer/computer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/memories_changed_event.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/main.dart' as app show isProcessBg;
import 'package:photos/models/memories/memories_cache.dart';
import 'package:photos/models/memories/people_memory.dart';
import 'package:photos/models/memory_lane/memory_lane_models.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/home_widget_service.dart';
import 'package:photos/services/machine_learning/face_ml/person/person_service.dart';
import 'package:photos/services/memories/memory_sources.dart';
import 'package:photos/services/memories_cache_service.dart';
import 'package:photos/services/memory_home_widget_service.dart';
import 'package:photos/services/memory_lane/memory_lane_cache_service.dart';
import 'package:photos/services/memory_lane/memory_lane_service.dart';
import 'package:photos/services/search_service.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart' show waitForLaneRefresh;

void main() {
  setUpMemories();

  test('empty simple memories settle until explicitly invalidated', () async {
    final cache = createCache();
    var changes = 0;
    final subscription = Bus.instance.on<MemoriesChangedEvent>().listen((_) {
      changes++;
      // Mirror the strip's event-driven reload, capped so a regression fails
      // instead of leaving an unbounded loop running in the test process.
      if (changes < 4) unawaited(cache.getMemories());
    });
    try {
      for (var i = 0; i < 5; i++) {
        expect(await cache.getMemories(), isEmpty);
      }
      await Future<void>.delayed(Duration.zero);
      expect(api.computations, 1);
      expect(changes, 1);

      await cache.updateCache(forced: true);
      expect(await cache.getMemories(), isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(api.computations, 2);
      expect(changes, 2);

      final refreshed = Bus.instance.on<MemoriesChangedEvent>().first;
      Bus.instance.fire(LocalPhotosUpdatedEvent([], source: 'loadedPhoto'));
      await refreshed.timeout(const Duration(seconds: 3));
      await cache.updateCache();
      expect(api.computations, 3);
      expect(changes, 3);
    } finally {
      await subscription.cancel();
      SearchService.instance.invalidateFileCaches();
    }
  });

  test('hiding a person purges earlier unnamed memories and logs', () async {
    app.isProcessBg = false;
    addTearDown(() => app.isProcessBg = true);
    final alice = await seedSpotlights();
    final file = spotlightsFile;
    final service = createCache();
    // Start hiding while the worker is decoding the persisted spotlights.
    final loading = service.getMemories();
    await Future<void>.delayed(Duration.zero);
    await service.purgePersonFromMemoriesCache(
      alice,
      isCurrentUser: false,
      clusterIDs: ['1', '2'],
    );
    await loading;
    final visible = await service.getMemories(onlyUseCache: true);
    expect((visible.single as PeopleMemory).personID, 'cluster:11');
    final saved = MemoriesCache.decodeFromJsonString(await file.readAsString());
    expect(saved.toShowMemories.single.personID, 'cluster:11');
    expect(saved.peopleShownLogs.single.personID, 'cluster:11');
    // Resuming after our own purge must not restart the strip.
    await Future<void>.delayed(Duration.zero);
    var changes = 0;
    final subscription = Bus.instance.on<MemoriesChangedEvent>().listen(
      (_) => changes++,
    );
    addTearDown(subscription.cancel);
    await service.refreshCache();
    await Future<void>.delayed(Duration.zero);
    expect(changes, 0);
    // A graph join reports the old cluster without a person ID.
    await createCache().purgePersonFromMemoriesCache(
      null,
      isCurrentUser: false,
      clusterIDs: ['11'],
    );
    final joined = MemoriesCache.decodeFromJsonString(
      await file.readAsString(),
    );
    expect(joined.toShowMemories, isEmpty);
    expect(joined.peopleShownLogs, isEmpty);

    // A transient read error must not hide the opt-out from the strip, or
    // bring the old cards back when the disk becomes readable again.
    final original = MemoriesCache.encodeToJsonString(saved);
    await file.delete();
    await Directory(file.path).create();
    final notified = Bus.instance.on<MemoriesChangedEvent>().first;
    await service.purgeMlOnlyMemoriesFromCache();
    await notified.timeout(const Duration(seconds: 2));
    expect(service.currentMemoriesSync, isEmpty);
    await Directory(file.path).delete();
    await file.writeAsString(original);
    final restarted = createCache();
    await restarted.refreshCache();
    expect(await restarted.getMemories(onlyUseCache: true), isEmpty);

    // A worker started before opt-out may publish its results afterwards.
    await localSettings.setLocalGalleryMLConsent(false);
    addTearDown(() => localSettings.setLocalGalleryMLConsent(true));
    expect(await MemoriesCacheService.fromCacheToMemories(saved), isEmpty);
  });

  test(
    'limited or revoked access clears the widget and blocks a stale tap',
    () async {
      const media = MethodChannel('com.fluttercandies/photo_manager');
      const widget = MethodChannel('home_widget');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final service = MemoryHomeWidgetService.instance;
      addTearDown(() {
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(widget, null);
      });
      for (final state in [PermissionState.limited, PermissionState.denied]) {
        await permissionService.onUpdatePermission(PermissionState.authorized);
        await service.updateMemoriesStatus(WidgetStatus.syncedAll);
        await service.updateMemoryChanged(false);
        messenger.setMockMethodCallHandler(media, (call) async {
          expect(call.method, 'getPermissionState');
          return state.index;
        });
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(widget, (call) async {
          calls.add(call);
          return true;
        });
        await service.onLaunchFromWidget(42);
        expect(calls.first.arguments, {'id': 'totalMemories', 'data': 0});
        expect(calls.last.method, 'updateWidget');
        expect(service.isMemoryChanged(), isTrue);
        expect(permissionService.hasGrantedPermissions(), state.hasAccess);
      }
    },
  );

  test('Memories use only visible local files and IDs', () async {
    final db = await FilesDB.instance.sqliteAsyncDB;
    await Computer.shared().turnOn(workersCount: 1);
    addTearDown(() async {
      await Computer.shared().turnOff();
      await db.execute('DELETE FROM files');
      SearchService.instance.invalidateFileCaches();
    });
    await db.executeBatch(
      "INSERT INTO files (local_id, creation_time, title, modification_time, "
      "file_type, mmd_encoded_json, device_folder, local_datetime) "
      "VALUES (?, 1000000, 'photo.jpg', 0, 0, ?, ?, 2000000)",
      [
        ['42', '{"visibility":1}', 'Camera'],
        ['43', '{"visibility":2}', 'Camera'],
        ['44', '{}', 'Camera'],
        ['45', '{}', 'Screenshots'],
        ['', '{}', null],
      ],
    );
    final ids = await OfflineFilesDB.instance.ensureLocalIntIds([
      '44',
      '42',
      '43',
    ]);
    expect((await getVisibleMemoryFiles(ids.values)).keys, [ids['44']]);
    final files = await getFilesAndMapForMemories();
    expect(files.values.single.localID, '44');
    expect(files.values.single.captureWallClock, 2000000);
    expect(files.keys.single, ids['44']);
    final generatedID = files.values.single.generatedID!;
    expect(generatedID, isNot(files.keys.single));
    expect((await FilesDB.instance.getFile(generatedID))?.localID, '44');
  });

  test(
    'Memory Lane refreshes face groups and resumes when ML is re-enabled',
    () async {
      await Computer.shared().turnOn(workersCount: 1);
      addTearDown(Computer.shared().turnOff);
      final lane = MemoryLaneService.instance;
      final cache = MemoryLaneCacheService.instance;
      const version = 5;
      Future<void> seed(String id, int time, {bool cluster = false}) =>
          cache.upsertTimelineAndLog(
            MemoryLanePersonTimeline(
              personId: id,
              isCluster: cluster,
              isEligible: false,
              updatedAtMicros: time,
              entries: const [],
            ),
            MemoryLaneComputeLogEntry(
              personId: id,
              isCluster: cluster,
              faceCount: 0,
              lastComputedMicros: time,
              logicVersion: version,
            ),
            () => true,
          );

      // A worker regrouped faces while Gallery was closed, retaining the ID.
      final now = DateTime.now().microsecondsSinceEpoch;
      await cache.ensureComputeLogVersion(version);
      await seed('retained', now - 1000000, cluster: true);
      await prefs.setInt('graph_face_clustering.regrouped_at', now);
      api.store.clusters.add('retained');
      await waitForLaneRefresh(() => unawaited(lane.init()), until: 'retained');
      await prefs.remove('graph_face_clustering.regrouped_at');
      await cache.removeTimeline('retained');
      api.store.processed.clear();
      api.store.clusters
        ..clear()
        ..add('first');
      final scans = api.store.scans;
      await waitForLaneRefresh(() {
        Bus.instance.fire(PeopleChangedEvent());
        Bus.instance.fire(PeopleChangedEvent());
      }, until: 'first');
      expect(api.store.scans, scans + 1);
      await waitForLaneRefresh(
        () => Bus.instance.fire(
          PeopleChangedEvent(type: PeopleEventType.regroupedFaces),
        ),
      );
      expect(api.store.processed, ['first', 'first']);
      expect(api.store.scans, scans + 2);

      await setMLConsent(false);
      expect(lane.isFeatureEnabled, isFalse);
      api.store.clusters.add('second');
      await waitForLaneRefresh(
        () => unawaited(setMLConsent(true)),
        until: 'second',
      );
      expect(lane.isFeatureEnabled, isTrue);
      expect(api.store.processed.last, 'second');

      PersonService.instance.clearCache();
      for (final name in ['Alex', 'Sam']) {
        await entityService.addOrUpdate(EntityType.cgroup, {
          'name': name,
          'assigned': [name],
        });
      }
      final persons = await PersonService.instance.getPersons();
      // A failed refresh must leave an expired timeline eligible for retry.
      final id = persons.first.remoteID;
      await seed(id, 1);
      api.store.failOnce = id;
      await waitForLaneRefresh(
        () => unawaited(setMLConsent(true)),
        until: persons.last.remoteID,
      );
      expect(api.store.processed, contains(id));
      api.store.processed.clear();
      await waitForLaneRefresh(
        () => unawaited(lane.ensureTimelineReachability(id)),
        until: id,
      );

      // A new match bypasses the cooldown only for the person who gained it.
      api.store.processed.clear();
      api.store.counts[persons.last.data.name] = 1;
      await waitForLaneRefresh(
        () => Bus.instance.fire(PeopleChangedEvent(mayHavePersonJoins: true)),
      );
      expect(api.store.processed, [persons.last.remoteID]);

      // Small manual merges also need to bypass the cooldown.
      api.store.faces[id] = {
        for (var n = 1; n <= 4; n++) '1000${n}_100_200_500_600',
      };
      await waitForLaneRefresh(
        () => Bus.instance.fire(
          PeopleChangedEvent(
            person: persons.first,
            type: PeopleEventType.addedClusterToPerson,
            source: 'merged',
          ),
        ),
        until: id,
      );
      expect((await cache.getComputeLogEntry(id))?.faceCount, 4);

      // A failed write must leave the previous successful log in place.
      final file = File('${directory.path}/faces_timeline/cache.json');
      await file.delete();
      await Directory(file.path).create();
      await expectLater(seed(id, 1), throwsA(isA<FileSystemException>()));
      expect((await cache.getComputeLogEntry(id))?.faceCount, 4);
      await cache.removeTimeline(id);
      expect(await cache.getTimeline(id), isNull);
    },
  );
}
