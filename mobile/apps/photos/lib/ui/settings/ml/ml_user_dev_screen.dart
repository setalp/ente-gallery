import "package:ente_components/ente_components.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/service_locator.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/utils/dialog_util.dart";

final Logger _logger = Logger("MLUserDeveloperOptions");

class MLUserDeveloperOptions extends StatefulWidget {
  const MLUserDeveloperOptions({super.key});

  @override
  State<MLUserDeveloperOptions> createState() => _MLUserDeveloperOptionsState();
}

class _MLUserDeveloperOptionsState extends State<MLUserDeveloperOptions> {
  late final MLDataDB mlDataDB = MLDataDB.localGalleryInstance;

  @override
  Widget build(BuildContext context) {
    return SettingsPageScaffold(
      title: "ML debug options",
      children: [
        Text(
          "Only use if you know what you're doing",
          textAlign: TextAlign.left,
          style: getEnteTextTheme(
            context,
          ).body.copyWith(color: getEnteColorScheme(context).textMuted),
        ),
        const SizedBox(height: 48),
        ButtonWidget(
          buttonType: ButtonType.neutral,
          labelText: "Purge empty indices",
          onTap: () => deleteEmptyIndices(context),
        ),
        const SizedBox(height: 24),
        MenuComponent(
          title: "Run ML on interactions",
          trailing: ToggleSwitchComponent.async(
            value: () => localSettings.runMLDuringInteractionOverride,
            onChanged: () async {
              try {
                final enabled = !localSettings.runMLDuringInteractionOverride;
                await computeController.setMLInteractionOverride(
                  turnOn: enabled,
                );
                _logger.info(
                  'run ML during interaction is turned ${enabled ? 'on' : 'off'}',
                );
                if (mounted) {
                  setState(() {});
                }
              } catch (e, s) {
                _logger.warning(
                  'run ML during interaction toggle failed ',
                  e,
                  s,
                );
                if (!context.mounted) return;
                await showGenericErrorDialog(context: context, error: e);
              }
            },
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  Future<void> deleteEmptyIndices(BuildContext context) async {
    try {
      final Set<int> emptyFileIDs = await mlDataDB.getErroredFileIDs();
      await mlDataDB.deleteFaceIndexForFiles(emptyFileIDs.toList());
      await mlDataDB.deleteClipEmbeddings(emptyFileIDs.toList());
      if (!context.mounted) return;
      showShortToast(context, "Deleted ${emptyFileIDs.length} entries");
    } catch (e) {
      if (!context.mounted) return;
      // ignore: unawaited_futures
      showGenericErrorDialog(context: context, error: e);
    }
  }
}
