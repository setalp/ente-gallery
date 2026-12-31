import "package:flutter_test/flutter_test.dart";
import "package:photos/app_mode.dart";
import "package:photos/settings/local_settings.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("first launch starts local ML with Wi-Fi downloads", () async {
    SharedPreferences.setMockInitialValues({});
    final settings = LocalSettings(await SharedPreferences.getInstance());
    expect(settings.isLocalGalleryMode, isTrue);
    expect(settings.isAppModeSet, isFalse);
    await settings.setAppMode(AppMode.localGallery);
    expect(settings.isAppModeSet, isTrue);
    expect(settings.localGalleryMLConsent, isTrue);
    expect(settings.downloadModelsOverMobileData, isFalse);
  });

  test(
    'explicit ML and mobile-data choices survive reopening settings',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = LocalSettings(prefs);
      await settings.setLocalGalleryMLConsent(false);
      await settings.setDownloadModelsOverMobileData(true);
      final reopened = LocalSettings(prefs);
      expect(reopened.localGalleryMLConsent, isFalse);
      expect(reopened.downloadModelsOverMobileData, isTrue);
      await reopened.setLocalGalleryMLConsent(true);
      expect(LocalSettings(prefs).localGalleryMLConsent, isTrue);
    },
  );

  test('a declined legacy ML prompt stays disabled on upgrade', () async {
    SharedPreferences.setMockInitialValues({
      'ls.offline_flags': 1 << LocalGalleryFlag.seenMLEnablingBanner.index,
    });
    final settings = LocalSettings(await SharedPreferences.getInstance());
    expect(settings.localGalleryMLConsent, isFalse);
    await settings.setLocalGalleryMLConsent(true);
    expect(settings.localGalleryMLConsent, isTrue);
  });

  test(
    "old account preferences cannot switch the gallery to account mode",
    () async {
      SharedPreferences.setMockInitialValues({
        "ls.app_mode": AppMode.enteGallery.index,
      });
      final prefs = await SharedPreferences.getInstance();
      final settings = LocalSettings(prefs);
      expect(settings.isLocalGalleryMode, isTrue);
      await settings.setAppMode(AppMode.enteGallery);
      expect(settings.appMode, AppMode.localGallery);
      expect(prefs.getInt("ls.app_mode"), AppMode.localGallery.index);
    },
  );
}
