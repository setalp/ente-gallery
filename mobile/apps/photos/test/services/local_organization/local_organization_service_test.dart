import 'dart:async';
import 'dart:io';

import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/local_organization_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/utils/device_info.dart';
import 'package:sqlite_async/sqlite_async.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late LocalOrganizationDB db;
  late LocalOrganizationService store;
  late Map<String, String> media;
  Future<Map<String, String>> resolve(List<String> ids) async => {
    for (final id in ids)
      if (media.containsKey(id)) id: media[id]!,
  };
  final a = EnteFile()
    ..localID = '10'
    ..fileType = FileType.image
    ..creationTime = 10;
  final b = EnteFile()
    ..localID = '20'
    ..fileType = FileType.video
    ..creationTime = 20;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('gallery_organization_');
    db = LocalOrganizationDB(path: '${directory.path}/organization.db');
    media = {'10': 'generation:original', '20': 'generation:video'};
    store = LocalOrganizationService(db: db, resolveIdentities: resolve);
    await store.init(observeMedia: false);
  });
  tearDown(() async {
    store.dispose();
    await db.close();
    await directory.delete(recursive: true);
  });

  test('upgrade drops virtual albums while preserving favorite identities', () async {
    final path = '${directory.path}/legacy.db';
    final old = SqliteDatabase(path: path);
    await old.execute(
      'CREATE TABLE local_assets (local_id TEXT PRIMARY KEY, identity TEXT NOT NULL, favorite INTEGER NOT NULL DEFAULT 0)',
    );
    await old.execute(
      'CREATE TABLE local_albums (id INTEGER PRIMARY KEY, name TEXT)',
    );
    await old.execute(
      'CREATE TABLE local_album_files (album_id INTEGER, local_id TEXT)',
    );
    await old.execute(
      "INSERT INTO local_assets VALUES ('10', 'generation:original', 1), ('20', 'generation:video', 0)",
    );
    await old.execute(
      "INSERT INTO local_albums VALUES (1, 'Old virtual album')",
    );
    await old.execute(
      "INSERT INTO local_album_files VALUES (1, '10'), (1, '20')",
    );
    await old.execute('PRAGMA user_version = 1');
    await old.close();
    final upgraded = LocalOrganizationDB(path: path);
    try {
      final snapshot = await upgraded.read();
      expect(snapshot, {'10': 'generation:original'});
      final tables = await (await upgraded.database).getAll(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'local_album%'",
      );
      expect(tables, isEmpty);
      expect(media, {'10': 'generation:original', '20': 'generation:video'});
    } finally {
      await upgraded.close();
    }
  });
  test('favorites survive closing and reopening SQLite', () async {
    await store.setFavorites([a], true);
    store.dispose();
    await db.close();
    store = LocalOrganizationService(db: db, resolveIdentities: resolve);
    await store.init(observeMedia: false);
    expect(store.isFavorite(a), isTrue);
    expect(store.isFavorite(b), isFalse);
  });

  for (final modern in [true, false]) {
    test('favorite rejects a replaced selection (modern: $modern)', () async {
      supportsDeviceFolders = modern;
      addTearDown(() => supportsDeviceFolders = false);
      final selection = SelectionIdentities(read: resolve)..add([a, b]);
      media['10'] = 'replacement';
      await expectLater(
        store.setFavorites([a, b], true, selection: selection),
        throwsStateError,
      );
      expect(await db.read(), isEmpty);
    });
  }

  test('bulk favorite and unfavorite persist', () async {
    await store.setFavorites([a, b], true);
    expect(store.favoriteIDs, {'10', '20'});
    await store.setFavorites([a, b], false);
    expect(store.favoriteIDs, isEmpty);
    expect(await db.read(), isEmpty);
  });

  test('upgrading and refreshing verifies only current favorites', () async {
    await store.setFavorites([a], true);
    store.dispose();
    final old = await db.database;
    await old.execute(
      "INSERT INTO local_assets VALUES ('20', 'generation:video', 0)",
    );
    await old.execute('PRAGMA user_version = 3');
    await db.close();
    final queries = <List<String>>[];
    store = LocalOrganizationService(
      db: db,
      resolveIdentities: (ids) {
        queries.add(ids);
        return resolve(ids);
      },
    );
    await store.init();
    var notifications = 0;
    store.addListener(() => notifications++);
    Bus.instance.fire(LocalPhotosUpdatedEvent.metadata([a]));
    Bus.instance.fire(
      LocalPhotosAddedEvent(
        [b],
        source: 'loadedPhoto',
        hasRecentNewLocalDiscovery: true,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(queries, [
      ['10'],
    ]);
    await store.setFavorites([b], false);
    await Future.wait([store.refresh(), store.refresh()]);
    expect(queries, [
      ['10'],
      ['10'],
    ]);
    expect(notifications, 0);
    await store.setFavorites([a], false);
    expect(notifications, 1);
    queries.clear();
    await store.refresh();
    expect(queries, isEmpty);
    expect(await db.read(), isEmpty);
  });

  test(
    'permission loss, trash or absent storage hides but preserves metadata',
    () async {
      await store.setFavorites([a], true);
      media.remove('10');
      await store.refresh();
      expect(store.isFavorite(a), isFalse);
      expect((await db.read()).keys.toSet(), {'10'});
      media['10'] = 'generation:original';
      await store.refresh();
      expect(store.isFavorite(a), isTrue);
    },
  );

  test('reused numeric ID cannot inherit previous favorites', () async {
    await store.setFavorites([a], true);
    media['10'] = 'generation:replacement';
    await store.refresh();
    expect(store.isFavorite(a), isFalse);
    await store.setFavorites([a], true);
    expect((await db.read())['10'], 'generation:replacement');
  });

  test(
    'rename and in-place edit keep generation; a saved copy starts fresh',
    () async {
      await store.setFavorites([a], true);
      final edited = a.copyWith(
        title: 'Renamed',
        modificationTime: 900,
        creationTime: 500,
      );
      await store.refresh();
      expect(store.isFavorite(edited), isTrue);
      final copy = a.copyWith(localID: '30');
      media['30'] = 'generation:copy';
      expect(store.isFavorite(copy), isFalse);
    },
  );

  test(
    'legacy content change drops favorites instead of guessing identity',
    () async {
      media['10'] = 'sha256:old';
      await store.setFavorites([a], true);
      media['10'] = 'sha256:new';
      await store.refresh();
      expect(store.isFavorite(a), isFalse);
    },
  );

  test(
    'bulk writes fail atomically when any selected asset is inaccessible',
    () async {
      media.remove('20');
      await expectLater(store.setFavorites([a, b], true), throwsStateError);
      expect(store.favoriteIDs, isEmpty);
      await store.setFavorites([a], true);
      expect(
        store.isFavorite(a),
        isTrue,
        reason: 'A failed write does not poison the operation queue',
      );
    },
  );

  test(
    'queries failing at the platform boundary preserve durable state',
    () async {
      await store.setFavorites([a], true);
      store.dispose();
      store = LocalOrganizationService(
        db: db,
        resolveIdentities: (_) async => throw StateError('permission denied'),
      );
      await store.init(observeMedia: false);
      expect(store.favoriteIDs, isEmpty);
      expect((await db.read()).keys.toSet(), {'10'});
    },
  );

  test(
    'concurrent UI operations commit and publish in request order',
    () async {
      await Future.wait([
        store.setFavorites([a], true),
        store.setFavorites([b], true),
        store.setFavorites([a], false),
      ]);
      expect(store.favoriteIDs, {'20'});
      expect((await db.read()).keys.toSet(), {'20'});
    },
  );

  test(
    'large batch stays atomic and deduplicated past SQLite bind limits',
    () async {
      final files = List.generate(
        1100,
        (i) => EnteFile()
          ..localID = '${i + 100}'
          ..fileType = FileType.image,
      );
      media.addEntries(
        files.map((f) => MapEntry(f.localID!, 'generation:${f.localID}')),
      );
      await store.setFavorites(files, true);
      expect(store.favoriteIDs, hasLength(1100));
      media.updateAll((id, _) => 'replacement:$id');
      await store.refresh();
      expect(store.favoriteIDs, isEmpty);
      expect(await db.read(), isEmpty);
    },
  );
  test(
    'browsing unorganized media checks access without hashing the library',
    () async {
      await store.setFavorites([a], true);
      store.dispose();
      final identityQueries = <List<String>>[];
      final accessQueries = <List<String>>[];
      store = LocalOrganizationService(
        db: db,
        resolveIdentities: (ids) async {
          identityQueries.add(ids);
          return resolve(ids);
        },
        resolveAvailability: (ids) async {
          accessQueries.add(ids);
          return {};
        },
      );
      await store.init(observeMedia: false);
      identityQueries.clear();
      expect(await store.accessibleIDs(['20']), isEmpty);
      expect(identityQueries, isEmpty);
      expect(accessQueries, [
        ['20'],
      ]);
      expect(store.isFavorite(a), isTrue);
    },
  );
  const moved = CompletedFolderMove(
    'move-1',
    '10',
    'generation:original',
    '30',
    'generation:copy',
  );
  test('cross-volume receipts preserve favorites after restart', () async {
    await store.setFavorites([a], true);
    media.remove('10');
    media['30'] = 'generation:copy';
    store.dispose();
    await db.close();
    store = LocalOrganizationService(db: db, resolveIdentities: resolve);
    await store.init(observeMedia: false);
    expect(await store.applyCompletedMoves([moved]), ['move-1']);
    expect(store.isFavorite(a.copyWith(localID: '30')), isTrue);
    expect(store.isFavorite(a), isFalse);
    expect(await db.read(), {'30': 'generation:copy'});
  });
  test(
    'replayed receipt cannot undo a later unfavorite after failed ACK',
    () async {
      await store.setFavorites([a], true);
      media['30'] = 'generation:copy';
      await store.applyCompletedMoves([moved]);
      final copy = a.copyWith(localID: '30');
      await store.setFavorites([copy], false);
      expect(await store.applyCompletedMoves([moved]), ['move-1']);
      expect(store.isFavorite(copy), isFalse);
    },
  );
  test(
    'resume retries a move deferred while its volume was disconnected',
    () async {
      await store.setFavorites([a], true);
      media.remove('10');
      store.dispose();
      store = LocalOrganizationService(db: db, resolveIdentities: resolve);
      final recovered = Completer<void>();
      await store.init(
        recoverMoves: () async {
          await store.applyCompletedMoves([moved]);
        },
      );
      expect(store.favoriteIDs, isEmpty);
      store.addListener(recovered.complete);
      media['30'] = 'generation:copy';
      store.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await recovered.future;
      await store.refresh();
      expect(store.isFavorite(a.copyWith(localID: '30')), isTrue);
    },
  );
  test('reused destination ID never receives an old favorite', () async {
    await store.setFavorites([a], true);
    media['30'] = 'generation:unrelated';
    expect(await store.applyCompletedMoves([moved]), isEmpty);
    expect(store.isFavorite(a.copyWith(localID: '30')), isFalse);
  });
  test('reused source ID cannot transfer a different file favorite', () async {
    media['10'] = 'generation:unrelated';
    await store.setFavorites([a], true);
    media['30'] = 'generation:copy';
    expect(await store.applyCompletedMoves([moved]), ['move-1']);
    expect(store.isFavorite(a.copyWith(localID: '30')), isFalse);
  });
  test(
    'a moved nonfavorite does not clear an existing destination favorite',
    () async {
      media['30'] = 'generation:copy';
      final copy = a.copyWith(localID: '30');
      await store.setFavorites([copy], true);
      await store.applyCompletedMoves([moved]);
      expect(store.isFavorite(copy), isTrue);
    },
  );
}
