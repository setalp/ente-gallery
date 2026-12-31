import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:photos/services/sync/local_sync_service.dart';
import 'package:photos/ui/home/home_gallery_widget.dart';

import 'gallery_perf.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized()
    ..framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Scroll the local home gallery in both directions', (
    tester,
  ) async {
    await prepareGallery(binding);
    // Connect to the VM service before Gallery restricts HTTP clients.
    await binding.enableTimeline();
    await launchGallery(tester, binding);
    await pumpUntil(
      tester,
      LocalSyncService.instance.hasCompletedFirstImport,
      'the first gallery import',
    );
    final grid = find.descendant(
      of: find.byType(HomeGalleryWidget),
      matching: find.byType(CustomScrollView),
    );
    final position = tester.widget<CustomScrollView>(grid).controller!.position;
    expect(
      position.maxScrollExtent,
      greaterThan(0),
      reason: 'Add enough photos or videos to scroll the home grid.',
    );

    Future<void> fling(double distance) async {
      final before = position.pixels;
      await tester.fling(grid, Offset(0, distance), 4500);
      await pumpUntil(
        tester,
        () => !position.isScrollingNotifier.value,
        'the gallery fling to finish',
      );
      expect(
        position.pixels,
        distance < 0 ? greaterThan(before) : lessThan(before),
      );
    }

    await binding.traceAction(() async {
      for (final distance in [5000.0, 7000.0, 9000.0]) {
        await fling(-distance);
        await fling(distance);
      }
    }, reportKey: 'home_gallery_scrolling_summary');
  }, semanticsEnabled: false);
}
