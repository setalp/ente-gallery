import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/pause_video_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/services/device_folders/device_folder_service.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/ui/device_folders/folder_actions.dart';
import 'package:photos/ui/device_folders/folder_page.dart';
import 'package:photos/ui/favorites/favorites_page.dart';
import 'package:photos/ui/viewer/file/details_sheet_pager.dart';
import 'package:photos/utils/device_info.dart';
import 'package:photos/utils/dialog_util.dart';

class AlbumsItemWidget extends StatelessWidget {
  const AlbumsItemWidget(this.file, {super.key});
  final EnteFile file;

  @override
  Widget build(BuildContext context) {
    final store = LocalOrganizationService.instance;
    final identities = DetailsSheetPager.maybeOf(context)?.identities;
    final canOrganize = supportsDeviceFolders && file.localID != null;
    void open(Widget page) {
      Bus.instance.fire(PauseVideoEvent());
      routeToPage(context, page, useFadeTransition: true);
    }

    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => !canOrganize && !store.isFavorite(file)
          ? const SizedBox.shrink()
          : Column(
              key: const ValueKey('Albums'),
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.strings.galleryFolder, style: TextStyles.h2),
                const SizedBox(height: Spacing.lg),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: [
                    if (canOrganize)
                      FutureBuilder<MediaFolder?>(
                        future: DeviceFoldersClient.instance.forAsset(
                          file.localID!,
                        ),
                        builder: (context, snapshot) => snapshot.data == null
                            ? const SizedBox.shrink()
                            : _AlbumChip(
                                label: snapshot.data!.name,
                                onTap: () => open(FolderPage(snapshot.data!)),
                              ),
                      ),
                    if (store.isFavorite(file))
                      _AlbumChip(
                        label: context.strings.galleryFavorites,
                        onTap: () => open(const FavoritesPage()),
                        onRemove: () async {
                          try {
                            await store.setFavorites(
                              [file],
                              false,
                              selection: identities,
                            );
                          } catch (error) {
                            if (context.mounted) {
                              await showGenericErrorDialog(
                                context: context,
                                error: error,
                              );
                            }
                          }
                        },
                      ),
                    if (canOrganize)
                      IconButtonComponent(
                        tooltip: context.strings.galleryMoveOrCopyToFolder,
                        size: FilterChipComponent.minHeight,
                        icon: const HugeIcon(
                          icon: HugeIcons.strokeRoundedPlusSign,
                          size: IconSizes.small,
                        ),
                        variant: IconButtonComponentVariant.circular,
                        shouldSurfaceExecutionStates: false,
                        onTap: () async {
                          await showFolderPicker(
                            context,
                            [file],
                            identities: identities,
                            onMoved: (movedFile) =>
                                Navigator.pop(context, movedFile),
                          );
                        },
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}

class _AlbumChip extends StatelessWidget {
  const _AlbumChip({required this.label, required this.onTap, this.onRemove});

  final String label;
  final VoidCallback onTap;
  final Future<void> Function()? onRemove;

  @override
  Widget build(BuildContext context) {
    final chip = FilterChipComponent(label: label, onChanged: (_) => onTap());
    if (onRemove == null) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(
          top: Spacing.sm,
          end: Spacing.sm,
        ),
        child: chip,
      );
    }

    return Stack(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(
            top: Spacing.sm,
            end: Spacing.sm,
          ),
          child: chip,
        ),
        PositionedDirectional(
          top: Spacing.xs / 2,
          end: Spacing.xs / 2,
          child: _RemoveAlbumButton(onTap: onRemove!),
        ),
      ],
    );
  }
}

class _RemoveAlbumButton extends StatelessWidget {
  const _RemoveAlbumButton({required this.onTap});

  final Future<void> Function() onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Tooltip(
      message: context.strings.removeFromFavorite,
      child: Semantics(
        button: true,
        label: context.strings.removeFromFavorite,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: SizedBox.square(
              dimension: 24,
              child: Center(
                child: SizedBox.square(
                  dimension: 16,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.fillBase,
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: HugeIcon(
                        icon: HugeIcons.strokeRoundedCancel01,
                        size: 10,
                        color: colors.textReverse,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
