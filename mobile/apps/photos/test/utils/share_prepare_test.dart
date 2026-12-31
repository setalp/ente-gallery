import "dart:io";

import "package:ente_lock_screen/ui/app_lock.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/cache/image_cache.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/service_locator.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/utils/share_prepare.dart";
import "package:photos/utils/share_util.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.localSettings = LocalSettings(
      await SharedPreferences.getInstance(),
    );
  });

  testWidgets("partial sharing rechecks only ready files after confirmation", (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await localSettings.setShareModeDefault(ShareMode.original);
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: const Scaffold(),
      ),
    );
    final sent = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("dev.fluttercommunity.plus/share"),
      (call) async {
        sent.add(call.arguments["paths"]);
        return "shared";
      },
    );
    final media = {"a": "first", "b": "second", "c": "third"};
    final files = [
      for (final id in media.keys)
        _LocalFile(_Original(id))
          ..localID = id
          ..fileType = FileType.image,
    ];
    final identities = SelectionIdentities(
      read: (ids) async => {
        for (final id in ids)
          if (media.containsKey(id)) id: media[id]!,
      },
    )..add(files);
    media.remove("b");
    final result = share(
      tester.element(find.byType(Scaffold)),
      files,
      identities: identities,
    );
    await tester.pumpAndSettle();
    // MediaStore reuses a remaining ID while confirmation is visible.
    media["a"] = "replacement";
    await tester.tap(find.text("Share 2 items"));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    await tester.tap(find.text("Share 1 item"));
    await tester.pumpAndSettle();
    await result;
    expect(sent, [
      ["c"],
    ]);
  });

  testWidgets("a delayed share cannot open over App Lock", (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      AppLock(
        enabled: false,
        lockScreen: const Text("Locked"),
        builder: (_) => const MaterialApp(home: Text("Memory")),
        savedThemeMode: ThemeMode.system,
        supportedLocales: null,
        localizationsDelegates: const [],
        localeListResolutionCallback: null,
      ),
    );
    final context = tester.element(find.text("Memory"));
    expect(canShareAttachment(context), isTrue);
    AppLock.of(context)!.showLockScreen().ignore();
    await tester.pumpAndSettle();
    expect(context.mounted, isTrue);
    expect(canShareAttachment(context), isFalse);
  });

  testWidgets("same-name originals keep distinct bytes in the share cache", (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final root = Directory.systemTemp.createTempSync();
    addTearDown(() => root.deleteSync(recursive: true));
    addTearDown(FileLruCache.clearAll);
    final batch = Directory("${root.path}/share")..createSync();
    final files = <EnteFile>[];
    for (final path in ["a/IMG.jpg", "a/IMG (2).jpg", "b/IMG.jpg"]) {
      final original = File("${root.path}/$path")
        ..createSync(recursive: true)
        ..writeAsStringSync(path);
      final file = _LocalFile(original)
        ..localID = path
        ..fileType = FileType.image;
      // A rename left a different file at the old path.
      FileLruCache.put(file.cacheKey(), File("${root.path}/a/IMG.jpg"));
      files.add(file);
    }
    final paths = await tester.runAsync(
      () => prepareShareFiles(
        context,
        files,
        mode: ShareMode.original,
        batchDir: batch,
      ),
    );
    expect(paths![files.last], "${batch.path}/IMG (3).jpg");
    expect(batch.listSync(), hasLength(1));
    expect(
      paths.values.map((path) => File(path).readAsStringSync()),
      files.map((file) => file.localID),
    );
  });

  testWidgets("unsupported and failed files never fall back to originals", (
    tester,
  ) async {
    EntePhotosRust.initMock(api: _ShareApi());
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final files = [
      for (final name in ["ok", "failed", "unsupported"])
        _LocalFile(_Original(name))
          ..localID = name
          ..fileType = name == "unsupported" ? FileType.other : FileType.image,
    ];
    final paths = await prepareShareFiles(
      context,
      files,
      mode: ShareMode.withoutMetadata,
      batchDir: Directory("copies"),
    );
    expect(paths, {files.first: "copies/Photo 1.jpg"});
    if (!context.mounted) fail("Sharing dismissed the page");
    final originals = await prepareShareFiles(
      context,
      files,
      mode: ShareMode.original,
      batchDir: null,
    );
    expect(originals?.values, ["ok", "failed", "unsupported"]);
  });
}

class _LocalFile extends EnteFile {
  _LocalFile(this.file);
  final File file;

  @override
  Future<AssetEntity?> get getAsset async => _Asset(file);
}

class _Asset extends Fake implements AssetEntity {
  _Asset(this.original);
  final File original;

  @override
  Future<bool> get exists async => true;

  @override
  Future<File?> get originFile async => original;
}

class _Original extends Fake implements File {
  _Original(this.path);

  @override
  final String path;

  @override
  Future<bool> exists() async => true;
}

class _ShareApi extends Fake implements EntePhotosRustApi {
  @override
  Future<String> crateApiShareApiPreparePhotoWithoutMetadata({
    required String inputPath,
    required String outputDir,
    required String stem,
  }) async {
    if (inputPath == "failed") throw const FormatException();
    return "$outputDir/$stem.jpg";
  }
}
