import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:exif_reader/exif_reader.dart";
import "package:flutter/material.dart";
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/module/metadata/exif.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/viewer/file_details/albums_item_widget.dart";
import "package:photos/ui/viewer/file_details/creation_time_item_widget.dart";
import 'package:photos/ui/viewer/file_details/exif_item_widgets.dart';
import "package:photos/ui/viewer/file_details/file_info_faces_item_widget.dart";
import "package:photos/ui/viewer/file_details/file_properties_item_widget.dart";
import "package:photos/ui/viewer/file_details/location_tags_widget.dart";

class FileDetailsWidget extends StatefulWidget {
  final EnteFile file;
  final ScrollController? scrollController;

  const FileDetailsWidget(this.file, {this.scrollController, super.key});

  @override
  State<FileDetailsWidget> createState() => _FileDetailsWidgetState();
}

class _FileDetailsWidgetState extends State<FileDetailsWidget> {
  final _exifData = <String, dynamic>{};
  final ValueNotifier<Map<String, IfdTag>?> _exifNotifier = ValueNotifier(null);
  bool showExifListTile = false;

  @override
  void initState() {
    super.initState();
    if (widget.file.isTrash || !shouldReadExif(widget.file)) return;
    getExif(widget.file).catchError((Object _) => <String, IfdTag>{}).then((
      exif,
    ) {
      if (!mounted) return;
      _generateExifForDetails(exif);
      showExifListTile =
          _exifData["focalLength"] != null ||
          _exifData["fNumber"] != null ||
          _exifData["takenOnDevice"] != null ||
          _exifData["exposureTime"] != null ||
          _exifData["ISO"] != null;
      _exifNotifier.value = exif;
    });
  }

  @override
  void dispose() {
    _exifNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    final caption = file.caption;
    final fileDetailsTiles = <Widget>[
      if (caption != null && caption.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 24),
          child: Text(
            caption,
            style: TextStyles.body.copyWith(
              color: context.componentColors.textLight,
            ),
          ),
        )
      else
        const SizedBox(height: 16),
      MenuGroupComponent(
        items: [
          CreationTimeItem(file),
          ValueListenableBuilder(
            valueListenable: _exifNotifier,
            builder: (context, _, _) =>
                FilePropertiesItemWidget(file, _exifData),
          ),
          ValueListenableBuilder(
            valueListenable: _exifNotifier,
            builder: (context, _, _) => showExifListTile
                ? BasicExifItemWidget(_exifData)
                : const SizedBox.shrink(),
          ),
        ],
      ),
      const SizedBox(height: Spacing.xxl),
      if (hasGrantedMLConsent) ...[
        FacesItemWidget(file),
        const SizedBox(height: Spacing.xxl),
      ],
      if (file.hasLocation) ...[
        LocationTagsWidget(file),
        const SizedBox(height: Spacing.xxl),
      ],
      if (!file.isTrash) ...[
        AlbumsItemWidget(file),
        const SizedBox(height: Spacing.xxl),
      ],
      if (shouldReadExif(file) && !file.isTrash) ...[
        MenuGroupComponent(
          items: [
            ValueListenableBuilder(
              valueListenable: _exifNotifier,
              builder: (context, _, _) =>
                  AllExifItemWidget(file, _exifNotifier.value),
            ),
          ],
        ),
        const SizedBox(height: Spacing.xxl),
      ],
    ];

    return SafeArea(
      top: false,
      child: Scrollbar(
        thickness: 4,
        radius: const Radius.circular(2),
        thumbVisibility: true,
        child: Padding(
          padding: const EdgeInsets.all(Spacing.xl),
          child: CustomScrollView(
            controller: widget.scrollController,
            physics: const ClampingScrollPhysics(),
            shrinkWrap: true,
            slivers: <Widget>[
              SliverAppBar(
                automaticallyImplyLeading: false,
                backgroundColor: context.componentColors.backgroundBase,
                surfaceTintColor: Colors.transparent,
                primary: false,
                pinned: true,
                centerTitle: false,
                toolbarHeight: 38,
                titleSpacing: 0,
                title: Text(
                  context.strings.details,
                  style: TextStyles.h2.copyWith(
                    color: context.componentColors.textBase,
                  ),
                ),
                actions: [
                  IconButtonComponent(
                    tooltip: context.strings.close,
                    variant: IconButtonComponentVariant.circular,
                    shouldSurfaceExecutionStates: false,
                    icon: const HugeIcon(
                      icon: HugeIcons.strokeRoundedCancel01,
                      size: IconSizes.small,
                    ),
                    onTap: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SliverToBoxAdapter(child: SizedBox(height: Spacing.lg)),
              SliverList(
                delegate: SliverChildBuilderDelegate((context, index) {
                  return fileDetailsTiles[index];
                }, childCount: fileDetailsTiles.length),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _generateExifForDetails(Map<String, IfdTag> exif) {
    if (exif["EXIF FocalLength"] != null) {
      _exifData["focalLength"] = _formatExifRatio(
        exif["EXIF FocalLength"]!.values.toList()[0] as Ratio,
      );
    }

    if (exif["EXIF FNumber"] != null) {
      _exifData["fNumber"] = _formatExifRatio(
        exif["EXIF FNumber"]!.values.toList()[0] as Ratio,
      );
    }
    final imageWidth = _firstPositiveDimensionTag(exif, const [
      "EXIF ExifImageWidth",
      "Image ImageWidth",
    ]);
    final imageLength = _firstPositiveDimensionTag(exif, const [
      "EXIF ExifImageLength",
      "Image ImageLength",
    ]);
    if (imageWidth != null && imageLength != null) {
      _exifData["resolution"] = '$imageWidth x $imageLength';
      final double megaPixels =
          (imageWidth.values.firstAsInt() * imageLength.values.firstAsInt()) /
          1000000;
      final double roundedMegaPixels = (megaPixels * 10).round() / 10.0;
      _exifData['megaPixels'] = roundedMegaPixels;
    }
    if (exif["Image Make"] != null && exif["Image Model"] != null) {
      _exifData["takenOnDevice"] =
          exif["Image Make"].toString() + " " + exif["Image Model"].toString();
    }

    if (exif["EXIF ExposureTime"] != null) {
      _exifData["exposureTime"] = formatExifExposureTime(
        exif["EXIF ExposureTime"]!,
      );
    }
    if (exif["EXIF ISOSpeedRatings"] != null) {
      _exifData['ISO'] = exif["EXIF ISOSpeedRatings"].toString();
    }
  }

  String _formatExifRatio(Ratio ratio) {
    if (ratio.denominator == 0) {
      return ratio.toString();
    }
    final value = ratio.numerator / ratio.denominator;
    return value.toStringAsFixed(2).replaceFirst(RegExp(r"\.?0+$"), "");
  }

  IfdTag? _firstPositiveDimensionTag(
    Map<String, IfdTag> exif,
    List<String> keys,
  ) {
    for (final key in keys) {
      final tag = exif[key];
      if (tag != null && tag.values.firstAsInt() > 0) {
        return tag;
      }
    }
    return null;
  }
}
