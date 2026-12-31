import 'package:computer/computer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Int64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/events/memories_changed_event.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/app_lifecycle_service.dart';
import 'package:photos/services/memories_cache_service.dart';
import 'package:photos/services/search_service.dart';
import 'package:photos/services/sync/local_sync_service.dart';
import 'package:photos/src/rust/api/location_api.dart' show LocationIndex;
import 'package:photos/src/rust/api/memories_api.dart' as rust;
import 'package:photos/src/rust/api/ml_db_api.dart' show MlStore;

import 'memories_fixture.dart';

void main() {
  test('initial smart refresh waits for upstream 90 percent boundary', () {
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(89, 11),
      isFalse,
    );
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(899, 101),
      isFalse,
    );
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(90, 10),
      isTrue,
    );
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(9, 1),
      isTrue,
    );
  });
  test('an empty or invalid library is not fully indexed', () {
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(0, 0),
      isFalse,
    );
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(0, 50),
      isFalse,
    );
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(100, -1),
      isFalse,
    );
  });
  test('threshold uses the current library after more photos are imported', () {
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(90, 10),
      isTrue,
    );
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(90, 110),
      isFalse,
    );
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(180, 20),
      isTrue,
    );
    expect(
      MemoriesCacheService.hasEnoughIndexingForInitialRefresh(200, 0),
      isTrue,
    );
  });

  group('initial smart refresh', () {
    final rustApi = _RefreshApi();
    setUpMemories(rustApi: rustApi);

    test(
      'failure shows simple memories and leaves the 90% refresh pending',
      () async {
        const channel = MethodChannel(
          'dev.fluttercommunity.plus/connectivity_status',
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await Computer.shared().turnOn(workersCount: 1);
        addTearDown(Computer.shared().turnOff);
        addTearDown(SearchService.instance.invalidateFileCaches);
        AppLifecycleService.instance.isForeground = true;
        await LocalSyncService.instance.init(prefs);
        await prefs.setBool(LocalSyncService.kHasCompletedFirstImportKey, true);
        await localSettings.setSmartMemories(true);
        await localSettings.setOnThisDayNotificationsEnabled(false);
        final db = await FilesDB.instance.sqliteAsyncDB;
        final ids = List.generate(10, (i) => 'item-$i');
        await db.executeBatch(
          "INSERT INTO files (local_id, creation_time, title, modification_time, file_type) "
          "VALUES (?, 1000000, 'photo.jpg', 0, 0)",
          [
            for (final id in ids) [id],
          ],
        );
        final keys = await OfflineFilesDB.instance.ensureLocalIntIds(ids);
        final service = createCache();
        rustApi.store.indexed.addAll(ids.take(8).map((id) => keys[id]!));
        expect(await service.shouldRefreshAfterIndexing(), isFalse);
        rustApi.store.indexed.add(keys[ids[8]]!);
        expect(await service.shouldRefreshAfterIndexing(), isTrue);

        Future<String?> displayedFile() async => (await service.getMemories(
          onlyUseCache: true,
        )).single.memories.single.file.localID;

        // Empty fallback must not send the strip into a reload loop.
        var changes = 0;
        final events = Bus.instance.on<MemoriesChangedEvent>().listen(
          (_) => changes++,
        );
        addTearDown(events.cancel);
        await service.updateCache();
        await pumpEventQueue();
        expect(changes, 0);
        expect(await service.getMemories(onlyUseCache: true), isEmpty);
        expect(await service.shouldRefreshAfterIndexing(), isTrue);

        rustApi.emptySimple = false;
        await service.updateCache();
        expect(rustApi.attempts, 2);
        expect(await displayedFile(), 'item-0');
        expect(await spotlightsFile.exists(), isFalse);
        expect(localSettings.hasForcedInitialMemoriesRefresh(), isFalse);
        expect(await service.shouldRefreshAfterIndexing(), isTrue);

        rustApi.fail = false;
        await service.updateCache();
        expect(await displayedFile(), 'item-1');
        expect(localSettings.hasForcedInitialMemoriesRefresh(), isTrue);
        expect(await service.shouldRefreshAfterIndexing(), isFalse);
        final saved = await spotlightsFile.readAsString();

        rustApi.fail = true;
        await service.updateCache(forced: true);
        expect(rustApi.attempts, 4);
        expect(await displayedFile(), 'item-1');
        expect(await spotlightsFile.readAsString(), saved);
      },
    );
  });
}

class _RefreshStore extends TestMlStore {
  final indexed = <int>[];

  @override
  Future<int> getClipIndexedFileCount({required int minimumMlVersion}) async =>
      indexed.length;

  @override
  Future<Int64List> getFullyIndexedFileIds() async =>
      Int64List.fromList(indexed);
}

class _RefreshApi extends TestMemoriesApi {
  final _store = _RefreshStore();
  @override
  _RefreshStore get store => _store;
  var fail = true;
  var emptySimple = true;
  var attempts = 0;

  rust.Memory _memory(int index, rust.Period period) => rust.Memory(
    kind: const rust.MemoryKind.onThisDay(),
    fileIds: Int64List.fromList([store.indexed[index]]),
    firstDateToShow: rust.MemoryBoundary.timestamp(period.now),
    lastDateToShow: rust.MemoryBoundary.timestamp(
      period.now + const Duration(days: 1).inMicroseconds,
    ),
  );

  @override
  Future<List<rust.Memory>> crateApiMemoriesApiComputeSimpleMemories({
    required rust.MemoriesRequest request,
    required rust.Period period,
  }) async => [if (!emptySimple) _memory(0, period)];

  @override
  Future<rust.SmartMemories> crateApiMemoriesApiComputeSmartMemories({
    required rust.MemoriesRequest request,
    required List<rust.Period> periods,
    MlStore? store,
    LocationIndex? cities,
  }) async {
    attempts++;
    if (fail) throw StateError('Smart computation failed');
    return rust.SmartMemories(
      periods: [
        for (final period in periods) [_memory(1, period)],
      ],
      baseLocations: [],
    );
  }
}
