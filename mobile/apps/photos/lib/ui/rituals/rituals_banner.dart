import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_icons/ente_icons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/models/rituals/ritual_models.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/device_folders/device_folder_service.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/device_folders/folder_actions.dart";
import "package:photos/ui/device_folders/folder_page.dart";
import "package:photos/ui/device_picker/device_picker_page.dart";
import "package:photos/ui/rituals/ritual_editor_dialog.dart";
import "package:photos/ui/viewer/search_tab/search_tab_horizontal_scroll.dart";

Future<void> openRitual(BuildContext context, String id) async {
  final ritual = ritualsService.rituals.where((r) => r.id == id).firstOrNull;
  if (ritual != null) await routeToPage(context, FolderPage(ritual.folder));
}

class RitualsBanner extends StatelessWidget {
  const RitualsBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    const padding = EdgeInsets.symmetric(
      horizontal: searchTabSectionHorizontalPadding,
    );
    return ValueListenableBuilder<RitualsState>(
      valueListenable: ritualsService.stateNotifier,
      builder: (context, state, _) {
        final rituals = state.rituals;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: padding,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      strings.ritualsTitle,
                      style: TextStyles.display3.copyWith(
                        color: context.componentColors.textBase,
                      ),
                    ),
                  ),
                  IconButtonComponent(
                    variant: IconButtonComponentVariant.unfilled,
                    icon: const HugeIcon(icon: HugeIcons.strokeRoundedAdd01),
                    tooltip: strings.ritualAddTooltip,
                    shouldSurfaceExecutionStates: false,
                    onTap: () => showRitualEditor(context),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            if (rituals.isEmpty)
              Padding(
                padding: padding,
                child: MenuComponent(
                  title: strings.ritualStartNew,
                  subtitle: strings.ritualSearchEmpty,
                  onTap: () => showRitualEditor(context),
                ),
              )
            else
              SearchTabHorizontalRow(
                spacing: 10,
                children: [
                  for (final ritual in rituals)
                    _RitualSummaryCard(
                      ritual: ritual,
                      streak: state.streaks[ritual.id] ?? 0,
                      completed: state.completedToday.contains(ritual.id),
                    ),
                ],
              ),
            const SizedBox(height: 20),
          ],
        );
      },
    );
  }
}

class _RitualSummaryCard extends StatelessWidget {
  const _RitualSummaryCard({
    required this.ritual,
    required this.streak,
    required this.completed,
  });

  final Ritual ritual;
  final int streak;
  final bool completed;

  Future<void> _onSelected(BuildContext context, String action) async {
    final strings = context.strings;
    if (action == "edit") {
      await showRitualEditor(context, ritual: ritual);
      return;
    }
    try {
      if (action == "delete") {
        if (await confirmGalleryAction(
              context,
              title: strings.galleryDeleteRitual,
              message: strings.galleryDeleteRitualPrompt,
              label: strings.delete,
            ) ==
            true) {
          await ritualsService.deleteRitual(ritual.id);
        }
        return;
      }
      final identities = SelectionIdentities();
      final assets = await showDevicePicker(context, identities: identities);
      if (!context.mounted || assets == null || assets.isEmpty) return;
      final copy = await chooseFolderTransferMode(context);
      if (!context.mounted || copy == null) return;
      final loading = showLoadingComponent(context, strings.pleaseWait);
      final FolderTransferResult result;
      try {
        result = await DeviceFolderService.instance.transfer(
          await identities.snapshot(assets.map((asset) => asset.id)),
          ritual.folder,
          copy: copy,
        );
      } finally {
        await loading.hide();
      }
      if (context.mounted) {
        await showFolderTransferResult(context, result, copy: copy);
      }
    } catch (e) {
      if (context.mounted) showToastComponent(context, folderError(context, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final colorScheme = getEnteColorScheme(context);
    final radius = BorderRadius.circular(25);
    return Material(
      color: colorScheme.fill,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: () => openRitual(context, ritual.id),
        child: SizedBox(
          width: 167.5,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ritual.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.bodyBold.copyWith(
                    color: colorScheme.textBase,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        streak.toString(),
                        style: _streakTextStyle.copyWith(
                          color: colorScheme.textBase,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(
                      EnteIcons.lightningFilled,
                      size: 17,
                      color: Color(0xFFFFBC03),
                    ),
                    if (completed)
                      Icon(
                        Icons.check,
                        color: colorScheme.primary500,
                        size: 17,
                      ),
                    const Spacer(),
                    EntePopupMenuButton<String>(
                      optionsBuilder: () => [
                        EntePopupMenuOption(
                          value: "add",
                          label: strings.galleryAddToFolder,
                        ),
                        EntePopupMenuOption(
                          value: "edit",
                          label: strings.ritualEdit,
                        ),
                        EntePopupMenuOption(
                          value: "delete",
                          label: strings.galleryDeleteRitual,
                          labelColor: context.componentColors.warning,
                        ),
                      ],
                      onSelected: (action) => _onSelected(context, action),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const _streakTextStyle = TextStyle(
  fontFamily: TextStyles.outfitFontFamily,
  package: TextStyles.fontPackage,
  fontSize: 24,
  fontWeight: FontWeight.w900,
  letterSpacing: -0.96,
  height: 1,
);
