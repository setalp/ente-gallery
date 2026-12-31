import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/ente_theme_data.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/ui/rituals/rituals_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('create and delete a folder ritual without moving any files', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.prefs = await SharedPreferences.getInstance();
    const channel = MethodChannel('io.ente.photos.platform/local_media');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'localMedia.folders' => [
          {'volume': 'sd', 'path': 'DCIM/Camera/'},
        ],
        'localMedia.folderAssetDates' => [],
        _ => fail('Unexpected ${call.method}'),
      },
    );
    addTearDown(() {
      ritualsService.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await ritualsService.init();
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: const Scaffold(body: RitualsBanner()),
      ),
    );
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Start new ritual'));
    await tester.enterText(find.byType(TextField), 'My morning walk');
    await tester.pumpAndSettle();
    await tap(find.text('Select folder'));
    await tap(find.text('Camera'));
    await tap(find.text('Create ritual'));
    final saved = ritualsService.rituals.single;
    expect(saved.title, 'My morning walk');
    expect(saved.folder.id, 'sd:DCIM/Camera/');
    expect(saved.remindersEnabled, isFalse);
    await tap(find.byType(EntePopupMenuButton<String>));
    await tap(find.text('Delete ritual'));
    await tap(find.text('Delete'));
    expect(ritualsService.rituals, isEmpty);
    expect(find.text('Start new ritual'), findsOneWidget);
  });
}
