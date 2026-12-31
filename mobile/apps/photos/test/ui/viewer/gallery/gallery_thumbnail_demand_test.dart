import "dart:async";
import "dart:convert";

import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/cache/thumbnail_in_memory_cache.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/file_load_result.dart";
import "package:photos/service_locator.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/gallery/gallery.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    ServiceLocator.instance.init(preferences);
  });

  tearDownAll(() {
    ThumbnailInMemoryLruCache.clearAll();
  });

  testWidgets("pinching starts no new thumbnails in covered galleries", (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await localSettings.setGalleryLayoutType(GalleryLayoutType.grid);
    await localSettings.setPhotoGridSize(4);
    ThumbnailInMemoryLruCache.clearAll();
    final bytes = base64Decode(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQI12P4z8DwHwAFAAH/cpxSZwAAAABJRU5ErkJggg==",
    );
    final requestedIDs = <int>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.fluttercandies/photo_manager"),
      (call) async {
        expect(call.method, "getThumb");
        requestedIDs.add(int.parse(call.arguments["id"]));
        return bytes;
      },
    );

    final navigation = GlobalKey<NavigatorState>();
    final keys = List.generate(3, (_) => GlobalKey<GalleryState>());
    final files = List.generate(
      3,
      (gallery) => List.generate(
        200,
        (index) => EnteFile()
          ..generatedID = gallery * 1000 + index + 1
          ..localID = (gallery * 1000 + index + 1).toString()
          ..creationTime = DateTime(2026, 10, 1).microsecondsSinceEpoch
          ..fileType = FileType.image
          ..title = "photo-$gallery-$index.jpg",
      ),
    );
    Widget galleryPage(int index) => GalleryBoundariesProvider(
      child: GalleryFilesState(
        child: Gallery(
          key: keys[index],
          asyncLoader: (start, end, {limit, asc}) async =>
              FileLoadResult(files[index], false),
          tagPrefix: "thumbnails_$index",
          enableFileGrouping: false,
          showSelectAll: false,
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigation,
        theme: lightThemeData.copyWith(platform: TargetPlatform.iOS),
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: galleryPage(0),
      ),
    );
    await _waitForMountedThumbnails(tester, requestedIDs);
    for (var index = 1; index < keys.length; index++) {
      unawaited(
        navigation.currentState!.push<void>(
          MaterialPageRoute(builder: (_) => galleryPage(index)),
        ),
      );
      await _waitForMountedThumbnails(tester, requestedIDs);
    }

    List<int> requestCounts() => List.generate(
      keys.length,
      (gallery) => requestedIDs.where((id) => id ~/ 1000 == gallery).length,
    );
    final before = requestCounts();
    expect(before, everyElement(greaterThan(0)));

    final first = await tester.startGesture(const Offset(115, 400), pointer: 1);
    final second = await tester.startGesture(
      const Offset(275, 400),
      pointer: 2,
    );
    await tester.pump();
    await first.moveTo(const Offset(155, 400));
    await second.moveTo(const Offset(235, 400));
    await tester.pump();
    await first.up();
    await second.up();
    await _waitForMountedThumbnails(tester, requestedIDs);

    expect(keys.last.currentState!.galleryGroups!.crossAxisCount, 6);
    expect(requestCounts().last, greaterThan(before.last));
    expect(requestCounts().take(2), orderedEquals(before.take(2)));
    await tester.pump(const Duration(seconds: 5));
    await _waitForMountedThumbnails(tester, requestedIDs);
    expect(requestCounts().take(2), orderedEquals(before.take(2)));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}

Future<void> _waitForMountedThumbnails(
  WidgetTester tester,
  List<int> requestedIDs,
) async {
  await tester.pumpAndSettle();
  final ids = tester
      .widgetList<ThumbnailWidget>(
        find.byType(ThumbnailWidget, skipOffstage: false),
      )
      .map((widget) => int.parse(widget.file.localID!))
      .toSet();
  expect(ids, isNotEmpty);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pumpAndSettle();
  expect(requestedIDs.toSet(), containsAll(ids));
}
