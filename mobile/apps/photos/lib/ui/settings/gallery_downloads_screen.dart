import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/core/network/network.dart";
import "package:photos/service_locator.dart";

class GalleryDownloadsScreen extends StatelessWidget {
  const GalleryDownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) => SettingsPageScaffold(
    title: context.strings.galleryOptionalDownloads,
    children: [
      Text(
        context.strings.galleryDownloadsDescription,
        style: TextStyles.mini.copyWith(
          color: context.componentColors.textLight,
        ),
      ),
      const SizedBox(height: Spacing.xl),
      MenuComponent(
        title: context.strings.galleryPlaceNames,
        subtitle: context.strings.galleryPlaceNamesDescription,
        trailing: ToggleSwitchComponent.async(
          value: () => locationService.downloadsEnabled,
          onChanged: () => locationService.setDownloadsEnabled(
            !locationService.downloadsEnabled,
          ),
        ),
      ),
      const SizedBox(height: Spacing.sm),
      MenuComponent(
        title: context.strings.galleryMemoryAssets,
        subtitle: context.strings.galleryMemoryAssetsDescription,
        trailing: ToggleSwitchComponent.async(
          value: () =>
              ServiceLocator.instance.prefs.getBool(
                NetworkClient.memoryDownloadsKey,
              ) ??
              false,
          onChanged: () async {
            final prefs = ServiceLocator.instance.prefs;
            await prefs.setBool(
              NetworkClient.memoryDownloadsKey,
              !(prefs.getBool(NetworkClient.memoryDownloadsKey) ?? false),
            );
          },
        ),
      ),
    ],
  );
}
