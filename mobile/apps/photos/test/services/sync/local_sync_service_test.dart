import 'dart:io';

import 'package:computer/computer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/sync_status_update_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/app_lifecycle_service.dart';
import 'package:photos/services/sync/import/diff.dart';
import 'package:photos/services/sync/import/local_assets.dart';
import 'package:photos/services/sync/import/model.dart';
import 'package:photos/services/sync/local_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => Computer.shared().turnOn(workersCount: 1));
  tearDownAll(() => Computer.shared().turnOff());

  test(
    'first import accepts selected photos without requesting permission',
    () async {
      const channel = MethodChannel('com.fluttercandies/photo_manager');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final directory = await Directory.systemTemp.createTemp('sync_');
      final paths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(directory.path);
      final statuses = <SyncStatus>[];
      final sub = Bus.instance.on<SyncStatusUpdate>().listen(
        (event) => statuses.add(event.status),
      );
      addTearDown(() async {
        await sub.cancel();
        messenger.setMockMethodCallHandler(channel, null);
        await (await FilesDB.instance.sqliteAsyncDB).close();
        PathProviderPlatform.instance = paths;
        await directory.delete(recursive: true);
      });
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'getPermissionState' => PermissionState.limited.index,
          'getAssetPathList' => {'data': []},
          'notify' => true,
          _ => fail('Unexpected ${call.method}'),
        },
      );
      SharedPreferences.setMockInitialValues({});
      ServiceLocator.instance.prefs = await SharedPreferences.getInstance();
      AppLifecycleService.instance.isForeground = true;
      final sync = LocalSyncService.instance;
      await sync.init(ServiceLocator.instance.prefs);
      await sync.sync();
      expect(sync.hasCompletedFirstImport(), isTrue);
      expect(statuses, [
        SyncStatus.startedFirstGalleryImport,
        SyncStatus.completedFirstGalleryImport,
      ]);
      // Imports leave interrupted edits for the next exclusive ML run.
      final db = await FilesDB.instance.sqliteAsyncDB;
      await db.execute('INSERT INTO pending_ml_edits (file_id) VALUES (42)');
      await sync.sync(fullScan: false);
      expect(await FilesDB.instance.hasPendingEdits(), isTrue);
    },
  );

  void mockDeviceFolders({
    required int count,
    required List<String> Function(String path, int page) pageIDs,
  }) {
    const channel = MethodChannel('com.fluttercandies/photo_manager');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'getAssetCountFromPath'
          ? count
          : {
              'data': [
                if (call.method == 'getAssetPathList') ...[
                  {'id': 'b', 'name': 'Trips', 'isAll': false},
                  {'id': 'a', 'name': 'Camera', 'isAll': false},
                ] else
                  for (final id in pageIDs(
                    call.arguments['id'] as String,
                    call.arguments['page'] as int,
                  ))
                    {
                      'id': id,
                      'type': id == '3' ? 2 : 1,
                      'duration': id == '3' ? 35 : 0,
                      'width': 10,
                      'height': 10,
                      'title': call.arguments['id'] == 'a'
                          ? '$id-moved.jpg'
                          : '$id-new.jpg',
                      'createDt': 1700000000,
                      'modifiedDt': 1700000000,
                    },
              ],
            },
    );
  }

  test(
    'full scan repairs duplicate folder mappings after an empty incremental scan',
    () async {
      mockDeviceFolders(
        count: 1,
        pageIDs: (path, _) => [path == 'a' ? '6' : '7'],
      );
      // A previous scan recorded a move to Trips but never pruned Camera.
      // The photo moved back without a change in size or modification time.
      final revisions = <String, int>{};
      final paths = {
        'a': {'6'},
        'b': {'6', '7'},
      };
      Future<(List<LocalPathAsset>, List<EnteFile>, Map<String, EnteFile>)>
      scan(Set<String> ambiguousIDs) => getAllLocalAssets(
        {'6': 11, '7': 11},
        paths,
        ambiguousIDs: ambiguousIDs,
        revisions: revisions,
        verifyIdentities: (ids) async {
          for (final id in ids.toList()) {
            revisions[id] = 11;
          }
          return {};
        },
      );
      final (assets, changed, added) = await scan({'6'});
      expect(added, isEmpty);
      expect(changed.map((file) => file.localID), ['6']);
      expect(changed.single.deviceFolder, 'Camera');
      expect(changed.single.title, '6-moved.jpg');
      final diff = await getDiffFromExistingImport(assets, {'6', '7'}, paths);
      expect(diff.deletePathToLocalIDs['b'], {'6'});
      paths['b']!.remove('6');
      expect((await scan({})).$2, isEmpty);
    },
  );

  test(
    'full scan reuses assets for moved items and newly discovered videos',
    () async {
      mockDeviceFolders(
        count: 2 * assetFetchPageSize + 1,
        // A short page, an empty page, then a new video.
        pageIDs: (path, page) => switch (page) {
          0 => [
            '1',
            '2',
            '4',
            '1',
            if (path == 'a') ...['5', '6'],
          ],
          2 => ['3'],
          _ => [],
        },
      );
      // The final folder may already be indexed and IDs verified on first sight.
      final replaced = {'2'};
      // 5 moved between passes and appears only in its new folder.
      // 6 moved back into a folder still indexed from before the first move.
      final revisions = {'4': 11, '5': 11, '6': 11};
      var checks = 0;
      final (_, changed, added) = await getAllLocalAssets(
        {'1': null, '2': null, '4': 10, '5': 11, '6': 11},
        {
          'a': {'1', '6'},
          'b': {'2', '4', '5', '6'},
        },
        ambiguousIDs: {'6'},
        revisions: revisions,
        verifyIdentities: (ids) async {
          expect(ids.contains('4'), checks++ > 0);
          if (ids.contains('4')) revisions['4'] = 12;
          if (ids.contains('5')) revisions['5'] = 13;
          // On older Android versions the size-based revision can be unchanged.
          if (checks == 2) expect(ids, contains('6'));
          return ids.where(replaced.remove).toSet();
        },
      );
      expect(changed.map((file) => file.localID), ['1', '4', '5', '6']);
      expect(changed.skip(1).map((file) => file.mediaRevision), [12, 13, 11]);
      expect(added.keys, ['2', '3']);
      expect(added['3']!.duration, 35);
      for (final file in [...changed, ...added.values]) {
        expect(file.deviceFolder, 'Camera');
        expect(file.title, '${file.localID}-moved.jpg');
      }

      // A concurrent move can repeat rows within a page or across folders.
      final result = await getLocalPathAssetsAndFiles(0, 1700000000000000);
      expect(result.item1.map((path) => path.pathID), ['b', 'a']);
      expect(result.item1.every((path) => path.localIDs.contains('1')), isTrue);
      expect(result.item2.map((file) => file.localID), [
        '1',
        '2',
        '4',
        '3',
        '5',
        '6',
      ]);
      expect(result.item2.first.deviceFolder, 'Camera');
      expect(result.item2.first.title, '1-moved.jpg');
    },
  );

  test(
    'full scan detects missing photos even when their entire folder disappeared',
    () async {
      final diff = await getDiffFromExistingImport(
        [
          LocalPathAsset(pathID: 'a', pathName: 'A', localIDs: {'1'}),
          LocalPathAsset(pathID: 'b', pathName: 'B', localIDs: {'2'}),
        ],
        {'1', '2', '3', '4'},
        {
          'a': {'1', '2', '3'},
        },
      );
      expect(diff.missingLocalIDs, {'3', '4'});
      expect(diff.newPathToLocalIDs['b'], {'2'});
    },
  );
}

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}
