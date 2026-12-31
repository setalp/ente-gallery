import 'package:ente_lock_screen/ui/app_lock.dart';
import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/ui/viewer/file/pip/pip_session.dart';
import 'package:photos/ui/viewer/file/video_control/gallery_video_controls.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('video stays paused on resume behind the app lock', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      AppLock(
        enabled: false,
        lockScreen: const Text('Locked'),
        builder: (_) => const Text('Video'),
        savedThemeMode: ThemeMode.system,
        supportedLocales: null,
        localizationsDelegates: const [],
        localeListResolutionCallback: null,
      ),
    );
    final context = tester.element(find.text('Video'));
    expect(canPlayVideo(context), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(canPlayVideo(context), isFalse);
    AppLock.of(context)!.showLockScreen().ignore();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(canPlayVideo(context), isFalse);
  });

  testWidgets('PiP cannot resume playback while locked or in Guest View', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.localSettings = LocalSettings(
      await SharedPreferences.getInstance(),
    );
    const restore = PipRestore('/video.mp4', Duration.zero, isPlaying: true);
    var played = false;
    bool handOver() => PipSession.handOver(
      tester.element(find.text('Video')),
      restore,
      isShowingVideo: true,
      seek: (_) async {},
      play: () async => played = true,
      pause: () async {},
    );

    await tester.pumpWidget(
      AppLock(
        enabled: true,
        lockScreen: const Text('Video'),
        builder: (_) => const SizedBox.shrink(),
        savedThemeMode: ThemeMode.system,
        supportedLocales: null,
        localizationsDelegates: const [],
        localeListResolutionCallback: null,
      ),
    );
    expect(handOver(), isFalse);
    await tester.pumpWidget(const MaterialApp(home: Text('Video')));
    expect(PipSession.canPlay(tester.element(find.text('Video'))), isTrue);
    await localSettings.setOnGuestView(true);
    expect(handOver(), isFalse);
    await tester.pump();
    expect(played, isFalse);
  });
}
