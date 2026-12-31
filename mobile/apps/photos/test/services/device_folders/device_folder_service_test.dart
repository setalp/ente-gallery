import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/cache/image_cache.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/local_date_time.dart';
import 'package:photos/services/device_folders/device_folder_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('gallery-folder-tests');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final client = DeviceFoldersClient(channel: channel);
  const folder = MediaFolder(
    volume: 'external_primary',
    path: 'Pictures/Trips/',
  );
  const selection = {'11': 'first', '12': 'second'};
  final files = [EnteFile()..localID = '11', EnteFile()..localID = '12'];
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'cover uses capture time, independently of the last modification',
    () async {
      final old = DateTime.utc(2020).microsecondsSinceEpoch;
      final recent = DateTime.utc(2025).microsecondsSinceEpoch;
      final modified = DateTime.utc(2026).microsecondsSinceEpoch;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'localMedia.folderDestinations') {
          expect(call.arguments['localIDs'], ['11']);
        } else {
          expect(call.method, 'localMedia.folders');
        }
        return [
          {
            'volume': folder.volume,
            'path': folder.path,
            'count': 2,
            if (call.method == 'localMedia.folderDestinations')
              'transferProblem': 'Storage is read-only',
            'modifiedAt': modified,
            'assetDates': [
              {
                'id': '11',
                'title': 'old.jpg',
                'createdSeconds': old ~/ 1000000,
                'modifiedSeconds': modified ~/ 1000000,
              },
              {
                'id': '12',
                'title': 'recent.jpg',
                'createdSeconds': recent ~/ 1000000,
                'modifiedSeconds': recent ~/ 1000000,
              },
            ],
          },
        ];
      });
      final service = DeviceFolderService(
        client: client,
        indexedCreationTimes: (_) async => {},
      );
      final result = (await service.list()).single;
      expect(result.coverID, '12');
      expect(result.newestPhotoTime, phoneWallClock(recent));
      expect(result.modifiedAt, modified);
      final destination = (await service.list(destinationFor: ['11'])).single;
      expect(destination.coverID, result.coverID);
      expect(destination.transferProblem, 'Storage is read-only');
    },
  );

  test(
    'unchanged folder destinations reuse covers until the index changes',
    () async {
      var reads = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final cached = call.arguments['revision'] == 'v1';
        return [
          {
            'volume': folder.volume,
            'path': folder.path,
            'revision': 'v1',
            'count': 1,
            if (cached) 'transferProblem': 'Read only',
            if (!cached)
              'assetDates': [
                {
                  'id': '11',
                  'title': '11.jpg',
                  'createdSeconds': 1,
                  'modifiedSeconds': 2,
                },
              ],
          },
        ];
      });
      final service = DeviceFolderService(
        client: client,
        indexedCreationTimes: (ids) async => {'11': ++reads},
        observeMedia: true,
      );
      expect((await service.list()).single.newestPhotoTime, 1);
      final cached = (await service.list(destinationFor: ['11'])).single;
      expect(cached.coverID, '11');
      expect(cached.newestPhotoTime, 1);
      expect(cached.transferProblem, 'Read only');
      expect(reads, 1);
      Bus.instance.fire(LocalPhotosUpdatedEvent.metadata(files));
      await Future<void>.delayed(Duration.zero);
      expect((await service.list()).single.newestPhotoTime, 1);
      Bus.instance.fire(
        LocalPhotosUpdatedEvent.metadata(files, changedDateIDs: {'11'}),
      );
      await Future<void>.delayed(Duration.zero);
      expect((await service.list()).single.newestPhotoTime, 2);
      Bus.instance.fire(
        LocalPhotosUpdatedEvent([], source: 'localDateTimeOrder'),
      );
      await Future<void>.delayed(Duration.zero);
      expect((await service.list()).single.newestPhotoTime, 3);
    },
  );

  test(
    'indexed Ente dates override raw dates; same names stay separate',
    () async {
      final older = DateTime.utc(2020).microsecondsSinceEpoch;
      final newer = DateTime.utc(2025).microsecondsSinceEpoch;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => [
          {
            'volume': 'external_primary',
            'path': 'Pictures/Trips/',
            'count': 2,
            'assetDates': [
              {
                'id': '11',
                'title': '11.jpg',
                'createdSeconds': newer ~/ 1000000,
                'modifiedSeconds': newer ~/ 1000000,
              },
              {
                'id': '12',
                'title': '12.jpg',
                'createdSeconds': older ~/ 1000000,
                'modifiedSeconds': newer ~/ 1000000,
              },
            ],
          },
          {
            'volume': 'sdcard',
            'path': 'Pictures/Trips/',
            'count': 1,
            'assetDates': [
              {
                'id': '13',
                'title': '13.jpg',
                'createdSeconds': older ~/ 1000000,
                'modifiedSeconds': newer ~/ 1000000,
              },
            ],
          },
          {
            'volume': 'external_primary',
            'path': 'Pictures/EnteGallery/Empty/',
            'count': 0,
          },
        ],
      );
      var reads = 0;
      final service = DeviceFolderService(
        client: client,
        indexedCreationTimes: (ids) async {
          reads++;
          expect(ids, ['11', '12', '13']);
          return {'11': older, '12': newer};
        },
      );
      final result = await service.list();
      expect(reads, 1);
      expect(result.map((f) => f.coverID), ['12', '13', null]);
      expect(result.map((f) => f.newestPhotoTime), [
        newer,
        phoneWallClock(older),
        0,
      ]);
    },
  );

  test(
    'unindexed files reuse filename and modification-date fallbacks',
    () async {
      final fallback = DateTime.utc(2020).microsecondsSinceEpoch;
      final modified = DateTime.utc(2026).microsecondsSinceEpoch;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => [
          {
            'volume': folder.volume,
            'path': folder.path,
            'count': 2,
            'assetDates': [
              {
                'id': '11',
                'title': 'IMG_20190101_000000.jpg',
                'createdSeconds': 0,
                'modifiedSeconds': modified ~/ 1000000,
              },
              {
                'id': '12',
                'title': 'other.jpg',
                'createdSeconds': 0,
                'modifiedSeconds': fallback ~/ 1000000,
              },
            ],
          },
        ],
      );
      final result = (await DeviceFolderService(
        client: client,
        indexedCreationTimes: (_) async => throw StateError('index opening'),
      ).list()).single;
      expect(result.coverID, '12');
      expect(result.newestPhotoTime, phoneWallClock(fallback));
    },
  );

  test(
    'initial folder page hydrates only its limit and shares date metadata',
    () async {
      const photos = MethodChannel('com.fluttercandies/photo_manager');
      final batches = <int>[];
      var dateReads = 0;
      final epoch = DateTime.utc(2020).millisecondsSinceEpoch ~/ 1000;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'localMedia.folderAssetDates');
        dateReads++;
        return [
          for (var i = 1; i <= 305; i++)
            {
              'id': '$i',
              'title': '$i.jpg',
              'createdSeconds': epoch + i,
              'modifiedSeconds': epoch + i,
            },
        ];
      });
      messenger.setMockMethodCallHandler(photos, (call) async {
        expect(call.method, 'getAssetsByRange');
        final where = call.arguments['option']['child']['where'] as String;
        final ids = where.split('(').last.split(')').first.split(',');
        batches.add(ids.length);
        expect(call.arguments['end'], ids.length);
        return {
          'data': [
            for (final id in ids.reversed)
              {
                'id': id,
                'type': 1,
                'width': 100,
                'height': 100,
                'title': '$id.jpg',
                'createDt': epoch + int.parse(id),
                'modifiedDt': epoch + int.parse(id),
              },
          ],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(photos, null));
      final service = DeviceFolderService(
        client: client,
        indexedCreationTimes: (_) async => {},
        observeMedia: true,
      );
      final newest = await service.loadFiles(
        0,
        9000000000000000,
        folder: folder,
        limit: 5,
      );
      expect(newest.files.map((f) => f.localID), [
        '305',
        '304',
        '303',
        '302',
        '301',
      ]);
      expect(newest.hasMore, isTrue);
      expect(batches, [5]);
      Bus.instance.fire(
        LocalPhotosUpdatedEvent.metadata(files, changedDateIDs: {'11'}),
      );
      await Future<void>.delayed(Duration.zero);
      final oldest = await service.loadFiles(
        0,
        (epoch + 3) * 1000000,
        folder: folder,
        limit: 5,
        asc: true,
      );
      expect(oldest.files.map((f) => f.localID), ['1', '2', '3']);
      expect(oldest.hasMore, isFalse);
      expect(batches, [5, 3]);
      final all = await service.loadFiles(0, 9000000000000000, folder: folder);
      expect(all.files.length, 305);
      expect(batches, [5, 3, 256, 49]);
      expect(dateReads, 1);
    },
  );

  test(
    'same-named folders on different paths or volumes have distinct identities',
    () {
      expect(folder.name, 'Trips');
      expect(
        folder.id,
        isNot(
          const MediaFolder(volume: 'external_primary', path: 'DCIM/Trips/').id,
        ),
      );
      expect(
        folder.id,
        isNot(const MediaFolder(volume: 'sdcard', path: 'Pictures/Trips/').id),
      );
    },
  );
  test(
    'cancelled move does not refresh the index or count selected items as complete',
    () async {
      var refreshed = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'localMedia.folderTransfer');
        expect(call.arguments['copy'], false);
        return {
          'cancelled': true,
          'transferred': {},
          'failed': {},
          'skipped': [],
        };
      });
      final service = DeviceFolderService(
        client: client,
        onChanged: () async => refreshed = true,
      );
      final result = await service.transfer(selection, folder, copy: false);
      expect(result.cancelled, isTrue);
      expect(result.completedIDs, isEmpty);
      expect(refreshed, isFalse);
    },
  );
  test(
    'partial copy preserves per-file failure and original/destination identities',
    () async {
      var refreshes = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments['localIDs'], ['11', '12']);
        expect(call.arguments['identities'], selection);
        expect(call.arguments['volume'], 'external_primary');
        expect(call.arguments['path'], 'Pictures/Trips/');
        expect(call.arguments['copy'], true);
        return {
          'cancelled': false,
          'transferred': {'11': '21'},
          'failed': {'12': 'Storage full'},
          'skipped': [],
        };
      });
      final service = DeviceFolderService(
        client: client,
        onChanged: () async {
          refreshes++;
          throw StateError('index temporarily unavailable');
        },
      );
      final result = await service.transfer(selection, folder, copy: true);
      expect(result.transferred, {'11': '21'});
      expect(result.completedIDs, {'11'});
      expect(result.failed.keys, ['12']);
      expect(refreshes, 1);
    },
  );
  test(
    'an already-in-folder move is complete without triggering a rescan',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'cancelled': false,
          'transferred': {},
          'failed': {},
          'skipped': ['11', '12'],
        },
      );
      final result = await DeviceFolderService(
        client: client,
        onChanged: () async => fail('Unexpected rescan'),
      ).transfer(selection, folder, copy: false);
      expect(result.completedIDs, {'11', '12'});
    },
  );
  test(
    'missing platform result is a failure, never an empty successful transfer',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      await expectLater(
        client.transfer({'11': 'first'}, folder, copy: false),
        throwsFormatException,
      );
    },
  );
  test(
    'retained cross-volume copies refresh but do not count as moved',
    () async {
      var refreshes = 0;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'cancelled': false,
          'transferred': {},
          'failed': {'11': 'Deletion denied'},
          'skipped': [],
          'retainedCopies': {'11': '21'},
        },
      );
      final result = await DeviceFolderService(
        client: client,
        onChanged: () async {
          refreshes++;
        },
      ).transfer({'11': 'first'}, folder, copy: false);
      expect(result.completedIDs, isEmpty);
      expect(result.retainedCopies, {'11': '21'});
      expect(refreshes, 1);
    },
  );
  test(
    'metadata recovery failure does not misreport a finished move',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'localMedia.folderCompletedMoves') {
          throw PlatformException(code: 'unavailable');
        }
        return {
          'cancelled': false,
          'transferred': {'11': '21'},
          'failed': {},
          'skipped': [],
        };
      });
      final result = await DeviceFolderService(
        client: client,
        onChanged: () async {},
      ).transfer({'11': 'first'}, folder, copy: false);
      expect(result.transferred, {'11': '21'});
      expect(result.failed, isEmpty);
    },
  );
  test('folder cancellation does not refresh; partial changes do', () async {
    var refreshes = 0;
    var cancelled = true;
    final moved = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'localMedia.folderCompletedMoves') return [];
      expect(call.method, 'localMedia.folderMutate');
      expect(call.arguments, {'token': 'preview-token'});
      return {
        'cancelled': cancelled,
        'completed': false,
        'affectedIDs': moved,
        'failed': cancelled ? {} : {'12': 'File changed'},
        'directoryRemoved': false,
        'message': 'Original folder remains',
      };
    });
    final service = DeviceFolderService(
      client: client,
      onChanged: () async {
        refreshes++;
      },
    );
    const preview = FolderMutationPreview(
      token: 'preview-token',
      count: 2,
      nestedFolders: 1,
      action: 'rename',
    );
    final denied = await service.mutate(preview);
    expect(denied.cancelled, isTrue);
    expect(refreshes, 0);
    cancelled = false;
    final retainedCopy = await service.mutate(preview);
    expect(retainedCopy.affectedIDs, isEmpty);
    expect(refreshes, 1);
    final key = files.first.cacheKey();
    FileLruCache.put(key, File('/Pictures/Trips/photo.jpg'));
    moved.add('11');
    final partial = await service.mutate(preview);
    expect(partial.completed, isFalse);
    expect(partial.affectedIDs, ['11']);
    expect(FileLruCache.get(key), isNull);
    expect(refreshes, 2);
  });
  test('empty-folder removal still refreshes folder lists', () async {
    var refreshes = 0;
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'cancelled': false,
        'completed': true,
        'affectedIDs': [],
        'failed': {},
        'directoryRemoved': true,
        'message': '',
      },
    );
    final service = DeviceFolderService(
      client: client,
      onChanged: () async {
        refreshes++;
      },
    );
    await service.mutate(
      const FolderMutationPreview(
        token: 'empty',
        count: 0,
        nestedFolders: 0,
        action: 'trash',
      ),
    );
    expect(refreshes, 1);
  });
  test(
    'missing folder-mutation result cannot be treated as completion',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      await expectLater(
        client.mutate(
          const FolderMutationPreview(
            token: 'x',
            count: 1,
            nestedFolders: 0,
            action: 'trash',
          ),
        ),
        throwsFormatException,
      );
    },
  );
}
