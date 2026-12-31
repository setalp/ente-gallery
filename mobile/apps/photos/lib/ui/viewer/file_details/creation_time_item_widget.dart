import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/material.dart";
import "package:intl/intl.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/pause_video_event.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/ui/components/info_item_widget.dart";
import "package:photos/ui/viewer/gallery/jump_to_date_gallery.dart";

class CreationTimeItem extends StatelessWidget {
  final EnteFile file;
  const CreationTimeItem(this.file, {super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final dateTime = file.captureDateTime;
    return InfoItemWidget(
      key: const ValueKey("Creation time"),
      onTap: () {
        Bus.instance.fire(PauseVideoEvent());
        routeToPage(context, JumpToDateGallery(fileToJumpTo: file));
      },
      leadingIconWidget: HugeIcon(
        icon: HugeIcons.strokeRoundedCalendar04,
        size: IconSizes.small,
        color: colors.textLight,
      ),
      title: DateFormat.yMMMEd(
        Localizations.localeOf(context).languageCode,
      ).format(dateTime),
      subtitleSection: [
        Text(
          getTimeIn12hrFormat(dateTime),
          style: TextStyles.mini.copyWith(color: colors.textLight),
        ),
      ],
      useMenuStyle: true,
    );
  }
}
