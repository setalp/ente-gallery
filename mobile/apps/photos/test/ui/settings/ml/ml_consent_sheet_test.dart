import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/app_mode.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/settings/ml/ml_consent_sheet.dart";
import "package:shared_preferences/shared_preferences.dart";

const _enableLabel = "Enable machine learning";
const _acknowledgement = "I understand, and wish to enable machine learning";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    ServiceLocator.instance.init(preferences);
    await localSettings.setAppMode(AppMode.localGallery);
    await localSettings.setLocalGalleryMLConsent(false);
  });

  testWidgets("enable stays disabled until the acknowledgement is ticked", (
    tester,
  ) async {
    await _openSheet(tester);

    expect(_enableButton(tester).isDisabled, isTrue);

    await tester.tap(find.text(_acknowledgement));
    await tester.pumpAndSettle();
    expect(_enableButton(tester).isDisabled, isFalse);

    await tester.tap(find.text(_acknowledgement));
    await tester.pumpAndSettle();
    expect(_enableButton(tester).isDisabled, isTrue);
  });

  testWidgets("only cancel records the prompt as seen", (tester) async {
    final closed = await _openSheet(tester);
    await tester.tap(find.byTooltip("Close"));
    await tester.pumpAndSettle();

    expect(await closed, isFalse);
    expect(localSettings.hasSeenMLEnablingBanner, isFalse);

    final cancelled = await _openSheet(tester);
    await tester.tap(find.text("Cancel"));
    await tester.pumpAndSettle();

    expect(await cancelled, isFalse);
    expect(localSettings.hasSeenMLEnablingBanner, isTrue);
    expect(hasGrantedMLConsent, isFalse);
  });
}

ButtonComponent _enableButton(WidgetTester tester) {
  return tester.widget<ButtonComponent>(
    find.widgetWithText(ButtonComponent, _enableLabel),
  );
}

Future<Future<bool>> _openSheet(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(402, 874));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  late Future<bool> result;
  await tester.pumpWidget(
    MaterialApp(
      theme: lightThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () => result = showMLConsentSheet(context),
              child: const Text("Open"),
            );
          },
        ),
      ),
    ),
  );
  await tester.tap(find.text("Open"));
  await tester.pumpAndSettle();
  return result;
}
