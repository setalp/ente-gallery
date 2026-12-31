import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/components/home_header_widget.dart";
import "package:photos/ui/home/grant_permissions_widget.dart";
import "package:photos/ui/home/status_bar_widget.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.init(await SharedPreferences.getInstance());
  });

  Widget app(Widget child) => MaterialApp(
    theme: lightThemeData,
    localizationsDelegates: StringsLocalizations.localizationsDelegates,
    supportedLocales: StringsLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );

  test("startup refresh drops a previously granted permission", () async {
    await permissionService.onUpdatePermission(PermissionState.authorized);
    const channel = MethodChannel("com.fluttercandies/photo_manager");
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, "getPermissionState");
      return PermissionState.denied.index;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await permissionService.refreshPermission();
    expect(permissionService.hasGrantedPermissions(), isFalse);
  });

  testWidgets("first run explains automatic local processing before access", (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(const GrantPermissionsWidget()));
    await tester.pumpAndSettle();
    expect(find.textContaining("start automatically"), findsOneWidget);
    expect(find.text("Continue"), findsOneWidget);
  });

  testWidgets(
    "limited photo access opens Android settings without a backup route",
    (tester) async {
      await permissionService.onUpdatePermission(PermissionState.limited);
      final calls = <MethodCall>[];
      const channel = MethodChannel("com.fluttercandies/photo_manager");
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        app(const HomeHeaderWidget(centerWidget: Text("Gallery"))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.add_photo_alternate_outlined));
      await tester.pumpAndSettle();
      expect(calls.map((call) => call.method), contains("openSetting"));
      expect(find.text("Gallery"), findsOneWidget);
    },
  );

  testWidgets("local import status has no backup or account recovery action", (
    tester,
  ) async {
    await permissionService.onUpdatePermission(PermissionState.authorized);
    await localSettings.setHasSeenMLEnablingBanner();
    await tester.pumpWidget(app(const StatusBarWidget()));
    await tester.pumpAndSettle();
    final strings = tester.element(find.byType(StatusBarWidget)).strings;
    expect(find.text(strings.confirmYourRecoveryKey), findsNothing);
    Bus.instance.fire(SyncStatusUpdate(SyncStatus.startedFirstGalleryImport));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(strings.loadingGallery), findsOneWidget);
    await tester.tap(find.text(strings.loadingGallery));
    await tester.pump();
    expect(find.byType(StatusBarWidget), findsOneWidget);
    expect(find.text(strings.backup), findsNothing);
    Bus.instance.fire(SyncStatusUpdate(SyncStatus.completedFirstGalleryImport));
    await tester.pumpAndSettle();
    expect(find.text(strings.loadingGallery), findsNothing);
  });
}
