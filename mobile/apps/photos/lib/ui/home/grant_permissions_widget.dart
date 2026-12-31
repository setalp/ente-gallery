import "dart:async";
import "dart:io";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/app_mode.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/permission_granted_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/sync/sync_service.dart";
import "package:photos/ui/account/onboarding_page_scaffold.dart";

class GrantPermissionsWidget extends StatefulWidget {
  const GrantPermissionsWidget({super.key});

  @override
  State<GrantPermissionsWidget> createState() => _GrantPermissionsWidgetState();
}

class _GrantPermissionsWidgetState extends State<GrantPermissionsWidget>
    with WidgetsBindingObserver {
  final _logger = Logger("GrantPermissionsWidget");
  bool _isEnteringLocalGallery = false;
  static const double _offlineHeaderHeight = 340;
  static const double _offlineIllustrationWidth = 375;
  static const double _offlineTitleMaxWidth = 277;
  static const _offlineTitleStyle = TextStyle(
    fontFamily: TextStyles.outfitFontFamily,
    package: TextStyles.fontPackage,
    fontSize: 30,
    height: 1.08,
    fontWeight: FontWeight.w700,
    letterSpacing: 0,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_enterLocalGalleryIfPermitted());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_enterLocalGalleryIfPermitted());
    }
  }

  @override
  Widget build(BuildContext context) => _buildOfflinePermissionScreen(context);

  Future<void> _onTapOfflineGrantPermission() async {
    try {
      final wasDecidedBefore =
          Platform.isIOS &&
          await permissionService.getPermissionState() !=
              PermissionState.notDetermined;
      final state = await permissionService.requestPhotoManagerPermissions();
      _logger.info("Offline permission state: $state");
      if (state.hasAccess) {
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          await _enterLocalGallery(state);
        }
      } else if (wasDecidedBefore ||
          permissionService.hasAttemptedPermission()) {
        await PhotoManager.openSetting();
      } else {
        await permissionService.setHasAttemptedPermission();
      }
    } catch (e) {
      _logger.severe("Failed to request permission: ${e.toString()}", e);
    }
  }

  Future<void> _enterLocalGalleryIfPermitted() async {
    try {
      final state = await permissionService.getPermissionState();
      if (state.hasAccess) await _enterLocalGallery(state);
    } catch (error, stack) {
      _logger.warning("Could not refresh photo permissions", error, stack);
    }
  }

  Future<void> _enterLocalGallery(PermissionState state) async {
    if (!mounted || _isEnteringLocalGallery) return;
    _isEnteringLocalGallery = true;
    try {
      await localSettings.setAppMode(AppMode.localGallery);
      await permissionService.onUpdatePermission(state);
      // ML is enabled by default. Local sync triggers indexing after importing
      // accessible media; model downloads obey the separate connection policy.
      SyncService.instance.sync().ignore();
      Bus.instance.fire(PermissionGrantedEvent());
    } finally {
      _isEnteringLocalGallery = false;
    }
  }

  Widget _buildOfflinePermissionScreen(BuildContext context) {
    final illustrationScale =
        MediaQuery.sizeOf(context).width / _offlineIllustrationWidth;
    return OnboardingPageScaffold(
      title: context.strings.bringMemoriesTogether,
      showBackButton: false,
      titleStyle: _offlineTitleStyle,
      titleMaxWidth: MediaQuery.textScalerOf(
        context,
      ).scale(_offlineTitleMaxWidth),
      titleMaxLines: null,
      titleTopPadding: 43,
      illustration: OnboardingIllustration.permission,
      headerHeight: _offlineHeaderHeight * illustrationScale,
      fitsHeaderToContent: true,
      illustrationScale: illustrationScale,
      titleBarStyle: OnboardingTitleBarStyle.header,
      manageInputFocus: false,
      body: Text(
        context.strings.galleryPhotoPermissionDescription,
        textAlign: TextAlign.center,
        style: TextStyles.body.copyWith(
          color: context.componentColors.textLight,
        ),
      ),
      actions: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ButtonComponent(
              variant: ButtonComponentVariant.neutral,
              label: context.strings.continueLabel,
              shouldShowSuccessState: false,
              onTap: _onTapOfflineGrantPermission,
            ),
            const SizedBox(height: Spacing.xxl),
          ],
        ),
      ],
    );
  }
}
