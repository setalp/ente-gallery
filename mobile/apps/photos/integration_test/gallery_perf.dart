import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/app_mode.dart';
import 'package:photos/main.dart' as app;
import 'package:photos/services/permission/service.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/ui/home/home_gallery_widget.dart';
import 'package:photos/ui/viewer/gallery/component/gallery_file_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> prepareGallery(
  IntegrationTestWidgetsFlutterBinding binding,
) async {
  final prefs = await SharedPreferences.getInstance();
  final permissions = PermissionService(prefs);
  final access = await permissions.getPermissionState();
  expect(
    access.hasAccess,
    isTrue,
    reason: 'Grant Gallery access to the test media before benchmarking.',
  );
  final count = await PhotoManager.getAssetCount();
  expect(
    count,
    greaterThan(0),
    reason: 'The benchmark needs visible photos or videos on this device.',
  );
  await LocalSettings(prefs).setAppMode(AppMode.localGallery);
  await permissions.onUpdatePermission(access);
  binding.reportData = {'asset_count': count, 'permission': access.name};
}

// Only a decoded thumbnail in a visible home tile counts as a useful grid.
final homeThumbnail = find
    .descendant(
      of: find.descendant(
        of: find.byType(HomeGalleryWidget),
        matching: find.byType(GalleryFileWidget),
      ),
      matching: find.byWidgetPredicate(
        (widget) => widget is RawImage && widget.image != null,
      ),
    )
    .hitTestable();

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() ready,
  String description,
) async {
  final elapsed = Stopwatch()..start();
  while (!ready()) {
    if (elapsed.elapsed > const Duration(seconds: 60)) {
      fail('Timed out waiting for $description');
    }
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> launchGallery(
  WidgetTester tester,
  IntegrationTestWidgetsFlutterBinding binding,
) async {
  final elapsed = Stopwatch()..start();
  app.main();
  await pumpUntil(
    tester,
    () => tester.any(homeThumbnail),
    'the first home thumbnail',
  );
  binding.reportData!['first_grid_micros'] = elapsed.elapsedMicroseconds;
}
