import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/material.dart';
import "package:photo_manager/photo_manager.dart";
import "package:photos/service_locator.dart";
import 'package:photos/ui/components/buttons/icon_button_widget.dart';

class HomeHeaderWidget extends StatefulWidget {
  final Widget centerWidget;
  const HomeHeaderWidget({required this.centerWidget, super.key});

  @override
  State<HomeHeaderWidget> createState() => _HomeHeaderWidgetState();
}

class _HomeHeaderWidgetState extends State<HomeHeaderWidget> {
  @override
  Widget build(BuildContext context) {
    final showAddAlbumAction = permissionService.hasGrantedLimitedPermissions();
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButtonWidget(
              iconButtonType: IconButtonType.primary,
              iconWidget: const HugeIcon(icon: HugeIcons.strokeRoundedMenu01),
              onTap: () {
                Scaffold.of(context).openDrawer();
              },
            ),
          ],
        ),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: widget.centerWidget,
        ),
        showAddAlbumAction
            ? Tooltip(
                message: context.strings.selectMorePhotos,
                child: IconButtonWidget(
                  iconWidget: const Icon(Icons.add_photo_alternate_outlined),
                  iconButtonType: IconButtonType.primary,
                  onTap: () async => PhotoManager.openSetting(),
                ),
              )
            : const SizedBox(width: 48, height: 48),
      ],
    );
  }
}
