import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/service_locator.dart";
import "package:photos/settings/local_settings.dart";

Future<ShareMode?> chooseShareMode(
  BuildContext context, {
  required int itemCount,
  required bool forceOptions,
}) async {
  final currentDefault = localSettings.getShareModeDefault();
  if (currentDefault != null && !forceOptions) return currentDefault;

  var saveAsDefault = currentDefault != null;
  ModalRoute<ShareMode>? route;
  final choice = await showBottomSheetComponent<ShareMode>(
    context: context,
    builder: (sheetContext) {
      route = ModalRoute.of<ShareMode>(sheetContext);
      final strings = sheetContext.strings;
      final colors = sheetContext.componentColors;
      Widget option(
        ShareMode mode,
        String title,
        String subtitle,
        List<List<dynamic>> icon,
      ) => MenuComponent(
        title: title,
        subtitle: subtitle,
        leading: HugeIcon(
          icon: icon,
          color: colors.textLight,
          size: IconSizes.small,
        ),
        trailing: currentDefault == mode
            ? Icon(Icons.check, color: colors.primary)
            : null,
        onTap: () {
          if (route?.isCurrent ?? false) Navigator.of(sheetContext).pop(mode);
        },
      );

      return ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.95,
        ),
        child: BottomSheetComponent(
          title: strings.shareItemCount(count: itemCount),
          closeTooltip: strings.close,
          content: Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MenuGroupComponent(
                    showDividers: true,
                    items: [
                      option(
                        ShareMode.withoutMetadata,
                        strings.galleryShareWithoutMetadata,
                        strings.galleryShareWithoutMetadataHint,
                        HugeIcons.strokeRoundedLocationOffline01,
                      ),
                      option(
                        ShareMode.original,
                        strings.galleryShareOriginal,
                        strings.galleryShareOriginalHint,
                        HugeIcons.strokeRoundedImage01,
                      ),
                    ],
                  ),
                  const SizedBox(height: Spacing.md),
                  StatefulBuilder(
                    builder: (_, setState) => LabeledControlComponent(
                      control: CheckboxComponent(
                        selected: saveAsDefault,
                        onChanged: (value) =>
                            setState(() => saveAsDefault = value),
                      ),
                      label: strings.galleryShareRemember,
                      subtitle: strings.galleryShareRememberHint,
                      onTap: () =>
                          setState(() => saveAsDefault = !saveAsDefault),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
  await route?.completed;
  if (!context.mounted || choice == null) return null;
  final nextDefault = saveAsDefault ? choice : null;
  if (nextDefault != currentDefault) {
    await localSettings.setShareModeDefault(nextDefault);
  }
  return choice;
}
