import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/tabs/albums/empty_states/on_device_empty_state.dart";

class SearchTabEmptyState extends StatelessWidget {
  const SearchTabEmptyState({super.key});

  @override
  Widget build(BuildContext context) {
    if (!permissionService.hasGrantedLimitedPermissions()) {
      return const OnDeviceEmptyState();
    }
    return Center(
      child: ButtonComponent(
        label: context.strings.selectMorePhotos,
        shouldSurfaceExecutionStates: false,
        onTap: () async => PhotoManager.openSetting(),
      ),
    );
  }
}
