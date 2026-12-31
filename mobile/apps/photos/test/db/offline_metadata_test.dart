import "dart:async";
import "dart:convert";
import "dart:io";

import "package:ente_photos_platform/ente_photos_platform.dart"
    show CompletedFolderMove;
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:path_provider_platform_interface/path_provider_platform_interface.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/device_files_db.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/local_organization_db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/main.dart" show isProcessBg;
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/file/local_date_time.dart";
import "package:photos/models/location/location.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/app_lifecycle_service.dart";
import "package:photos/services/local_organization/local_organization_service.dart";
import "package:photos/services/search_service.dart";
import "package:photos/services/sync/local_sync_service.dart";
import "package:photos/services/sync/sync_service.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:sqlite_async/sqlite_async.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final files = FilesDB.instance;
  late Directory directory;
  late PathProviderPlatform previousPathProvider;

  setUpAll(() async {
    EntePhotosRust.initMock(api: _PhotosRustApi());
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.prefs = await SharedPreferences.getInstance();
    directory = await Directory.systemTemp.createTemp("offline_metadata_");
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _PathProvider(directory.path);
  });

  tearDownAll(() async {
    await (await files.sqliteAsyncDB).close();
    await (await OfflineFilesDB.instance.asyncDB).close();
    PathProviderPlatform.instance = previousPathProvider;
    await directory.delete(recursive: true);
  });

  setUp(files.clearTable);

  test('newer imports during metadata paging share one follow-up pass', () async {
    final db = await files.sqliteAsyncDB;
    const insert =
        "INSERT INTO files (local_id, title, file_type, creation_time, modification_time) VALUES (?, 'a.jpg', 0, ?, 10)";
    await db.execute(insert, ['old', 10]);
    final started = Completer<void>();
    final resume = Completer<void>();
    final coordinator = SyncCoordinator(() async {
      final page = await files.getPendingLocalFiles(4, limit: 1);
      if (!started.isCompleted) {
        started.complete();
        await resume.future;
      }
      return page.single.localID;
    });
    final first = coordinator.request();
    await started.future;
    await db.execute(insert, ['new', 20]);
    final followUp = coordinator.request();
    expect(coordinator.request(), same(followUp));
    resume.complete();
    expect(await first, 'old');
    expect(await followUp, 'new');
  });

  test('a failed scan still runs its queued follow-up', () async {
    final first = Completer<bool>();
    final coordinator = SyncCoordinator(
      () => first.isCompleted ? Future.value(true) : first.future,
    );
    final failed = expectLater(coordinator.request(), throwsStateError);
    final retry = coordinator.request();
    first.completeError(StateError('scan failed'));
    await failed;
    expect(await retry, isTrue);
  });

  test(
    'a metadata-only worker commit after resume refreshes the library',
    () async {
      final background = isProcessBg;
      isProcessBg = false;
      addTearDown(() => isProcessBg = background);
      final db = await files.sqliteAsyncDB;
      await db.execute(
        "INSERT INTO files (local_id, title, file_type, creation_time, modification_time) VALUES ('late', 'late.jpg', 0, 10, 10)",
      );
      final worker = SqliteDatabase(path: '${directory.path}/ente.files.db');
      addTearDown(worker.close);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const lock = MethodChannel('io.ente.photos.platform/process_lock');
      var active = true;
      messenger.setMockMethodCallHandler(lock, (call) async {
        expect(call.method, 'processLock.state');
        if (!active || call.arguments['name'] != 'background_process') {
          return null;
        }
        return {'origin': 'bg', 'operation': 'metadata', 'heldForMillis': 1};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(lock, null));
      final sync = SyncService.instance;
      final events = <EventType>[];
      final listener = Bus.instance.on<LocalPhotosUpdatedEvent>().listen(
        (event) => events.add(event.type),
      );
      addTearDown(listener.cancel);
      AppLifecycleService.instance.init(ServiceLocator.instance.prefs);
      final firstRead = Completer<void>();
      final handoff = BackgroundCacheHandoff(
        (_) => sync.refreshBackgroundChanges(),
      );
      final draining = handoff.resume(
        observeWorker: true,
        onInitialRefresh: firstRead.complete,
      );
      await firstRead.future;
      try {
        expect(events, isEmpty);
        await worker.execute(
          "UPDATE files SET file_size = 212 WHERE local_id = 'late'",
        );
      } finally {
        active = false;
        await draining;
      }
      await Future<void>.delayed(Duration.zero);
      expect(events, [EventType.backgroundSync]);
    },
  );

  test('only external commits refresh the foreground library, once', () async {
    final background = isProcessBg;
    isProcessBg = false;
    addTearDown(() => isProcessBg = background);
    final events = <LocalPhotosUpdatedEvent>[];
    final changes = Bus.instance.on<LocalPhotosUpdatedEvent>().listen(
      events.add,
    );
    addTearDown(changes.cancel);
    final sync = SyncService.instance;
    await sync.refreshBackgroundChanges();
    final db = await files.sqliteAsyncDB;
    const insert =
        "INSERT INTO files (local_id, title, file_type, creation_time, modification_time) VALUES (?, 'a.jpg', 0, 10, 10)";
    await db.execute(insert, ['a']);
    await db.execute(insert, ['b']);
    await db.execute(insert, ['c']);
    final snapshot = await files.getAllFilesFromDB();
    final results = SearchService.instance;
    final original = List.of(snapshot);
    final removed = results.resultUpdates(snapshot, original: original).first;
    await sync.refreshBackgroundChanges();
    final worker = SqliteDatabase(path: '${directory.path}/ente.files.db');
    addTearDown(worker.close);
    await worker.execute("DELETE FROM files WHERE local_id IN ('a', 'b')");
    await worker.execute(insert, ['b']); // Reused Android ID, new row.
    await worker.execute(
      "UPDATE files SET updation_time = 7 WHERE local_id = 'c'",
    );
    expect(events, isEmpty);
    await sync.refreshBackgroundChanges();
    await sync.refreshBackgroundChanges();
    final event = await removed;
    expect(events.single.type, EventType.backgroundSync);
    expect(event.type, EventType.deletedFromDevice);
    expect(snapshot.single.localID, 'c');
    expect(snapshot.single.mediaRevision, 7);
    expect(original.single, same(snapshot.single));

    final edited = results.resultUpdates(snapshot).first;
    await db.execute(
      "UPDATE files SET title = 'renamed.jpg' WHERE local_id = 'c'",
    );
    Bus.instance.fire(
      LocalPhotosUpdatedEvent([
        EnteFile()..localID = 'unrelated',
      ], source: 'loadedPhoto'),
    );
    Bus.instance.fire(
      LocalPhotosUpdatedEvent([
        EnteFile()..localID = 'c',
      ], source: 'loadedPhoto'),
    );
    await edited;
    expect(snapshot.single.title, 'renamed.jpg');

    // The first file in an EXIF batch was processed before the new revision.
    final metadata = results.resultUpdates(snapshot).first;
    final stale = EnteFile.from(snapshot.single)
      ..mediaRevision = 6
      ..title = 'old.jpg';
    Bus.instance.fire(LocalPhotosUpdatedEvent.metadata([stale]));
    final current = EnteFile.from(snapshot.single)..fileSize = 123;
    Bus.instance.fire(LocalPhotosUpdatedEvent.metadata([current]));
    expect((await metadata).updatedFiles.single, same(current));
    expect(snapshot.single, same(current));
    final ranked = List.of(snapshot);
    final changed = results
        .resultUpdates(snapshot, original: ranked, semantic: true)
        .first;
    await db.execute("UPDATE files SET updation_time = 8 WHERE local_id = 'c'");
    Bus.instance.fire(LocalPhotosUpdatedEvent.backgroundSync());
    expect((await changed).isRemoval, isTrue);
    expect(snapshot, isEmpty);
    expect(ranked, isEmpty);
  });

  test(
    'EXIF date corrections reorder recent results but preserve rank',
    () async {
      final ranked = [
        for (final id in [3, 2, 1])
          EnteFile()
            ..localID = '$id'
            ..generatedID = id
            ..localDateTime = id,
      ];
      final recent = List.of(ranked);
      final results = SearchService.instance;
      final updated = Future.wait([
        results.resultUpdates(recent).first,
        results.resultUpdates(ranked, sortOnTime: false).first,
      ]);
      final corrected = EnteFile()
        ..localID = '3'
        ..generatedID = 3
        ..localDateTime = 0;
      Bus.instance.fire(
        LocalPhotosUpdatedEvent.metadata([corrected], changedDateIDs: {'3'}),
      );
      await updated;
      expect(recent.map((file) => file.generatedID), [2, 1, 3]);
      expect(ranked.first, same(corrected));
    },
  );

  test('a delayed metadata result cannot overwrite a reused media ID', () async {
    final db = await files.sqliteAsyncDB;
    const insert =
        "INSERT OR REPLACE INTO files (local_id, title, file_type, creation_time, modification_time) VALUES ('a', 'a.jpg', 0, 10, 10)";
    await db.execute(insert);
    final old = (await files.getPendingLocalFiles(4, limit: 1)).single;
    await db.execute(insert);
    expect(
      await files.updateOfflineImportMetadata(
        old.generatedID!,
        processingVersion: 4,
        modificationTime: 10,
      ),
      isFalse,
    );
    expect(await files.getPendingLocalFiles(4, limit: 1), hasLength(1));
  });

  test('late ML cleanup only removes the file revision it checked', () async {
    final db = await files.sqliteAsyncDB;
    const insert =
        "INSERT INTO files (local_id, title, file_type, creation_time, modification_time, updation_time) VALUES (?, 'a.jpg', 0, 10, 10, 1)";
    for (final id in ['reused', 'moved', 'missing']) {
      await db.execute(insert, [id]);
    }
    final checked = await files.getLocalFiles(['reused', 'moved', 'missing']);
    expect(checked, hasLength(3));
    await db.execute("DELETE FROM files WHERE local_id = 'reused'");
    await db.execute(insert, ['reused']);
    await files.recordMovedRevisions({'moved': (1, 2)});
    for (final file in checked) {
      expect(await files.deleteLocalFile(file), file.localID == 'missing');
      expect(await files.deleteLocalFile(file), isFalse);
    }
    expect(await files.getLocalFileRevisions(), {'reused': 1, 'moved': 2});
  });

  test(
    'pending pages handle tied dates and legacy duplicate local IDs',
    () async {
      final db = await files.sqliteAsyncDB;
      await db.execute('''
      INSERT INTO files (local_id, uploaded_file_id, title, file_type, creation_time, modification_time, metadata_version)
      VALUES ('a', NULL, 'old.jpg', 0, 12, 1, NULL),
             ('a', -1, 'a.jpg', 0, 10, 1, 1),
             ('b', -1, 'b.jpg', 0, 10, 1, NULL),
             ('c', -1, 'done.jpg', 0, 11, 1, 4),
             ('d', 12, 'remote.jpg', 0, 12, 1, 1)
    ''');
      final first = (await files.getPendingLocalFiles(4, limit: 1)).single;
      expect(first.title, 'b.jpg');
      final rest = await files.getPendingLocalFiles(
        4,
        limit: 10,
        cursor: (
          creationTime: first.creationTime!,
          generatedID: first.generatedID!,
        ),
      );
      expect(rest.single.title, 'a.jpg');
    },
  );

  test(
    "capture date reorders Home, search and device folders at midnight",
    () async {
      final db = await files.sqliteAsyncDB;
      final midnight = DateTime.utc(2026).microsecondsSinceEpoch;
      final after = DateTime.utc(2026, 1, 1, 0, 15).microsecondsSinceEpoch;
      final before = DateTime.utc(2025, 12, 31, 23, 45).microsecondsSinceEpoch;
      await db.execute('''
      INSERT INTO files (local_id, title, file_type, creation_time, modification_time, pub_mmd_encoded_json)
      VALUES ('a', 'a.jpg', 0, $after, 1, '{"dateTime":"2025-12-31T23:45:00"}'),
             ('b', 'b.jpg', 0, $before, 1, '{}')
    ''');
      await files.backfillLocalDateTimes();
      final dates = await files.getLocalCreationTimes(['a', 'b']);
      expect(dates, {'a': before, 'b': phoneWallClock(before)});

      await files.updateOfflineImportMetadata(
        (await files.getLocalFiles(['b'])).single.generatedID!,
        modificationTime: 1,
        processingVersion: 4,
        dateTime: '2026-01-01T00:15:00',
      );
      final home = await files.getHomeFiles(
        galleryLoadStartTime,
        galleryLoadEndTime,
      );
      expect(home.files.map((file) => file.localID), ['b', 'a']);
      expect(home.files.map((file) => file.localDateTime), [after, before]);
      expect(home.files.first.creationTime, lessThan(midnight));
      final search = await files.getAllFilesFromDB();
      expect(search.map((file) => file.localID), ['b', 'a']);
      final folder = await files.getLocalFilesPage(
        ['a', 'b'],
        galleryLoadStartTime,
        galleryLoadEndTime,
        asc: true,
      );
      expect(folder.files.map((file) => file.localID), ['a', 'b']);

      final ids = await OfflineFilesDB.instance.ensureLocalIntIds([
        'a',
        'missing',
      ]);
      final matches = await SearchService.instance.getFilesForLocalIntIds(
        ids.values,
      );
      expect(matches.keys, [ids['a']]);
      expect(matches.values.single.localID, 'a');
      expect(matches.values.single.localDateTime, before);
    },
  );

  test(
    "date jumps retain search visibility and deduplicate by local ID",
    () async {
      final db = await files.sqliteAsyncDB;
      await db.execute('''
      INSERT INTO files (local_id, title, file_type, creation_time, modification_time, mmd_visibility, collection_id)
      VALUES ('a', 'target.jpg', 0, 2, 2, 1, -1),
             ('a', 'old.jpg', 0, 1, 1, 1, 2),
             ('b', 'visible.jpg', 0, 1, 1, 0, -1),
             ('c', 'outside.jpg', 0, 3, 3, 0, -1)
    ''');
      final jump = await files.getHomeFiles(1, 2, forDateJump: true);
      expect(jump.files.map((f) => f.title), ['target.jpg', 'visible.jpg']);
      final home = await files.getHomeFiles(1, 2);
      expect(home.files.single.title, 'visible.jpg');
    },
  );

  test("equal timestamps remain stable across database pages", () async {
    final db = await files.sqliteAsyncDB;
    await db.execute('''
      WITH RECURSIVE seq(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM seq WHERE i<4100)
      INSERT INTO files (local_id, title, file_type, creation_time, modification_time, local_datetime)
      SELECT CAST(i AS TEXT), 'photo.jpg', 0, 1, 1, 1 FROM seq
    ''');
    final page = await files.getHomeFiles(
      galleryLoadStartTime,
      galleryLoadEndTime,
      limit: 2001,
    );
    expect(page.hasMore, isTrue);
    expect(page.files, hasLength(2001));
    expect(page.files.last.localID, '2100');

    // The duplicate is on a different database page from the visible copy.
    await db.execute('''
      INSERT INTO files (local_id, title, file_type, creation_time, modification_time, local_datetime, collection_id)
      VALUES ('4100', 'copy.jpg', 0, 0, 0, 0, 2)
    ''');
    final loaded = await files.getAllFilesFromDB();
    expect(
      loaded.map((file) => int.parse(file.localID!)),
      List.generate(4100, (i) => 4100 - i),
    );

    final folder = await files.getLocalFiles([
      for (var i = 1; i <= 4100; i++) '$i',
    ], dedupeByLocalID: true);
    expect(folder.map((file) => file.localID), [
      for (var i = 4099; i > 0; i--) '$i',
      '4100',
    ]);
    expect(folder.last.title, 'copy.jpg');
  });

  test(
    'metadata expires the next search without restarting active reads',
    () async {
      final source = _SearchFiles();
      final search = SearchService(source)..init();
      final active = search.getAllFilesForSearch();
      final snapshot = [EnteFile()..localID = '1'];
      Bus.instance.fire(LocalPhotosUpdatedEvent.metadata(snapshot));
      await pumpEventQueue();
      source.loads.single.complete(snapshot);
      await pumpEventQueue();
      expect(source.loads, hasLength(1));
      expect(await active, same(snapshot));
      final next = search.getAllFilesForSearch();
      expect(source.loads, hasLength(2));
      source.loads.last.complete([]);
      expect(await next, isEmpty);
    },
  );

  for (final dateFirst in [true, false]) {
    test(
      'shared searches apply ongoing EXIF updates in one read (date first: $dateFirst)',
      () async {
        final source = _SearchFiles();
        final search = SearchService(source)..init();
        int time(int year) => DateTime.utc(year, 5).microsecondsSinceEpoch;
        final snapshot = List.generate(
          9,
          (i) => EnteFile()
            ..generatedID = i + 1
            ..localID = '$i'
            ..fileType = i == 0 ? FileType.video : FileType.image
            ..creationTime = time((dateFirst ? 2024 : 2022) - i),
        );
        final videos = search.getFileTypeResult(
          fileType: FileType.video,
          typeName: 'Videos',
        );
        final active = search.getAllFilesForSearch();
        final changed = snapshot.toList();
        const gps = Location(latitude: 12, longitude: 32);
        // A late correction for a different revision must be ignored.
        Bus.instance.fire(
          LocalPhotosUpdatedEvent.metadata([
            snapshot.first.copyWith(mediaRevision: 7, location: gps),
          ], locationsChanged: true),
        );
        for (final date in [dateFirst, !dateFirst]) {
          if (date) {
            changed.last = changed.last.copyWith(creationTime: time(2024));
            Bus.instance.fire(
              LocalPhotosUpdatedEvent.metadata(
                [changed.last],
                changedDateIDs: {changed.last.localID!},
              ),
            );
          } else {
            for (var i = 1; i < changed.length; i++) {
              changed[i] = changed[i].copyWith(location: gps);
              Bus.instance.fire(
                LocalPhotosUpdatedEvent.metadata([
                  changed[i],
                ], locationsChanged: true),
              );
            }
          }
          await pumpEventQueue();
        }
        final year = search.getYearSearchResults('2024');
        source.loads.single.complete(snapshot);
        await pumpEventQueue();
        expect(source.loads, hasLength(1));
        expect((await videos).resultFiles().single.location, isNull);
        // SQLite breaks ties on capture and modification times by descending ID.
        expect((await year).single.resultFiles().map((file) => file.localID), [
          '8',
          if (dateFirst) '0',
        ]);
        final rows = await active;
        expect(rows.first.localID, '8');
        expect(rows.where((file) => file.location == gps), hasLength(8));
      },
    );
  }

  test('a late search snapshot cannot replace a newer library', () async {
    final source = _SearchFiles();
    final search = SearchService(source);
    final old = search.getAllFilesForSearch();
    final hasAny = search.hasAnyFilesForSearch();
    search.invalidateFileCaches();
    final fresh = search.getAllFilesForSearch();
    final current = [EnteFile()..localID = 'new'];
    source.loads.last.complete(current);
    expect(await fresh, same(current));
    source.loads.first.complete([]);
    expect(await old, same(current));
    expect(await hasAny, isTrue);
    expect(await search.getAllFilesForSearch(), same(current));
    expect(source.loads, hasLength(2));
  });

  test('a failed search load is retried without another import', () async {
    final source = _SearchFiles();
    final search = SearchService(source);
    final failed = expectLater(search.getAllFilesForSearch(), throwsStateError);
    final shared = expectLater(search.hasAnyFilesForSearch(), throwsStateError);
    source.loads.single.completeError(StateError('read failed'));
    await Future.wait([failed, shared]);
    final retry = search.getAllFilesForSearch();
    source.loads.last.complete([]);
    expect(await retry, isEmpty);
    expect(source.loads, hasLength(2));
  });

  test('a stable ID lookup follows a move and excludes a reused ID', () async {
    final keys = OfflineFilesDB.instance;
    await keys.recordIdentities({'move': 'first', 'reuse': 'second'});
    final ids = await keys.ensureLocalIntIds(['move', 'reuse']);
    final source = _SearchFiles();
    final pending = SearchService(source).getFilesForLocalIntIds(ids.values);
    await source.started.future;
    await keys.moveKeys([
      const CompletedFolderMove('receipt', 'move', 'first', 'moved', 'third'),
    ]);
    await keys.recordIdentities({'reuse': 'different'});
    final db = await files.sqliteAsyncDB;
    await db.executeBatch(
      "INSERT INTO files (local_id, title, file_type, creation_time, modification_time) VALUES (?, 'photo.jpg', 0, 10, 10)",
      [
        ['moved'],
        ['reuse'],
      ],
    );
    source.resume.complete();
    final found = await pending;
    expect(found.keys, [ids['move']]);
    expect(found.values.single.localID, 'moved');
  });

  test(
    'an interrupted replacement is retried before accepting the new identity',
    () async {
      final keys = OfflineFilesDB.instance;
      await keys.recordIdentities({'42': 'first'});
      final key = await keys.getOrCreateLocalIntId('42');
      final db = await files.sqliteAsyncDB;
      await db.execute(
        "INSERT INTO files (local_id, title, file_type, creation_time, modification_time) VALUES ('42', 'old.jpg', 0, 10, 10)",
      );
      await expectLater(
        keys.recordIdentities({
          '42': 'second',
        }, beforeReplace: (_) async => throw StateError('interrupted')),
        throwsStateError,
      );
      expect(await keys.getOrCreateLocalIntId('42'), key);
      await keys.recordIdentities(
        {'42': 'second'},
        beforeReplace: (ids) async {
          await files.deleteUnSyncedLocalFiles(ids.toList());
        },
      );
      expect(await files.getLocalFileRevisions(), isEmpty);
      expect(await keys.getOrCreateLocalIntId('42'), isNot(key));
      expect(await keys.recordIdentities({'42': 'second'}), isEmpty);
    },
  );

  test(
    'an interrupted scan keeps edits but skips verified moves on remount',
    () async {
      final keys = OfflineFilesDB.instance;
      const identities = {'61': 'edited', '62': 'moved'};
      await keys.recordIdentities(identities, revisions: {'61': 1, '62': 2});
      final edited = await keys.getOrCreateLocalIntId('61');
      const revisions = {'61': 3, '62': 4};
      await keys.recordIdentities(
        identities,
        revisions: revisions,
        existing: {'61': 1, '62': 4},
      );
      expect(await files.hasPendingEdits(), isTrue);
      // Stop before refreshing the gallery. Neither row survives the unmount.
      await keys.recordIdentities(identities, revisions: revisions);
      final pending = <int>[];
      await files.invalidatePendingEdits((ids) async => pending.addAll(ids));
      expect(pending, [edited]);
    },
  );

  test(
    'returning and transferred photos keep tags but recheck changed pixels',
    () async {
      final keys = OfflineFilesDB.instance;
      const identities = {'51': 'a', '52': 'b'};
      await keys.recordIdentities(identities, revisions: {'51': 1, '52': 2});
      final ids = await keys.getLocalIntIdsForLocalIds(identities.keys);
      await files.invalidatePendingEdits((_) async => fail('New keys'));
      await keys.recordIdentities(identities, revisions: {'51': 1, '52': 3});
      final batches = <List<int>>[];
      await files.invalidatePendingEdits((ids) async => batches.add(ids));
      expect(await keys.getLocalIntIdsForLocalIds(identities.keys), ids);
      await keys.moveKeys([
        const CompletedFolderMove('move', '51', 'a', '53', 'c'),
      ]);
      expect(await keys.getOrCreateLocalIntId('53'), ids['51']);
      await files.invalidatePendingEdits((ids) async => batches.add(ids));
      expect(batches, [
        [ids['52']],
        [ids['51']],
      ]);
    },
  );

  test(
    'an edit with the same timestamp invalidates size and stale metadata',
    () async {
      final db = await files.sqliteAsyncDB;
      await db.execute(
        "INSERT INTO files (local_id, title, file_type, creation_time, modification_time, updation_time, file_size) VALUES ('7', 'test.jpg', 0, 10, 10, 1, 123456789)",
      );
      final file = (await files.getPendingLocalFiles(4, limit: 1)).single;
      file.mediaRevision = 2;
      await files.refreshModifiedLocalFiles([file], {'7': 42});
      expect(await files.getLocalFileRevisions(), {'7': 2});
      expect(
        (await files.getPendingLocalFiles(4, limit: 1)).single.fileSize,
        isNull,
      );
      expect(
        await files.updateOfflineImportMetadata(
          file.generatedID!,
          processingVersion: 4,
          modificationTime: 10,
          mediaRevision: 1,
        ),
        isFalse,
      );
      expect(
        await files.updateOfflineImportMetadata(
          file.generatedID!,
          processingVersion: 4,
          modificationTime: 10,
          mediaRevision: 2,
          fileSize: 1000,
        ),
        isTrue,
      );
      file
        ..title = 'renamed.jpg'
        ..deviceFolder = 'Trips'
        ..mediaRevision = 3;
      await files.invalidatePendingEdits((ids) async => expect(ids, [42]));
      final matches = await files.getLocalFiles(['7']);
      final ranked = List.of(matches);
      final moved = SearchService.instance
          .resultUpdates(matches, original: ranked, semantic: true)
          .first;
      // Even a scan requested during the native rename sees the receipt.
      final sync = LocalSyncService.instance;
      final rename = Completer<Map<String, (int, int)>>();
      final move = sync.performMove(
        () => rename.future,
        (revisions) => revisions,
      );
      final scan = sync.removeUnavailableFiles(
        {'7'},
        LocalOrganizationService(
          db: LocalOrganizationDB.instance,
          resolveIdentities: (_) async {
            expect(await files.getLocalFileRevisions(), {'7': 3});
            return {'7': 'same'};
          },
        ),
      );
      rename.complete({'7': (2, 3)});
      await move;
      await scan;
      await files.refreshModifiedLocalFiles([file], {'7': 42});
      await files.invalidatePendingEdits((_) async => fail('Verified move'));
      Bus.instance.fire(
        LocalPhotosUpdatedEvent([file], source: 'syncAllChange'),
      );
      expect((await moved).isRemoval, isFalse);
      expect(matches.single.deviceFolder, 'Trips');
      expect(ranked.single.mediaRevision, 3);
      expect(await files.getLocalFileRevisions(), {'7': 3});
      expect(await files.getPendingLocalFiles(4, limit: 1), isEmpty);

      // A second move keeps the original pixels, a later edit does not.
      await files.recordMovedRevisions({'7': (3, 4)});
      expect((await files.getLocalFiles(['7'])).single.contentRevision, 2);
      final edited = SearchService.instance
          .resultUpdates(matches, original: ranked, semantic: true)
          .first;
      await files.refreshModifiedLocalFiles(
        [file..mediaRevision = 5],
        {'7': 42},
      );
      Bus.instance.fire(LocalPhotosUpdatedEvent.backgroundSync());
      expect((await edited).isRemoval, isTrue);
      expect(ranked, isEmpty);
      expect(await files.pendingEditIds([42, 43]), {42});
      expect(await files.pendingEditIds([43]), isEmpty);
    },
  );

  test(
    'an edit before a move is retried even after committing its revision',
    () async {
      final db = await files.sqliteAsyncDB;
      await db.execute('''
      INSERT INTO files (local_id, title, file_type, creation_time, modification_time, updation_time, file_size, metadata_version, latitude, longitude)
      VALUES ('7', 'test.jpg', 0, 10, 10, 1, 12345, 4, 23, 45)
    ''');
      final file = (await files.getLocalFiles(['7'])).single
        ..title = 'edited.jpg'
        ..deviceFolder = 'Trips'
        ..mediaRevision = 3;
      // The last scan saw generation 1. A move from 2 to 3 cannot vouch for 2.
      await files.recordMovedRevisions({'7': (2, 3)});
      await files.refreshModifiedLocalFiles([file], {'7': 42});
      final edited = (await files.getPendingLocalFiles(4, limit: 1)).single;
      expect(edited.fileSize, isNull);
      expect(edited.hasLocation, isFalse);
      expect(edited.title, file.title);
      await expectLater(
        files.invalidatePendingEdits((_) async => throw StateError('ML busy')),
        throwsStateError,
      );
      await files.refreshModifiedLocalFiles([file], {'7': 42});
      final batches = <List<int>>[];
      await files.invalidatePendingEdits((ids) async {
        batches.add(ids);
        // An edit by the other engine must survive this acknowledgement.
        file.mediaRevision = 4;
        await files.refreshModifiedLocalFiles([file], {'7': 42});
      });
      await files.invalidatePendingEdits((ids) async => batches.add(ids));
      await files.invalidatePendingEdits((ids) async => batches.add(ids));
      expect(batches, [
        [42],
        [42],
      ]);
    },
  );

  test("refreshes only current local rows", () async {
    final db = await files.sqliteAsyncDB;
    await db.execute('''
      INSERT INTO ${FilesDB.filesTable}
        (${FilesDB.columnLocalID}, ${FilesDB.columnUploadedFileID},
         ${FilesDB.columnCollectionID}, ${FilesDB.columnTitle},
         ${FilesDB.columnCreationTime}, ${FilesDB.columnModificationTime},
         ${FilesDB.columnLatitude}, ${FilesDB.columnLongitude},
         ${FilesDB.columnMetadataVersion}, ${FilesDB.columnPubMMdEncodedJson})
      VALUES
        ('local', -1, 1, 'photo.jpg', 100, 100, 12.3, 45.6, 3,
         '{"caption":"Keep me","w":4000,"h":3000,"mediaType":1,"mvi":42,"dateTime":"2025-12-31T23:45:00"}'),
        ('local', 99, 2, 'photo.jpg', 100, 100, 12.3, 45.6, 1,
         '{"caption":"Keep me","w":4000,"h":3000}')
    ''');

    await files.backfillLocalDateTimes();
    final localRowID =
        (await db.get(
              "SELECT _id FROM files WHERE local_id = 'local' AND uploaded_file_id = -1",
            ))['_id']
            as int;
    final edited = EnteFile()
      ..localID = "local"
      ..creationTime = 150
      ..duration = 35
      ..modificationTime = 200
      ..pubMmdEncodedJson = '{"w":800,"h":600}';
    await files.refreshModifiedLocalFiles([edited], {});
    expect(
      await files.updateOfflineImportMetadata(
        localRowID,
        processingVersion: 2,
        modificationTime: 100,
      ),
      isFalse,
    );

    final rows = await db.getAll('SELECT * FROM ${FilesDB.filesTable}');
    var local = rows.first;
    expect(local[FilesDB.columnCreationTime], 150);
    expect(local[FilesDB.columnDuration], 35);
    expect(local[FilesDB.columnLocalDateTime], phoneWallClock(150));
    expect(
      (
        local[FilesDB.columnModificationTime],
        local[FilesDB.columnMetadataVersion],
        local[FilesDB.columnLatitude],
        local[FilesDB.columnLongitude],
      ),
      (200, -1, null, null),
    );
    expect(jsonDecode(local[FilesDB.columnPubMMdEncodedJson] as String), {
      "caption": "Keep me",
      "w": 800,
      "h": 600,
    });
    final uploaded = rows.last;
    expect(
      (
        uploaded[FilesDB.columnModificationTime],
        uploaded[FilesDB.columnMetadataVersion],
        uploaded[FilesDB.columnLatitude],
        uploaded[FilesDB.columnLongitude],
      ),
      (100, 1, 12.3, 45.6),
    );

    expect(
      await files.updateOfflineImportMetadata(
        localRowID,
        processingVersion: 2,
        modificationTime: 200,
        dimensions: (width: 600, height: 800),
        mediaType: 0,
      ),
      isTrue,
    );
    edited
      ..title = "photo-2.jpg"
      ..deviceFolder = "Trips";
    await files.refreshModifiedLocalFiles([edited], {});
    local = (await db.getAll(
      'SELECT * FROM ${FilesDB.filesTable} WHERE ${FilesDB.columnUploadedFileID} = -1',
    )).single;
    final metadata = jsonDecode(
      local[FilesDB.columnPubMMdEncodedJson] as String,
    );
    expect(local[FilesDB.columnTitle], "photo-2.jpg");
    expect(local[FilesDB.columnDeviceFolder], "Trips");
    expect(
      (
        metadata['caption'],
        metadata['w'],
        metadata['h'],
        metadata['mediaType'],
        metadata.containsKey('mvi'),
        local[FilesDB.columnMetadataVersion],
      ),
      ("Keep me", 600, 800, 0, false, 2),
    );
  });
}

class _SearchFiles extends Fake implements FilesDB {
  final loads = <Completer<List<EnteFile>>>[];
  final started = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<List<EnteFile>> getAllFilesFromDB() {
    final load = Completer<List<EnteFile>>();
    loads.add(load);
    return load.future;
  }

  @override
  Future<List<EnteFile>> getLocalFiles(
    List<String> localIDs, {
    bool dedupeByLocalID = false,
    int? creationStartTime,
    int? creationEndTime,
    int? limit,
    bool? asc,
  }) async {
    if (!started.isCompleted) started.complete();
    await resume.future;
    return FilesDB.instance.getLocalFiles(
      localIDs,
      dedupeByLocalID: dedupeByLocalID,
    );
  }
}

class _PhotosRustApi extends Fake implements EntePhotosRustApi {
  @override
  List<(int, int)> crateApiCalendarApiCalendarRanges({
    required int oldestYear,
    required int newestYear,
    int? year,
    int? month,
    int? day,
  }) => [
    (
      DateTime.utc(year!).microsecondsSinceEpoch,
      DateTime.utc(year + 1).microsecondsSinceEpoch,
    ),
  ];

  @override
  int crateApiMetadataApiPhotoLocalTime({
    required int creationTime,
    String? localDateTime,
    required int utcOffsetSeconds,
  }) => DateTime.parse("${localDateTime}Z").microsecondsSinceEpoch;
}

class _PathProvider extends PathProviderPlatform {
  _PathProvider(this.path);
  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}
