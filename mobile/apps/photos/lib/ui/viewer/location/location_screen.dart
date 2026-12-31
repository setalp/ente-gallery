import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/db/files_db.dart";
import "package:photos/models/device_collection.dart";
import "package:photos/models/file_load_result.dart";
import "package:photos/models/gallery_type.dart";
import "package:photos/models/local_entity_data.dart";
import "package:photos/models/location_tag/location_tag.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/location_service.dart";
import "package:photos/ui/device_folders/folder_actions.dart";
import "package:photos/ui/viewer/gallery/device/device_folder_page.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_actions.dart";
import "package:photos/ui/viewer/location/add_location_sheet.dart";

class LocationScreen extends StatefulWidget {
  final LocalEntity<LocationTag> location;
  final String? coverHeroTag;
  const LocationScreen(this.location, {this.coverHeroTag, super.key});

  @override
  State<LocationScreen> createState() => _LocationScreenState();
}

class _LocationScreenState extends State<LocationScreen> {
  late LocalEntity<LocationTag> entity = widget.location;

  @override
  Widget build(BuildContext context) {
    final tag = entity.item;
    final strings = context.strings;
    return DeviceFolderPage(
      DeviceCollection(entity.id, tag.name),
      key: ValueKey(entity),
      coverHeroTag: widget.coverHeroTag,
      galleryType: GalleryType.locationTag,
      loader: (start, end, {limit, asc}) async {
        final result = await FilesDB.instance.fetchLocalFilesWithLocation(
          start,
          end,
          asc: asc,
        );
        return FileLoadResult(
          filesInsideLocationTag(result.files, tag.centerPoint, tag.radius),
          false,
        );
      },
      actionsBuilder: ({required bool onCover, Color? foregroundColor}) => [
        (onCover
            ? galleryAppBarActionsSheetAction
            : galleryAppBarPopupMenuAction)<String>(
          tooltip: strings.more,
          icon: HugeIcon(
            icon: HugeIcons.strokeRoundedMoreVertical,
            color: foregroundColor,
          ),
          optionsBuilder: () => [
            EntePopupMenuOption(value: "edit", label: strings.editLocation),
            EntePopupMenuOption(
              value: "delete",
              label: strings.deleteLocation,
              labelColor: context.componentColors.warning,
            ),
          ],
          onSelected: (action) async {
            if (action == "edit") {
              final updated = await showAddLocationSheet(
                context,
                tag.centerPoint,
                existing: entity,
              );
              if (updated != null && mounted) setState(() => entity = updated);
            } else if (await confirmGalleryAction(
                  context,
                  title: strings.deleteLocation,
                  message: tag.name,
                  label: strings.delete,
                ) ==
                true) {
              try {
                await locationService.deleteLocationTag(entity.id);
                if (context.mounted) Navigator.pop(context);
              } catch (_) {
                if (context.mounted) {
                  showToastComponent(context, strings.somethingWentWrong);
                }
              }
            }
          },
        ),
      ],
    );
  }
}
