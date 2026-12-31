import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/material.dart";
import 'package:path/path.dart' as path;
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import "package:photos/module/download/file.dart";
import "package:photos/module/metadata/exif.dart";
import "package:photos/ui/components/info_item_widget.dart";
import "package:photos/utils/image_util.dart";

class FilePropertiesItemWidget extends StatelessWidget {
  final EnteFile file;
  final Map<String, dynamic> exifData;
  const FilePropertiesItemWidget(this.file, this.exifData, {super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return InfoItemWidget(
      key: const ValueKey("File properties"),
      leadingIconWidget: HugeIcon(
        icon: shouldReadExif(file)
            ? HugeIcons.strokeRoundedImage01
            : HugeIcons.strokeRoundedVideo02,
        size: IconSizes.small,
        color: colors.textLight,
      ),
      title:
          path.basenameWithoutExtension(file.displayName) +
          path.extension(file.displayName).toUpperCase(),
      subtitleSection: _subTitleSection(context),
      useMenuStyle: true,
    );
  }

  Future<List<Widget>> _subTitleSection(BuildContext context) async {
    final textStyle = TextStyles.mini.copyWith(
      color: context.componentColors.textLight,
    );
    final StringBuffer dimString = StringBuffer();
    int? width;
    int? height;
    if (file.hasDimensions) {
      width = file.width;
      height = file.height;
    } else if (shouldReadExif(file)) {
      // EXIF dimensions can be stale after edits. Read the current local file.
      try {
        final localFile = await getFile(file);
        final decoded = localFile != null
            ? await getImageDimensions(imagePath: localFile.path)
            : null;
        if (decoded != null) {
          width = decoded.width;
          height = decoded.height;
        }
      } catch (_) {}
    }
    if (width != null && height != null && width != 0 && height != 0) {
      final double megaPixels = (width * height) / 1000000;
      final double roundedMegaPixels = (megaPixels * 10).round() / 10.0;
      dimString.write('${roundedMegaPixels.toStringAsFixed(1)}MP   ');
      dimString.write('$width x $height');
    } else if (exifData["resolution"] != null &&
        exifData["megaPixels"] != null) {
      dimString.write('${exifData["megaPixels"]}MP   ');
      dimString.write('${exifData["resolution"]}');
    }
    final subSectionWidgets = <Widget>[];

    if (dimString.isNotEmpty) {
      subSectionWidgets.add(Text(dimString.toString(), style: textStyle));
    }

    final fileSize =
        file.fileSize ?? await getFile(file).then((f) => f?.length());

    if (fileSize != null) {
      subSectionWidgets.add(Text(formatBytes(fileSize), style: textStyle));
    }

    if (file.fileType == FileType.video) {
      final duration = file.duration ?? 0;
      if (duration != 0) {
        subSectionWidgets.add(
          Text(secondsToHHMMSS(duration), style: textStyle),
        );
      } else {
        final asset = await file.getAsset;
        subSectionWidgets.add(
          Text(
            asset?.videoDuration.toString().split(".")[0] ?? "",
            style: textStyle,
          ),
        );
      }
    }

    return subSectionWidgets;
  }
}
