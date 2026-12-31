import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LocalMediaMutationResult.fromMap', () {
    test('parses completed and cancelled payloads', () {
      final completed = LocalMediaMutationResult.fromMap({
        'status': 'completed',
        'affectedIDs': ['1', '2'],
        'missingIDs': ['3'],
      });
      expect(completed.isCompleted, isTrue);
      expect(completed.isCancelled, isFalse);
      expect(completed.affectedIDs, ['1', '2']);
      expect(completed.missingIDs, ['3']);

      final cancelled = LocalMediaMutationResult.fromMap({
        'status': 'cancelled',
        'affectedIDs': <String>[],
        'missingIDs': ['3'],
      });
      expect(cancelled.isCancelled, isTrue);
      expect(cancelled.isCompleted, isFalse);
      expect(cancelled.affectedIDs, isEmpty);
      expect(cancelled.missingIDs, ['3']);
    });

    test('rejects invalid payloads', () {
      final invalidPayloads = <Map<String, Object?>>[
        {'affectedIDs': <String>[], 'missingIDs': <String>[]},
        {
          'status': 'unknown',
          'affectedIDs': <String>[],
          'missingIDs': <String>[],
        },
        {'status': 'completed', 'affectedIDs': '1', 'missingIDs': <String>[]},
        {
          'status': 'completed',
          'affectedIDs': [1],
          'missingIDs': <String>[],
        },
        {'status': 'completed', 'affectedIDs': <String>[], 'missingIDs': null},
      ];

      for (final payload in invalidPayloads) {
        expect(
          () => LocalMediaMutationResult.fromMap(payload),
          throwsFormatException,
        );
      }
    });
  });

  group('LocalMediaClient', () {
    const channelName = 'test.ente.photos.platform/local_media';
    const channel = MethodChannel(channelName);

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'identity query returns only accessible assets without inventing tokens',
      () async {
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              return {'1': 'generation:external:version:17:1'};
            });
        final client = LocalMediaClient(
          methodChannel: channel,
          isAndroidOverride: true,
        );
        expect(await client.assetIdentities([]), isEmpty);
        expect(calls, isEmpty);
        expect(await client.assetIdentities(['1', '2']), {
          '1': 'generation:external:version:17:1',
        });
        expect(calls.single.method, 'localMedia.assetIdentities');
        expect(calls.single.arguments, {
          'localIDs': ['1', '2'],
        });
        await client.assetIdentities(['1'], forSelection: true);
        expect(calls.last.arguments['forSelection'], isTrue);
      },
    );

    test(
      'null or permission failure cannot masquerade as valid identity data',
      () async {
        final client = LocalMediaClient(
          methodChannel: channel,
          isAndroidOverride: true,
        );
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (_) async => null);
        await expectLater(client.assetIdentities(['1']), throwsFormatException);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              channel,
              (_) async => throw PlatformException(code: 'permission_denied'),
            );
        await expectLater(
          client.assetIdentities(['1']),
          throwsA(isA<PlatformException>()),
        );
      },
    );

    test('import reads identity and edit generation in one query', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.arguments['revisions'], isTrue);
            expect(call.arguments.containsKey('forSelection'), isFalse);
            return [
              {'1': 'generation:v:db:123:1'},
              {'1': 456},
            ];
          });
      final (identities, revisions) = await LocalMediaClient(
        methodChannel: channel,
      ).assetVersions(['1']);
      expect(identities['1'], 'generation:v:db:123:1');
      expect(revisions['1'], 456);
    });

    test('availability checks do not request content identities', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return {'2': 'available'};
          });
      final client = LocalMediaClient(
        methodChannel: channel,
        isAndroidOverride: true,
      );
      expect(await client.accessibleAssetIDs(['1', '2']), {'2'});
      expect(calls.single.arguments, {
        'localIDs': ['1', '2'],
        'includeIdentity': false,
      });
    });

    test('short-circuits empty input without invoking the channel', () async {
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls++;
            return null;
          });

      final client = LocalMediaClient(
        methodChannel: channel,
        isAndroidOverride: true,
      );

      final result = await client.deleteAssets(const []);
      expect(result.isCompleted, isTrue);
      expect(result.affectedIDs, isEmpty);
      expect(result.missingIDs, isEmpty);
      expect(calls, 0);
    });

    test(
      'forwards mutation methods and parses affected and missing IDs',
      () async {
        final recordedCalls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              recordedCalls.add(call);
              return {
                'status': 'completed',
                'affectedIDs': ['10'],
                'missingIDs': ['20'],
              };
            });

        final client = LocalMediaClient(
          methodChannel: channel,
          isAndroidOverride: true,
        );

        final deleteResult = await client.deleteAssets(['10', '20']);
        final trashResult = await client.moveToTrash(['10', '20']);
        final restoreResult = await client.restoreFromTrash(['10', '20']);

        expect(recordedCalls.map((call) => call.method), [
          'localMedia.deleteAssets',
          'localMedia.moveToTrash',
          'localMedia.restoreFromTrash',
        ]);
        for (final call in recordedCalls) {
          expect(call.arguments, {
            'localIDs': ['10', '20'],
          });
        }
        for (final result in [deleteResult, trashResult, restoreResult]) {
          expect(result.isCompleted, isTrue);
          expect(result.affectedIDs, ['10']);
          expect(result.missingIDs, ['20']);
        }
      },
    );

    test('translates local_media_unsupported to UnsupportedError', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'local_media_unsupported');
          });

      final client = LocalMediaClient(
        methodChannel: channel,
        isAndroidOverride: true,
      );

      expect(() => client.deleteAssets(['1']), throwsUnsupportedError);
    });

    test('throws UnsupportedError on non-Android platforms', () async {
      final client = LocalMediaClient(
        methodChannel: channel,
        isAndroidOverride: false,
      );

      expect(() => client.deleteAssets(['1']), throwsUnsupportedError);
      expect(() => client.moveToTrash(['1']), throwsUnsupportedError);
      expect(() => client.restoreFromTrash(['1']), throwsUnsupportedError);
    });
  });
}
