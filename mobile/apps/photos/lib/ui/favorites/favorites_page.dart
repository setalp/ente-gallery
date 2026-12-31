import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/device_files_db.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/local_organization_updated_event.dart';
import 'package:photos/models/device_collection.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/models/gallery_type.dart';
import 'package:photos/services/device_folders/device_folder_service.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/ui/viewer/gallery/device/device_folder_page.dart';
import 'package:photos/ui/viewer/gallery/empty_state.dart';
import 'package:photos/utils/device_info.dart';

class FavoritesPage extends StatefulWidget {
  const FavoritesPage({super.key});
  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage> {
  final _store = LocalOrganizationService.instance;
  Future<void>? _verification;
  String? _error;

  Future<FileLoadResult> _load(
    int start,
    int end, {
    int? limit,
    bool? asc,
  }) async {
    try {
      // Verify identities on entry. The store tracks subsequent media changes.
      await (_verification ??= _store.refresh());
      final ids = _store.favoriteIDs.toList();
      final FileLoadResult result;
      if (supportsDeviceFolders) {
        result = await DeviceFolderService.instance.loadFiles(
          start,
          end,
          ids: ids,
          limit: limit,
          asc: asc,
        );
      } else {
        result = await FilesDB.instance.getLocalFilesPage(
          ids,
          start,
          end,
          limit: limit,
          asc: asc,
        );
      }
      if (mounted && _error != null) setState(() => _error = null);
      return FileLoadResult(
        result.files.where(_store.isFavorite).toList(),
        result.hasMore,
      );
    } catch (_) {
      _verification = null;
      if (mounted) {
        setState(() => _error = context.strings.galleryFavoritesLoadError);
      }
      return FileLoadResult([], false);
    }
  }

  @override
  Widget build(BuildContext context) => DeviceFolderPage(
    DeviceCollection('favorites', context.strings.galleryFavorites),
    galleryType: GalleryType.favorite,
    loader: _load,
    forceReloadEvents: [Bus.instance.on<LocalOrganizationUpdatedEvent>()],
    actionsBuilder: ({required bool onCover, Color? foregroundColor}) => [
      IconButtonComponent(
        tooltip: context.strings.galleryRefresh,
        icon: const HugeIcon(icon: HugeIcons.strokeRoundedRefresh),
        variant: IconButtonComponentVariant.primary,
        shouldSurfaceExecutionStates: false,
        onTap: () async {
          try {
            await (_verification = _store.refresh());
            if (_error != null) {
              Bus.instance.fire(LocalOrganizationUpdatedEvent());
            }
          } catch (_) {
            _verification = null;
            if (context.mounted) {
              showToastComponent(
                context,
                context.strings.galleryFavoritesLoadError,
              );
            }
          }
        },
      ),
    ],
    emptyState: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: EmptyState(
          text: _error ?? context.strings.galleryEmptyFavorites,
        ),
      ),
    ),
  );
}
