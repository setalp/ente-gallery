import 'package:ente_components/ente_components.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:photos/models/device_collection.dart';
import "package:photos/ui/components/thumbnail_list_item.dart";
import 'package:photos/ui/viewer/file/thumbnail_widget.dart';
import 'package:photos/ui/viewer/gallery/device/device_folder_page.dart';

class DeviceFolderListItem extends StatelessWidget {
  final DeviceCollection deviceCollection;
  final Widget? coverWidget;
  final VoidCallback? onTap;
  final String? subtitle;
  final bool isDisabled;

  const DeviceFolderListItem(
    this.deviceCollection, {
    this.coverWidget,
    this.onTap,
    this.subtitle,
    this.isDisabled = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final componentColors = context.componentColors;

    return ThumbnailListItem(
      backgroundColor: thumbnailListItemBackgroundColor(context),
      onTap: isDisabled
          ? null
          : onTap ??
                () {
                  routeToPage(
                    context,
                    DeviceFolderPage(deviceCollection),
                    useFadeTransition: true,
                  );
                },
      leading: Hero(
        tag: "device_folder:${deviceCollection.id}",
        createRectTween: (begin, end) => RectTween(begin: begin, end: end),
        transitionOnUserGestures: true,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(
            ThumbnailListItem.defaultLeadingRadius,
          ),
          child:
              coverWidget ??
              ThumbnailWidget(
                deviceCollection.thumbnail!,
                key: Key(
                  "device_folder:" +
                      deviceCollection.name +
                      deviceCollection.thumbnail!.tag,
                ),
              ),
        ),
      ),
      title: Text(
        deviceCollection.name,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: TextStyles.body.copyWith(
          color: isDisabled
              ? componentColors.textLight
              : componentColors.textBase,
        ),
      ),
      subtitle: Text(
        subtitle ?? context.strings.itemCount(count: deviceCollection.count),
        maxLines: isDisabled ? null : 1,
        softWrap: isDisabled,
        overflow: isDisabled ? TextOverflow.visible : TextOverflow.ellipsis,
        style: TextStyles.mini.copyWith(color: componentColors.textLight),
      ),
    );
  }
}
