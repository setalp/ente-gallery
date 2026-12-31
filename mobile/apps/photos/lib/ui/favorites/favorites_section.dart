import 'package:ente_components/ente_components.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:photos/models/device_collection.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/ui/collections/device/device_folder_list_item.dart';
import 'package:photos/ui/collections/device/device_folder_row_item.dart';
import 'package:photos/ui/components/collection_share_badge.dart';
import 'package:photos/ui/components/thumbnail_list_item.dart';
import 'package:photos/ui/device_folders/folders_section.dart';
import 'package:photos/ui/favorites/favorites_page.dart';

class FavoritesTile extends StatelessWidget {
  const FavoritesTile(this.sideOfThumbnail, {super.key});
  final double? sideOfThumbnail;

  static Widget Function(double?)? builderFor(
    BuildContext context,
    String query,
  ) =>
      context.strings.galleryFavorites.toLowerCase().contains(
        query.trim().toLowerCase(),
      )
      ? FavoritesTile.new
      : null;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: LocalOrganizationService.instance,
    builder: (context, _) {
      final ids = LocalOrganizationService.instance.favoriteIDs;
      final folder = DeviceCollection(
        'favorites',
        context.strings.galleryFavorites,
        count: ids.length,
      );
      final size = sideOfThumbnail;
      final inset = size == null ? Spacing.xs : Spacing.sm;
      final cover = Stack(
        fit: StackFit.expand,
        children: [
          FolderCover(
            folder.name,
            ids.lastOrNull,
            borderRadius: size == null
                ? ThumbnailListItem.defaultLeadingRadius
                : 20,
          ),
          Positioned(
            left: inset,
            bottom: inset,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.componentColors.specialScrim.withValues(
                  alpha: 0.4,
                ),
                shape: BoxShape.circle,
              ),
              child: const CollectionFavoriteBadge(),
            ),
          ),
        ],
      );
      void open() =>
          routeToPage(context, const FavoritesPage(), useFadeTransition: true);
      return size == null
          ? DeviceFolderListItem(folder, coverWidget: cover, onTap: open)
          : DeviceFolderRowItem(
              folder,
              sideOfThumbnail: size,
              coverWidget: cover,
              onTap: open,
            );
    },
  );
}
