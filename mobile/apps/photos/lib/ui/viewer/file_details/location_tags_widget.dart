import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/models/file/file.dart";

/// Show the original EXIF coordinates without requesting map tiles or sending
/// the position to an external map application. Place search uses local data.
class LocationTagsWidget extends StatelessWidget {
  const LocationTagsWidget(this.file, {super.key});
  final EnteFile file;

  @override
  Widget build(BuildContext context) {
    final location = file.location;
    if (location == null ||
        location.latitude == null ||
        location.longitude == null) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.strings.location, style: TextStyles.h2),
        const SizedBox(height: Spacing.lg),
        SelectableText("${location.latitude}, ${location.longitude}"),
      ],
    );
  }
}
