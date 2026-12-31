import "dart:async";
import "dart:io";

import "package:ente_components/ente_components.dart" show EntePopupMenuButton;
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:image/image.dart" as img;
import "package:photos/core/cache/image_cache.dart";
import "package:photos/core/cache/thumbnail_in_memory_cache.dart";
import "package:photos/core/constants.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/viewer/album_slideshow/album_slideshow_page.dart";
import "package:photos/ui/viewer/file/detail_page.dart";
import "package:photos/ui/viewer/file/details_sheet_pager.dart";
import "package:photos/ui/viewer/file/image_zoom/image_zoom_viewer.dart";
import "package:photos/ui/viewer/file/image_zoom/viewer_jpeg_image.dart";
import "package:photos/ui/viewer/file/video_widget.dart";
import "package:photos/ui/viewer/file/video_widget_media_kit.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const viewport = Size(320, 500);
  final files = <EnteFile>[];
  final previews = <ViewerJpegImage>[];
  final thumbnail = img.encodeJpg(img.Image(width: 32, height: 21));

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.init(await SharedPreferences.getInstance());
  });

  setUp(() {
    files.clear();
    previews.clear();
    final directory = Directory.systemTemp.createTempSync("viewer-jpegs-");
    final bytes = img.encodeJpg(img.Image(width: 960, height: 640));
    for (var id = 0; id < 4; id++) {
      final photo = EnteFile()
        ..localID = "photo-$id"
        ..modificationTime = id
        ..title = "photo-$id.jpg"
        ..fileType = FileType.image;
      final file = File("${directory.path}/${photo.title}")
        ..writeAsBytesSync(bytes);
      FileLruCache.put(photo.cacheKey(), file);
      ThumbnailInMemoryLruCache.put(photo, thumbnail, thumbnailSmallSize);
      ThumbnailInMemoryLruCache.put(photo, thumbnail, thumbnailLargeSize);
      files.add(photo);
      previews.add(
        ViewerJpegImage.fit(file, viewport, cacheKey: photo.cacheKey()),
      );
    }
    addTearDown(() {
      FileLruCache.clearAll();
      ThumbnailInMemoryLruCache.clearAll();
      imageCache.clear();
      directory.deleteSync(recursive: true);
    });
  });

  Future<void> openPage(WidgetTester tester, Widget page) async {
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      "dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle",
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
    tester.view
      ..physicalSize = viewport
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: darkThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: page,
      ),
    );
  }

  DetailPage detailPage(List<EnteFile> items) => DetailPage(
    DetailPageConfiguration(
      items,
      1,
      "viewer-test",
      mode: DetailPageMode.selection,
      onSelectionRemoved: (_) {},
    ),
  );

  Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
    for (var frame = 0; frame < 100 && !ready(); frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(ready(), isTrue);
  }

  testWidgets("Guest View cannot lock a photo swiped to during verification", (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("plugins.flutter.io/local_auth"),
      (call) async => true,
    );
    addTearDown(() => localSettings.setOnGuestView(false));
    final gate = Completer<void>();
    var reads = 0;
    final identities = SelectionIdentities(
      read: (ids) async {
        if (++reads == 2) await gate.future;
        return {for (final id in ids) id: id};
      },
    );
    await openPage(
      tester,
      DetailPage(
        DetailPageConfiguration(
          files,
          0,
          "viewer",
          guestIdentities: identities,
        ),
      ),
    );
    await waitFor(tester, () => imageCache.statusForKey(previews[0]).keepAlive);
    final menu = tester.widget<EntePopupMenuButton<int>>(
      find.byType(EntePopupMenuButton<int>),
    );
    final request = menu.onSelected(6);
    await tester.pump();
    expect(reads, 2);
    final pages = find.byType(PageView);
    await tester.drag(pages, const Offset(-250, 0));
    gate.complete();
    await request;
    await tester.pumpAndSettle();
    expect(tester.widget<PageView>(pages).controller!.page, 1);
    expect(localSettings.isOnGuestView(), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets("Guest View can swipe past a zoomed photo replaced on resume", (
    tester,
  ) async {
    final tokens = {for (final file in files) file.localID!: file.localID!};
    final selection = SelectedFiles(
      identities: SelectionIdentities(
        read: (ids) async => {for (final id in ids) id: tokens[id]!},
      ),
    )..selectAll(files.toSet());
    final guest = selection.identities!.copy();
    await guest.verify(files);
    selection.clearAll(fireEvent: false);
    await localSettings.setOnGuestView(true);
    addTearDown(() => localSettings.setOnGuestView(false));
    await openPage(
      tester,
      DetailPage(
        DetailPageConfiguration(files, 0, "guest_view", guestIdentities: guest),
      ),
    );
    await waitFor(tester, () => imageCache.statusForKey(previews[0]).keepAlive);
    expect(imageCache.statusForKey(previews[1]).untracked, isTrue);

    final viewer = find.byType(ImageZoomViewer);
    await tester.tap(viewer);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tap(viewer);
    await tester.pumpAndSettle();
    expect(tester.widget<ImageZoomViewer>(viewer).controller!.isZoomed, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tokens[files.first.localID!] = "replacement";
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    expect(viewer, findsNothing);

    tokens[files[1].localID!] = "different";
    final pages = find.byType(PageView);
    await tester.drag(pages, const Offset(-250, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<PageView>(pages).controller!.page, 1);
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    expect(imageCache.statusForKey(previews[1]).untracked, isTrue);
    expect(localSettings.isOnGuestView(), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets("a copy saved after leaving Guest View can be edited again", (
    tester,
  ) async {
    final originals = files.skip(1).toList();
    final guest = SelectionIdentities(
      read: (ids) async => {for (final id in ids) id: id},
    )..add(originals);
    final config = DetailPageConfiguration(
      originals,
      0,
      "guest_view",
      guestIdentities: guest,
    );
    // After authentication the editor opens the copy at the original index.
    await localSettings.setOnGuestView(false);
    await openPage(tester, DetailPage(config.copyWith(files: files)));
    final pager = tester.widget<DetailsSheetPager>(
      find.byType(DetailsSheetPager),
    );
    expect(await pager.identities!.canView(files.first), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets("swiping between JPEGs reuses their fitted previews", (
    tester,
  ) async {
    await openPage(tester, detailPage(files));
    final viewer = find.byType(ImageZoomViewer).hitTestable();
    ImageZoomViewer visible() => tester.widget<ImageZoomViewer>(viewer);
    await waitFor(
      tester,
      () => previews
          .take(3)
          .every((preview) => imageCache.statusForKey(preview).keepAlive),
    );
    expect(visible().imageProvider, previews[1]);
    expect(imageCache.statusForKey(previews.last).untracked, isTrue);
    expect(
      previews.every(
        (preview) => imageCache
            .statusForKey(ViewerFileImage(preview.file, preview.cacheKey))
            .untracked,
      ),
      isTrue,
    );
    for (final index in [2, 1]) {
      await tester.drag(viewer, Offset(index == 2 ? -250 : 250, 0));
      await tester.pumpAndSettle();
      await waitFor(tester, () => visible().imageProvider == previews[index]);
      if (index == 2) {
        await waitFor(
          tester,
          () => imageCache.statusForKey(previews.last).keepAlive,
        );
        final center = tester.getCenter(viewer);
        final detail = ViewerFileImage(
          previews[index].file,
          previews[index].cacheKey,
        );
        Future<void> pinch({required bool returnToFit}) async {
          final left = await tester.startGesture(center - const Offset(40, 0));
          final right = await tester.startGesture(center + const Offset(40, 0));
          await tester.pump();
          await left.moveTo(center - const Offset(80, 0));
          await right.moveTo(center + const Offset(80, 0));
          await tester.pump(const Duration(milliseconds: 60));
          expect(visible().controller!.transform.scale, closeTo(2.0, 0.01));
          expect(imageCache.statusForKey(detail).untracked, isTrue);
          if (returnToFit) {
            await left.moveTo(center - const Offset(40, 0));
            await right.moveTo(center + const Offset(40, 0));
          }
          await left.up();
          await right.up();
        }

        await pinch(returnToFit: true);
        await tester.pumpAndSettle();
        expect(visible().controller!.isZoomed, isFalse);
        expect(imageCache.statusForKey(detail).untracked, isTrue);

        await pinch(returnToFit: false);
        await tester.pump();
        expect(imageCache.statusForKey(detail).untracked, isFalse);
        await waitFor(tester, () => visible().imageProvider == detail);
        expect(visible().controller!.transform.scale, closeTo(2.0, 0.01));
        await visible().controller!.reset(animated: false);
        await waitFor(tester, () => visible().imageProvider == previews[index]);
      }
    }
    const landscape = Size(500, 320);
    tester.view.physicalSize = landscape;
    await tester.pump();
    await waitFor(
      tester,
      () => previews
          .take(3)
          .every(
            (preview) => imageCache
                .statusForKey(
                  ViewerJpegImage.fit(
                    preview.file,
                    landscape,
                    cacheKey: preview.cacheKey,
                  ),
                )
                .keepAlive,
          ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("a steady pinch sharpens the open JPEG before release", (
    tester,
  ) async {
    await openPage(tester, detailPage(files));
    final viewer = find.byType(ImageZoomViewer).hitTestable();
    ImageZoomViewer visible() => tester.widget<ImageZoomViewer>(viewer);
    await waitFor(tester, () => visible().imageProvider == previews[1]);
    final detail = ViewerFileImage(previews[1].file, previews[1].cacheKey);
    final center = tester.getCenter(viewer);
    final left = await tester.startGesture(center - const Offset(40, 0));
    final right = await tester.startGesture(center + const Offset(40, 0));
    for (var step = 0; step < 10; step++) {
      await right.moveBy(const Offset(8, 0));
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(imageCache.statusForKey(detail).untracked, isTrue);
    await tester.pump(const Duration(milliseconds: 120));
    await right.moveBy(const Offset(1, 1));
    await left.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(imageCache.statusForKey(detail).untracked, isFalse);
    await waitFor(tester, () => visible().imageProvider == detail);
    await right.up();
    await tester.pumpAndSettle();
    expect(visible().controller!.isZoomed, isTrue);
    expect(visible().imageProvider, detail);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets("missing video lets Memories advance after local fallback", (
    tester,
  ) async {
    final video = EnteFile()
      ..generatedID = 1
      ..title = "missing.mp4"
      ..fileType = FileType.video;
    ThumbnailInMemoryLruCache.put(video, thumbnail, thumbnailSmallSize);
    final durations = <int>[];
    await openPage(
      tester,
      VideoWidget(
        video,
        tagPrefix: "memory",
        isGuestView: true,
        isActive: true,
        isFromMemories: true,
        onFinalFileLoad: ({required memoryDuration}) =>
            durations.add(memoryDuration),
      ),
    );
    await tester.pumpAndSettle();
    expect(durations, [1]);
    final player = find.byType(VideoWidgetMediaKit);
    expect(tester.widget<VideoWidgetMediaKit>(player).isGuestView, isTrue);
    final drag = find
        .descendant(of: player, matching: find.byType(GestureDetector))
        .first;
    expect(tester.widget<GestureDetector>(drag).onVerticalDragUpdate, isNull);
    expect(find.text("This video is unavailable."), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets("JPEG neighbors warm when a video page settles", (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    // Keep the video's disk cache pending while the JPEGs load.
    final cacheDirectory = Completer<String>();
    messenger.setMockMethodCallHandler(
      const MethodChannel("plugins.flutter.io/path_provider"),
      (_) => cacheDirectory.future,
    );

    EnteFile video(int id) {
      final file = EnteFile()
        ..generatedID = id
        ..title = "video-$id.mp4"
        ..fileType = FileType.video;
      ThumbnailInMemoryLruCache.put(file, thumbnail, thumbnailSmallSize);
      return file;
    }

    await openPage(
      tester,
      detailPage([files.first, video(1), video(2), files.last]),
    );
    await waitFor(
      tester,
      () => imageCache.statusForKey(previews.first).keepAlive,
    );
    expect(imageCache.statusForKey(previews.last).untracked, isTrue);

    final pageView = find.byType(PageView);
    final controller = tester.widget<PageView>(pageView).controller!;
    final drag = await tester.startGesture(tester.getCenter(pageView));
    await drag.moveBy(const Offset(-30, 0));
    await drag.moveBy(const Offset(-190, 0));
    await tester.pump(const Duration(milliseconds: 30));
    expect(controller.page!.round(), 2);
    expect(imageCache.statusForKey(previews.last).untracked, isTrue);
    await drag.up();
    await waitFor(
      tester,
      () => imageCache.statusForKey(previews.last).keepAlive,
    );
    expect(controller.position.isScrollingNotifier.value, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("album slideshow decodes each JPEG only when displayed", (
    tester,
  ) async {
    await openPage(tester, AlbumSlideshowPage(files: files, title: "Album"));

    Future<void> expectCurrent(int index) async {
      await waitFor(
        tester,
        () => tester
            .widgetList<ImageZoomViewer>(find.byType(ImageZoomViewer))
            .any((viewer) => viewer.imageProvider == previews[index]),
      );
      expect(imageCache.statusForKey(previews[index + 1]).untracked, isTrue);
    }

    await expectCurrent(0);
    await tester.pump(
      Duration(seconds: localSettings.albumSlideshowDurationSeconds),
    );
    await expectCurrent(1);
    await tester.tapAt(const Offset(310, 250));
    await tester.pump();
    await expectCurrent(2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
