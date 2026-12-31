import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/cache/thumbnail_in_memory_cache.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/module/download/thumbnail.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.fluttercandies/photo_manager');
  const media = MethodChannel('io.ente.photos.platform/local_media');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final file = EnteFile()..localID = '1234';

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(media, null);
    ThumbnailInMemoryLruCache.clearAll();
  });

  test('an edit or replacement cannot inherit the previous thumbnail', () {
    final old = EnteFile()
      ..fileType = FileType.video
      ..localID = '1'
      ..generatedID = 7
      ..modificationTime = 10;
    ThumbnailInMemoryLruCache.put(old, Uint8List(1));
    for (final next in [
      EnteFile.from(old)..generatedID = 8,
      EnteFile.from(old)..modificationTime = 11,
      EnteFile.from(old)..mediaRevision = 12,
    ]) {
      expect(next.cacheKey(), isNot(old.cacheKey()));
      expect(ThumbnailInMemoryLruCache.get(next), isNull);
    }
  });

  testWidgets('a late request cannot repopulate a cleared cache', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      ThumbnailInMemoryLruCache.clearAll();
      return Uint8List.fromList([1]);
    });
    expect(await getThumbnailFromLocal(file), isNull);
    expect(ThumbnailInMemoryLruCache.get(file, 256), isNull);
  });

  testWidgets('same-timestamp edits use a new native thumbnail signature', (
    tester,
  ) async {
    final photo = EnteFile()
      ..localID = '1'
      ..fileType = FileType.image
      ..modificationTime = 10
      ..mediaRevision = 1;
    final signatures = <String>{};
    messenger.setMockMethodCallHandler(media, (call) async {
      expect(call.method, 'localMedia.thumbnail');
      expect(call.arguments['revision'], photo.mediaRevision);
      expect(call.arguments['cacheKey'], photo.cacheKey());
      signatures.add(call.arguments['cacheKey'] as String);
      return Uint8List.fromList([signatures.length]);
    });
    expect(await getThumbnailFromLocal(photo), [1]);
    photo.mediaRevision = 2;
    expect(await getThumbnailFromLocal(photo), [2]);
  });

  testWidgets('Android uses one call on a thumbnail miss and none on a hit', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return Uint8List.fromList([1, 2, 3]);
    });
    for (var i = 0; i < 2; i++) {
      expect(await getThumbnailFromLocal(file, size: 224, quality: 80), [
        1,
        2,
        3,
      ]);
    }
    expect(calls.single.method, 'getThumb');
    expect(calls.single.arguments['id'], file.localID);
    expect(calls.single.arguments['option']['width'], 224);
    expect(calls.single.arguments['option']['quality'], 80);
  });

  testWidgets(
    'only a missing asset is treated as absent on Android thumbnail failure',
    (tester) async {
      var exists = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'assetExists') return exists;
        throw PlatformException(code: '201');
      });
      await expectLater(
        getThumbnailFromLocal(file),
        throwsA(isA<PlatformException>()),
      );
      exists = false;
      expect(await getThumbnailFromLocal(file), isNull);
    },
  );
}
