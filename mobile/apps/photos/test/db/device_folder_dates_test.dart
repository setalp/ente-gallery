import 'dart:io';

import 'package:computer/computer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/device_files_db.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/local_organization_db.dart';
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/local_date_time.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/device_folders/device_folder_service.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/services/sync/import/diff.dart';
import 'package:photos/services/sync/import/model.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final files = FilesDB.instance;
  late Directory directory;
  late PathProviderPlatform previous;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.init(await SharedPreferences.getInstance());
    await Computer.shared().turnOn(workersCount: 1);
    directory = await Directory.systemTemp.createTemp('folder_dates_');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
  });
  tearDownAll(() async {
    await Computer.shared().turnOff();
    await (await files.sqliteAsyncDB).close();
    PathProviderPlatform.instance = previous;
    await directory.delete(recursive: true);
  });

  test(
    'reads folder dates for many IDs, excluding unrelated and missing IDs',
    () async {
      final db = await files.sqliteAsyncDB;
      await db.executeBatch(
        "INSERT INTO files (local_id, creation_time, title, modification_time, file_type) VALUES (?, ?, 'photo.jpg', 0, 0)",
        [
          for (var i = 0; i < 1002; i++) ['$i', i * 1000000],
          ["quote'id", 42],
        ],
      );
      final result = await files.getLocalCreationTimes([
        for (var i = 0; i < 1001; i++) '$i',
        "quote'id",
        'not-imported',
      ]);
      expect(result.length, 1002);
      expect(result['0'], phoneWallClock(0));
      expect(result['1000'], phoneWallClock(1000000000));
      expect(result["quote'id"], phoneWallClock(42));
      expect(result.containsKey('1001'), isFalse);
      expect(result.containsKey('not-imported'), isFalse);
      expect(await files.getLocalCreationTimes([]), isEmpty);
      final ids = [for (var i = 0; i < 1002; i++) '$i', "quote'id"];
      final newest = await files.getLocalFiles(
        ids,
        dedupeByLocalID: true,
        creationStartTime: 500000000,
        creationEndTime: 900000000,
        limit: 3,
        asc: false,
      );
      expect(newest.map((f) => f.localID), ['900', '899', '898']);
      final oldest = await files.getLocalFiles(
        ids,
        creationStartTime: 500000000,
        creationEndTime: 900000000,
        limit: 2,
        asc: true,
      );
      expect(oldest.map((f) => f.localID), ['500', '501']);
      expect(
        (await files.getLocalFiles(["quote'id"])).single.localID,
        "quote'id",
      );
      expect(await files.getLocalFiles([], limit: 3), isEmpty);
      expect(await files.hasAnyFile(localIDs: ids), isTrue);
      expect(await files.hasAnyFile(localIDs: ['missing']), isFalse);
      expect(await files.hasAnyFile(localIDs: []), isFalse);
      final page = await files.getLocalFilesPage(
        ['0', '1', '1', '2', 'missing'],
        0,
        2000000,
        limit: 2,
      );
      expect(page.files.map((file) => file.localID), ['2', '1']);
      expect(page.hasMore, isTrue);
      final remaining = await files.getLocalFilesPage(
        ['0', '1', '1', '2', 'missing'],
        0,
        1000000,
        limit: 2,
        asc: true,
      );
      expect(remaining.files.map((file) => file.localID), ['0', '1']);
      expect(remaining.hasMore, isFalse);
    },
  );

  test(
    'a vanished folder keeps its move evidence until the full scan',
    () async {
      final db = await files.sqliteAsyncDB;
      await db.execute(
        "INSERT INTO device_collections (id, name) VALUES ('gone', 'Trips')",
      );
      await files.insertPathIDToLocalIDMapping({
        'gone': {'6'},
        'current': {'6'},
      });
      await files.updateDeviceCoverWithCount([]);
      final (:paths, :ambiguousIDs) = await files.getDevicePathMappings();
      expect(paths['gone'], {'6'});
      expect(ambiguousIDs, {'6'});
      final diff = await getDiffFromExistingImport(
        [
          LocalPathAsset(
            pathID: 'current',
            pathName: 'Camera',
            localIDs: {'6'},
          ),
        ],
        {'6'},
        paths,
      );
      expect(diff.missingLocalIDs, isEmpty);
      expect(diff.deletePathToLocalIDs['gone'], {'6'});
      await files.deletePathIDToLocalIDMapping(diff.deletePathToLocalIDs);
      final repaired = await files.getDevicePathMappings();
      expect(repaired.paths['current'], {'6'});
      expect(repaired.ambiguousIDs, isEmpty);
    },
  );

  test("writes and removes device album mappings across chunks", () async {
    final db = await files.sqliteAsyncDB;
    await db.execute("DELETE FROM device_files");
    await db.execute(
      "INSERT INTO device_files (id, path_id) VALUES ('0', 'album-a'), ('c-0', 'album-c')",
    );
    final shared = {for (var i = 0; i < 7001; i++) "$i"};
    final mappings = {
      "album-a": shared,
      "album-b": shared,
      "album-c": {for (var i = 0; i < 7001; i++) "c-$i"},
    };

    await files.insertPathIDToLocalIDMapping(mappings);
    final (:paths, :ambiguousIDs) = await files.getDevicePathMappings();
    expect(paths, mappings);
    expect(ambiguousIDs, shared);

    await files.deletePathIDToLocalIDMapping({
      "album-a": mappings["album-a"]!,
      "album-b": {for (var i = 1; i < 7001; i++) "$i"},
    });
    expect((await files.getDevicePathMappings()).paths, {
      "album-b": {"0"},
      "album-c": mappings["album-c"],
    });
  });

  for (final action in ['trash', 'rename', 'move', 'copy', 'recover']) {
    test(
      '$action removes only confirmed originals and publishes their indexed files',
      () async {
        const channel = MethodChannel('folder-index-tests');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final ids = [for (var i = 1; i <= 7; i++) '200$i'];
        final db = await files.sqliteAsyncDB;
        await db.executeBatch(
          "INSERT OR REPLACE INTO files (local_id, creation_time, title, modification_time, file_type) VALUES (?, 1, 'photo.jpg', 0, 0)",
          [
            for (final id in ids) [id],
          ],
        );
        final original = await files.getLocalFiles(ids);
        final media = {'2001': 'old', '2007': 'reused', '3001': 'new'};
        final favorites = LocalOrganizationDB(
          path: '${directory.path}/$action.db',
        );
        final store = LocalOrganizationService(
          db: favorites,
          resolveIdentities: (ids) async => {
            for (final id in ids)
              if (media.containsKey(id)) id: media[id]!,
          },
        );
        await store.init(observeMedia: false);
        await store.setFavorites([
          original.firstWhere((f) => f.localID == '2001'),
        ], true);
        media.remove('2001');
        final deleted = <String>[];
        final subscription = Bus.instance.on<LocalPhotosUpdatedEvent>().listen((
          event,
        ) {
          if (event.type == EventType.deletedFromDevice) {
            deleted.addAll(event.updatedFiles.map((f) => f.localID!));
          }
        });
        addTearDown(() async {
          messenger.setMockMethodCallHandler(channel, null);
          await subscription.cancel();
          store.dispose();
          await favorites.close();
          await files.deleteUnSyncedLocalFiles(ids);
        });
        final operations = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'localMedia.folderMutate':
              return {
                'cancelled': false,
                'completed': false,
                'affectedIDs': ['2001', if (action == 'rename') '2002'],
                'failed': {'2003': 'Unavailable'},
                'directoryRemoved': false,
                'message': '',
              };
            case 'localMedia.folderTransfer':
              return {
                'cancelled': false,
                'transferred': {'2001': '3001', '2002': '2002', '2006': '3006'},
                'retainedCopies': {'2003': '3003'},
                'failed': {'2003': 'Retained', '2004': 'Failed'},
                'skipped': ['2005'],
              };
            case 'localMedia.folderCompletedMoves':
              return [
                for (final id in ['2001', if (action == 'recover') '2007'])
                  {
                    'key': 'receipt-$id',
                    'sourceID': id,
                    'sourceIdentity': 'old',
                    'destinationID': '3001',
                    'destinationIdentity': 'new',
                  },
              ];
            case 'localMedia.folderAcknowledgeMoves':
              operations.add('ack');
              return null;
            default:
              fail('Unexpected ${call.method}');
          }
        });
        final service = DeviceFolderService(
          client: DeviceFoldersClient(channel: channel),
          organization: store,
          onChanged: () async => operations.add('refresh'),
        );
        if (action == 'recover') {
          await service.reconcileCompletedMoves();
        } else if (action == 'rename' || action == 'trash') {
          await service.mutate(
            FolderMutationPreview(
              token: 'token',
              count: ids.length,
              nestedFolders: 0,
              action: action,
            ),
          );
        } else {
          await service.transfer(
            {for (final file in original) file.localID!: 'old'},
            const MediaFolder(volume: 'sdcard', path: 'Pictures/Trips/'),
            copy: action == 'copy',
          );
        }
        await Future<void>.delayed(Duration.zero);
        final expected = {
          if (action != 'copy') '2001',
          if (action == 'move') '2006',
        };
        expect(deleted, unorderedEquals(expected));
        final remaining = await files.getLocalFiles(ids);
        expect(
          remaining.map((f) => f.localID),
          unorderedEquals(ids.toSet().difference(expected)),
        );
        final moved =
            action == 'rename' || action == 'move' || action == 'recover';
        expect(operations, [
          if (moved) 'ack',
          if (action != 'recover') 'refresh',
        ]);
        expect(store.favoriteIDs.contains('3001'), moved);
      },
    );
  }
}

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}
