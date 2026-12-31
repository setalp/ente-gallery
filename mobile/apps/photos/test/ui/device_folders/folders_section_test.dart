import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_easyloading/flutter_easyloading.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photos/core/cache/thumbnail_in_memory_cache.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/ente_theme_data.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/device_collection.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/models/gallery_type.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/search_service.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/ui/collections/device/device_folder_list_item.dart';
import 'package:photos/ui/collections/device/device_folder_row_item.dart';
import 'package:photos/ui/collections/device/device_folders_vertical_grid_view.dart';
import 'package:photos/ui/device_folders/folder_actions.dart';
import 'package:photos/ui/device_folders/folders_section.dart';
import 'package:photos/ui/favorites/favorites_section.dart';
import 'package:photos/ui/tabs/albums_tab.dart';
import 'package:photos/ui/viewer/file/no_thumbnail_widget.dart';
import 'package:photos/ui/viewer/file/thumbnail_widget.dart';
import 'package:photos/ui/viewer/gallery/component/album_cover_app_bar.dart';
import 'package:photos/ui/viewer/gallery/gallery_app_bar_widget.dart';
import 'package:photos/utils/device_info.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('io.ente.photos.platform/local_media');
  const photosChannel = MethodChannel('com.fluttercandies/photo_manager');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUpAll(() async {
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _UnavailableIndexPaths();
    addTearDown(() => PathProviderPlatform.instance = paths);
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.localSettings = LocalSettings(
      await SharedPreferences.getInstance(),
    );
    final fonts = FontLoader('packages/ente_components/Inter');
    for (final name in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(
        rootBundle.load('packages/ente_components/fonts/Inter-$name.ttf'),
      );
    }
    await fonts.load();
  });
  setUp(() {
    final bytes = File('assets/memories.jpg').readAsBytesSync();
    for (final id in ['1', '2', '3']) {
      ThumbnailInMemoryLruCache.put(
        EnteFile()
          ..localID = id
          ..modificationTime = 1700000000000000,
        bytes,
        thumbnailSmallSize,
      );
    }
    messenger.setMockMethodCallHandler(photosChannel, (call) async {
      if (call.method != 'fetchEntityProperties') return null;
      final id = (call.arguments as Map)['id'] as String;
      return {
        'id': id,
        'type': 1,
        'width': 1200,
        'height': 800,
        'title': '$id.jpg',
        'createDt': 1700000000,
        'modifiedDt': 1700000000,
      };
    });
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => [
        {
          'volume': 'external_primary',
          'path': 'DCIM/Camera/',
          'count': 124,
          'coverID': '1',
        },
        {
          'volume': 'external_primary',
          'path': 'Pictures/Holiday/',
          'count': 48,
          'coverID': '2',
        },
        {
          'volume': 'sdcard',
          'path': 'Pictures/Holiday/',
          'count': 96,
          'coverID': '3',
        },
        {
          'volume': 'external_primary',
          'path': 'Pictures/EnteGallery/New folder/',
          'count': 0,
        },
      ],
    );
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(photosChannel, null);
    ThumbnailInMemoryLruCache.clearAll();
  });

  testWidgets('cover keeps edits during lookup and retries on refresh', (
    tester,
  ) async {
    final edited = EnteFile()
      ..localID = '1'
      ..fileType = FileType.image
      ..mediaRevision = 2;
    void refresh() => Bus.instance.fire(
      LocalPhotosUpdatedEvent([edited], source: 'loadedPhoto'),
    );
    messenger.setMockMethodCallHandler(photosChannel, (call) async {
      if (call.method == 'fetchEntityProperties') refresh();
      return null;
    });
    var attempts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'localMedia.thumbnail');
      expect(call.arguments['revision'], 2);
      return ++attempts == 1
          ? null
          : File('assets/memories.jpg').readAsBytesSync();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        home: const FolderCover('Camera', '1'),
      ),
    );
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(find.byType(Image), findsNothing);
    refresh();
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.byType(Image), findsOneWidget);
  });

  test(
    'folder search keeps the physical path and volume, including empty folders',
    () async {
      final previous = supportsDeviceFolders;
      supportsDeviceFolders = true;
      final service = SearchService.instance;
      addTearDown(() {
        supportsDeviceFolders = previous;
        service.invalidateFileCaches();
      });
      final results = await service.getDeviceCollectionSearchResults('HOLIDAY');
      expect(
        results.map((result) => result.deviceCollection.folder!.volume),
        unorderedEquals(['external_primary', 'sdcard']),
      );
      expect(results.map((result) => result.heroTag()).toSet(), hasLength(2));
      final empty = await service.getDeviceCollectionSearchResults(
        'EnteGallery/',
      );
      expect(
        empty.single.deviceCollection.folder!.path,
        'Pictures/EnteGallery/New folder/',
      );
      expect(empty.single.previewThumbnail(), isNull);
    },
  );

  testWidgets(
    'folder Play loads every page and selection hides folder actions',
    (tester) async {
      final selected = SelectedFiles();
      addTearDown(selected.dispose);
      (int, int, int?)? request;
      final header = GalleryAppBarWidget.sliverConfig(
        GalleryType.localFolder,
        "Sam's photos",
        selected,
        coverWidget: const SizedBox.expand(),
        folderLoader: (start, end, {limit, asc}) async {
          request = (start, end, limit);
          return FileLoadResult([], false);
        },
        actionsBuilder: ({required onCover, foregroundColor}) => [
          const Text('Add'),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData,
          builder: EasyLoading.init(),
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Scaffold(
            body: CustomScrollView(
              slivers: [Builder(builder: header.buildSliver)],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Add'), findsWidgets);
      selected.selectAll({EnteFile()..localID = '1'});
      await tester.pumpAndSettle();
      expect(find.text('Add'), findsNothing);
      expect(find.byType(AlbumCoverActionButton), findsNothing);
      selected.clearAll();
      await tester.pumpAndSettle();
      await tester.tap(find.byType(AlbumCoverActionButton));
      await tester.pumpAndSettle();
      expect(request, (galleryLoadStartTime, galleryLoadEndTime, null));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'folder import bursts debounce and coalesce an in-flight refresh',
    (tester) async {
      var loads = 0;
      final dateChange = LocalPhotosUpdatedEvent.metadata(
        [EnteFile()..localID = '1'],
        changedDateIDs: {'1'},
      );
      final pending = Completer<List<DeviceCollection>>();
      Future<void> showGrid(bool active) => tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                DeviceFolderVerticalGridSliver(
                  isActive: active,
                  searchQuery: '',
                  emptyStateSliver: const SliverToBoxAdapter(),
                  loadCollections: () {
                    loads++;
                    return loads == 1 ? pending.future : Future.value([]);
                  },
                ),
              ],
            ),
          ),
        ),
      );
      await showGrid(false);
      Bus.instance.fire(dateChange);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(loads, 0);
      await showGrid(true);
      for (var i = 0; i < 40; i++) {
        Bus.instance.fire(dateChange);
      }
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(loads, 1);
      pending.complete([]);
      await tester.pumpAndSettle();
      expect(loads, 2);
      Bus.instance.fire(LocalPhotosUpdatedEvent.metadata([]));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(loads, 2);
      for (var i = 0; i < 40; i++) {
        Bus.instance.fire(dateChange);
      }
      await tester.pump();
      expect(loads, 2);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(loads, 3);
      await showGrid(false);
      Bus.instance.fire(dateChange);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(loads, 3);
      await showGrid(true);
      await tester.pumpAndSettle();
      expect(loads, 4);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Newest and Last updated use different dates and reverse order', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => [
        {
          'volume': 'external_primary',
          'path': 'DCIM/Camera/',
          'count': 1,
          'modifiedAt': DateTime.utc(2025).microsecondsSinceEpoch,
          'assetDates': [
            {
              'id': '1',
              'title': 'recent.jpg',
              'createdSeconds':
                  DateTime.utc(2025).millisecondsSinceEpoch ~/ 1000,
              'modifiedSeconds':
                  DateTime.utc(2025).millisecondsSinceEpoch ~/ 1000,
            },
          ],
        },
        {
          'volume': 'external_primary',
          'path': 'Pictures/Holiday/',
          'count': 1,
          'modifiedAt': DateTime.utc(2026).microsecondsSinceEpoch,
          'assetDates': [
            {
              'id': '2',
              'title': 'old.jpg',
              'createdSeconds':
                  DateTime.utc(2020).millisecondsSinceEpoch ~/ 1000,
              'modifiedSeconds':
                  DateTime.utc(2026).millisecondsSinceEpoch ~/ 1000,
            },
          ],
        },
      ],
    );
    Future<List<String>> order(
      AlbumSortKey key,
      AlbumSortDirection direction,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                FoldersSection(
                  query: '',
                  sortKey: key,
                  sortDirection: direction,
                  viewType: AlbumViewType.list,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      return tester
          .widgetList<DeviceFolderListItem>(find.byType(DeviceFolderListItem))
          .map((tile) => tile.deviceCollection.name)
          .toList();
    }

    expect(
      await order(AlbumSortKey.newestPhoto, AlbumSortDirection.ascending),
      ['Camera', 'Holiday'],
    );
    expect(
      await order(AlbumSortKey.lastUpdated, AlbumSortDirection.ascending),
      ['Holiday', 'Camera'],
    );
    expect(
      await order(AlbumSortKey.lastUpdated, AlbumSortDirection.descending),
      ['Camera', 'Holiday'],
    );
    unawaited(selectDeviceFolder(tester.element(find.byType(FoldersSection))));
    await tester.pumpAndSettle();
    final pickerCovers = find.descendant(
      of: find.byType(BottomSheetComponent),
      matching: find.byType(FolderCover),
    );
    expect(
      tester
          .widgetList<FolderCover>(pickerCovers)
          .map((cover) => cover.coverID),
      ['1', '2'],
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'folder creation and Trash share the toolbar without a second heading',
    (tester) async {
      final previous = supportsDeviceFolders;
      supportsDeviceFolders = true;
      addTearDown(() => supportsDeviceFolders = previous);
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: const Scaffold(body: AlbumsTab()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Folders'), findsOneWidget);
      expect(find.text('Device'), findsNothing);
      expect(
        tester.getCenter(find.byTooltip('Create folder')).dy,
        tester.getCenter(find.byTooltip('Trash')).dy,
      );
      await tester.tap(find.byTooltip('Create folder'));
      await tester.pumpAndSettle();
      expect(find.text('Create folder'), findsOneWidget);
      expect(find.byType(EditableText), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  for (final dark in [false, true]) {
    for (final view in AlbumViewType.values) {
      testWidgets(
        'uses original folder tiles: ${view.name}, dark=$dark, large text',
        (tester) async {
          tester.view.physicalSize = const Size(400, 850);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final key = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              theme: dark ? darkThemeData : lightThemeData,
              localizationsDelegates:
                  StringsLocalizations.localizationsDelegates,
              supportedLocales: StringsLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(1.7)),
                child: RepaintBoundary(key: key, child: child),
              ),
              home: Scaffold(
                body: CustomScrollView(
                  slivers: [
                    FoldersSection(
                      query: '',
                      sortKey: AlbumSortKey.albumName,
                      sortDirection: AlbumSortDirection.ascending,
                      viewType: view,
                      leadingItemBuilder: FavoritesTile.new,
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          // Exercise the real album/folder thumbnail renderer with local covers.
          final thumbnails = tester.widgetList<ThumbnailWidget>(
            find.byType(ThumbnailWidget),
          );
          expect(
            thumbnails.map((thumbnail) => thumbnail.file.localID),
            unorderedEquals(['1', '2', '3']),
          );
          final images = tester.widgetList<Image>(find.byType(Image)).toList();
          expect(images, hasLength(3));
          final context = tester.element(find.byType(Navigator));
          await tester.runAsync(
            () => Future.wait(
              images.map((image) => precacheImage(image.image, context)),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester
                .widgetList<RawImage>(find.byType(RawImage))
                .where((image) => image.image != null),
            hasLength(3),
          );
          expect(
            find.byType(
              view == AlbumViewType.grid
                  ? DeviceFolderRowItem
                  : DeviceFolderListItem,
            ),
            findsNWidgets(5),
          );
          expect(find.text('Device'), findsNothing);
          expect(find.textContaining('DCIM/'), findsNothing);
          expect(find.textContaining('Pictures/'), findsNothing);
          expect(find.text('Favorites'), findsOneWidget);
          expect(find.byType(ListTile), findsNothing);
          expect(find.byType(NoThumbnailWidget), findsNWidgets(2));
          expect(find.byType(IconButtonComponent), findsNothing);
          expect(tester.takeException(), isNull);
          if (const bool.fromEnvironment('GALLERY_UI_PREVIEWS')) {
            await tester.runAsync(() async {
              final image =
                  await (key.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary)
                      .toImage();
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!;
              final dir = Directory('build/ui-previews');
              await dir.create(recursive: true);
              await File(
                '${dir.path}/folders-${view.name}-${dark ? 'dark' : 'light'}.png',
              ).writeAsBytes(bytes.buffer.asUint8List());
              image.dispose();
            });
          }
          // An edit can change the thumbnail while the cover ID stays the same.
          final cover = thumbnails.first.file;
          final edited = EnteFile.from(cover)..mediaRevision = 2;
          final bytes = File('assets/ducky_ml.png').readAsBytesSync();
          ThumbnailInMemoryLruCache.put(edited, bytes, thumbnailSmallSize);
          Bus.instance.fire(
            LocalPhotosUpdatedEvent([edited], source: 'loadedPhoto'),
          );
          await tester.pumpAndSettle();
          final updated = tester.widgetList<Image>(find.byType(Image));
          expect(updated.first.image, isNot(images.first.image));
          expect(updated.last.image, same(images.last.image));
          Bus.instance.fire(LocalPhotosUpdatedEvent.metadata([cover]));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<ThumbnailWidget>(find.byType(ThumbnailWidget).first)
                .file,
            same(edited),
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        },
      );
    }
  }
}

class _UnavailableIndexPaths extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async =>
      throw StateError('Index is not open; use MediaStore date fallbacks');
}
