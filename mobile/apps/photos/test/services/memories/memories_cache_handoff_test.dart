import 'dart:io';

import 'package:computer/computer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/memories_db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/memories_changed_event.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/main.dart' as app show isProcessBg;
import 'package:photos/models/memories/memories_cache.dart';
import 'package:photos/models/memories/people_memory.dart';
import 'package:photos/models/memories/smart_memory.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/app_lifecycle_service.dart';
import 'package:photos/services/machine_learning/face_ml/person/person_service.dart';
import 'package:photos/services/magic_cache_service.dart';
import 'package:photos/services/memories_cache_service.dart';
import 'package:photos/services/search_service.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/utils/ml_util.dart';

import 'memories_fixture.dart';

void main() {
  setUpMemories();
  final lifecycle = AppLifecycleService.instance;
  setUp(() async {
    final background = app.isProcessBg;
    app.isProcessBg = false;
    addTearDown(() async {
      app.isProcessBg = background;
      SearchService.instance.invalidateFileCaches();
      await prefs.clear();
    });
    lifecycle
      ..init(prefs)
      ..onAppInForeground('startup');
  });

  Future<void> asWorker(Future<void> Function() run) async {
    app.isProcessBg = true;
    try {
      await run();
    } finally {
      app.isProcessBg = false;
    }
  }

  late String alice;
  Future<MemoriesCacheService> loadSpotlights() async {
    alice = await seedSpotlights();
    final service = createCache();
    expect(await service.getMemories(), hasLength(4));
    await lifecycle.refreshBackgroundCaches((_) async {});
    return service;
  }

  Future<void> removeCluster() => asWorker(
    () => createCache().purgePersonFromMemoriesCache(
      null,
      isCurrentUser: false,
      clusterIDs: ['11'],
    ),
  );

  Future<void> refresh(MemoriesCacheService service) => lifecycle
      .refreshBackgroundCaches((since) => service.refreshCache(since: since));

  Future<List<String>> visibleIds(MemoriesCacheService service) async =>
      (await service.getMemories(onlyUseCache: true)).map((m) => m.id).toList();

  test(
    'a local purge preserves a different worker removal on resume',
    () async {
      final service = await loadSpotlights();
      final rebuilt = service.lastMemoriesCacheUpdateTime;
      await removeCluster();
      await service.purgePersonFromMemoriesCache(
        alice,
        isCurrentUser: false,
        clusterIDs: ['1'],
      );
      final saved = MemoriesCache.decodeFromJsonString(
        await spotlightsFile.readAsString(),
      );
      expect(saved.toShowMemories.map((m) => m.id), ['cluster:2']);
      expect(service.lastMemoriesCacheUpdateTime, rebuilt);
      await refresh(service);
      expect(await visibleIds(service), ['cluster:2']);
    },
  );

  test('a failed reload hides withdrawn cards and retries on resume', () async {
    final service = await loadSpotlights();
    await removeCluster();
    final db = await MemoriesDB.localGalleryInstance.database;
    await db.execute('ALTER TABLE memories RENAME TO unavailable');
    try {
      try {
        await refresh(service);
      } on Exception catch (error) {
        // The resume handler also tolerates a failed seen-time lookup.
        expect(error.toString(), contains('memories'));
      }
      expect(
        service.currentMemoriesSync?.map((m) => m.id) ?? [],
        isNot(contains('cluster:11')),
      );
      expect(await visibleIds(service), isNot(contains('cluster:11')));
    } finally {
      await db.execute('ALTER TABLE unavailable RENAME TO memories');
    }
    await refresh(service);
    expect(await visibleIds(service), [alice, 'cluster:1', 'cluster:2']);
  });

  test(
    'a worker removal invalidates resident cards without a cache file',
    () async {
      final service = await loadSpotlights();
      await spotlightsFile.delete();
      await removeCluster();
      await refresh(service);
      expect(await visibleIds(service), isNot(contains('cluster:11')));
    },
  );

  test('re-enabling Memories respects a removal while disabled', () async {
    final service = await loadSpotlights();
    await service.setShowAnyMemories(false);
    await removeCluster();
    await refresh(service);
    await service.setShowAnyMemories(true);
    await refresh(service);
    expect((await service.getMemories()).map((m) => m.id), [
      alice,
      'cluster:1',
      'cluster:2',
    ]);
  });

  test('re-enabling Discover respects an edit while disabled', () async {
    await Computer.shared().turnOn(workersCount: 1);
    addTearDown(Computer.shared().turnOff);
    await localSettings.setLocalGalleryMLConsent(true);
    final file = File('${directory.path}/cache/magic_cache_offline');
    await file.create(recursive: true);
    await file.writeAsString(
      MagicCache.encodeListToJson([
        MagicCache('Pets', [11, 12]),
      ]),
    );
    final service = MagicCacheService(prefs);
    expect((await service.getMagicCache()).single.fileLocalIntIDs, [11, 12]);
    await lifecycle.refreshBackgroundCaches((_) async {});
    await setMLConsent(false);
    expect(await service.getMagicCache(), isEmpty);
    await asWorker(() => MagicCacheService(prefs).removeEditedFiles([11]));
    Future<void> replay(int since) async {
      if (service.changedSince(since)) await service.refreshCache();
    }

    await lifecycle.refreshBackgroundCaches(replay);
    await setMLConsent(true);
    await lifecycle.refreshBackgroundCaches(replay);
    expect(
      MagicCache.decodeJsonToList(
        await file.readAsString(),
      ).single.fileLocalIntIDs,
      [12],
    );
    expect((await service.getMagicCache()).single.fileLocalIntIDs, [12]);
  });

  test(
    'pausing indexing keeps results but revoking consent hides them',
    () async {
      final service = await loadSpotlights();
      if (localSettings.isMLLocalIndexingEnabled) {
        await localSettings.toggleLocalMLIndexing();
      }
      expect(await visibleIds(service), hasLength(4));
      expect(await createCache().getMemories(), hasLength(4));
      await setMLConsent(false);
      expect(await visibleIds(service), isEmpty);
      final disk = MemoriesCache.decodeFromJsonString(
        await spotlightsFile.readAsString(),
      );
      expect(await MemoriesCacheService.fromCacheToMemories(disk), isEmpty);
    },
  );

  Future<MemoriesCache> addDateCard() async {
    final cache = MemoriesCache.decodeFromJsonString(
      await spotlightsFile.readAsString(),
    );
    final card = cache.toShowMemories.first;
    cache.toShowMemories.add(
      ToShowMemory(
        'On This Day',
        card.fileLocalIntIDs,
        MemoryType.onThisDay,
        card.firstTimeToShow,
        card.lastTimeToShow,
        'date',
        card.calculationTime,
      ),
    );
    await spotlightsFile.writeAsString(MemoriesCache.encodeToJsonString(cache));
    return cache;
  }

  test('acknowledging edits reloads only affected resident cards', () async {
    final service = await loadSpotlights();
    final cards = service.currentMemoriesSync!;
    final disk = await spotlightsFile.readAsString();
    final id = await OfflineFilesDB.instance.getOrCreateLocalIntId('other');
    var refreshes = 0;
    final events = Bus.instance.on<MemoriesChangedEvent>().listen(
      (_) => refreshes++,
    );
    addTearDown(events.cancel);
    await FilesDB.instance.queueMlEdits([id]);
    await FilesDB.instance.invalidatePendingEdits(service.removeEditedFiles);
    await pumpEventQueue();
    expect(await spotlightsFile.readAsString(), disk);
    expect(refreshes, 0);
    expect((await service.getMemories()).first, same(cards.first));

    // Another engine can remove the cache before the edit is acknowledged.
    await spotlightsFile.delete();
    final edited = await OfflineFilesDB.instance.getOrCreateLocalIntId(
      'spotlight',
    );
    await FilesDB.instance.queueMlEdits([edited]);
    await FilesDB.instance.invalidatePendingEdits(service.removeEditedFiles);
    await pumpEventQueue();
    expect(refreshes, 1);
    expect(await visibleIds(service), isEmpty);
  });

  test('a malformed optional cache cannot block indexing', () async {
    await seedSpotlights();
    await prefs.setBool(LocalSettings.kCuratedMemoriesEnabled, false);
    final service = createCache(useSingleton: true);
    expect(service.enableSmartMemories, isFalse);
    final id = await OfflineFilesDB.instance.getOrCreateLocalIntId('spotlight');
    await FilesDB.instance.queueMlEdits([id]);
    await spotlightsFile.writeAsString('{"broken":');
    final queued = await getLocalGalleryFilesForMlIndexing();
    expect(queued.map((item) => item.fileKey), contains(id));
    expect(await FilesDB.instance.hasPendingEdits(), isFalse);
  });

  test('pending edits only exclude ML-dependent cards', () async {
    await seedSpotlights();
    final cache = await addDateCard();
    final service = createCache(useSingleton: true);
    final cards = await service.getMemories();
    expect(cards, hasLength(5));
    await FilesDB.instance.queueMlEdits(
      cache.toShowMemories.first.fileLocalIntIDs,
    );
    addTearDown(() => FilesDB.instance.invalidatePendingEdits((_) async {}));
    final edited = cards.first.memories.single.file;
    Bus.instance.fire(
      LocalPhotosUpdatedEvent([edited], source: 'syncAllChange'),
    );
    await pumpEventQueue();
    expect((await service.getMemories()).single.id, 'date');
    expect(
      (await MemoriesCacheService.fromCacheToMemories(cache)).single.id,
      'date',
    );
    await FilesDB.instance.invalidatePendingEdits(service.removeEditedFiles);
    expect((await createCache().getMemories()).single.id, 'date');
  });

  test('a normal read retries a failed cold membership check', () async {
    await seedSpotlights();
    final cache = await addDateCard();
    final service = createCache();
    api.store.failNextMembership = true;
    expect((await service.getMemories()).single.id, 'date');
    expect(
      (await service.getMemories()).map((m) => m.id),
      cache.toShowMemories.map((m) => m.id),
    );
  });

  test('resume retries a failed roster read and keeps date cards', () async {
    final service = await loadSpotlights();
    await removeCluster();
    await addDateCard();
    final db = await FilesDB.instance.sqliteAsyncDB;
    PersonService.instance.clearCache();
    await db.execute('ALTER TABLE entities RENAME TO unavailable');
    try {
      await expectLater(refresh(service), throwsException);
      expect(await visibleIds(service), ['date']);
    } finally {
      await db.execute('ALTER TABLE unavailable RENAME TO entities');
    }
    await refresh(service);
    expect(await visibleIds(service), [
      alice,
      'cluster:1',
      'cluster:2',
      'date',
    ]);
  });

  test(
    'regrouping rechecks resident and reloaded Spotlight subjects',
    () async {
      final service = await loadSpotlights();
      api.store.faces.remove('1');
      api.store.faces.remove('2');
      Bus.instance.fire(
        PeopleChangedEvent(type: PeopleEventType.regroupedFaces),
      );
      await pumpEventQueue();
      expect((await service.getMemories()).single.id, 'cluster:11');
      await service.refreshCache(since: -1);
      expect(await visibleIds(service), ['cluster:11']);
    },
  );

  test(
    'You and them requires both people after changing or resetting Me',
    () async {
      final subject = await seedSpotlights(type: PeopleMemoryType.youAndThem);
      await addDateCard();
      final bob = await seedPerson('Bob', ['11']);
      final charlie = await seedPerson('Charlie', ['42']);
      final service = createCache(useSingleton: true);
      final people = PersonService.instance;
      await people.updateAttributes(bob, isMe: true);
      expect((await service.getMemories()).map((m) => m.id), contains(subject));
      await people.updateAttributes(bob, isMe: false);
      await people.updateAttributes(charlie, isMe: true);
      expect((await service.getMemories()).single.id, 'date');
      await people.updateAttributes(charlie, isMe: false);
      await service.refreshCache(since: -1);
      expect(await visibleIds(service), ['date']);
    },
  );

  test('a removed person stays out of resident and cold cards', () async {
    final service = await loadSpotlights();
    await entityService.deleteEntry(alice);
    PersonService.instance.clearCache();
    expect(await visibleIds(service), ['cluster:1', 'cluster:2', 'cluster:11']);
    expect(
      (await createCache().getMemories()).map((m) => m.id),
      await visibleIds(service),
    );
  });

  test('a late worker result respects Hide from Memories', () async {
    final id = await seedSpotlights();
    final original = await spotlightsFile.readAsString();
    final service = createCache(useSingleton: true);
    expect(await service.getMemories(), hasLength(4));
    final published = Bus.instance.on<MemoriesChangedEvent>().first;
    await PersonService.instance.updateAttributes(id, hideFromMemories: true);
    await published.timeout(const Duration(seconds: 3));
    expect(
      (await PersonService.instance.getPerson(id))!.data.hideFromMemories,
      isTrue,
    );
    expect(await visibleIds(service), ['cluster:11']);

    // The worker finished with the snapshot from before the edit.
    final since = service.lastMemoriesCacheUpdateTime;
    api.store.faces['12'] = api.store.faces.remove('11')!;
    await spotlightsFile.writeAsString(original);
    await prefs.setInt(
      'memories.backgroundUpdate_offline',
      DateTime.now().microsecondsSinceEpoch,
    );
    await service.refreshCache();
    expect(await visibleIds(service), isEmpty);
    await spotlightsFile.writeAsString(
      original.replaceAll('cluster:11', 'cluster:12'),
    );
    await prefs.setInt(
      'memories.backgroundUpdate_offline',
      DateTime.now().microsecondsSinceEpoch,
    );
    await service.refreshCache(since: since);
    expect(await visibleIds(service), ['cluster:12']);
    expect((await createCache().getMemories()).map((m) => m.id), [
      'cluster:12',
    ]);
  });
}
