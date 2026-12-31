import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/services/gallery_lock_screen_host.dart";
import "package:photos/ui/settings/security/security_settings_page.dart";

void main() {
  testWidgets("security opens without account services and offers app lock", (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: const SecuritySettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    final strings = tester.element(find.byType(SecuritySettingsPage)).strings;
    expect(find.widgetWithText(SettingsItem, strings.appLock), findsOneWidget);
    for (final title in [
      strings.twofactor,
      strings.activeSessions,
      strings.passkey,
      strings.crashReporting,
    ]) {
      expect(find.text(title), findsNothing);
    }
  });

  test("local lock has no account logout or recovery path", () async {
    const host = GalleryLockScreenHost();
    expect(host.isLoggedIn(), isFalse);
    expect(host.lockScreenData.logoutThisDevice, isNull);
    await expectLater(host.logout(), throwsStateError);
  });
}
