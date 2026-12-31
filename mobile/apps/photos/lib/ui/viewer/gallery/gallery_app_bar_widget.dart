import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import "package:photos/core/constants.dart";
import 'package:photos/core/event_bus.dart';
import "package:photos/events/magic_sort_change_event.dart";
import "package:photos/models/file/file.dart";
import 'package:photos/models/gallery_type.dart';
import 'package:photos/models/selected_files.dart';
import "package:photos/theme/ente_theme.dart";
import 'package:photos/ui/notification/toast.dart';
import "package:photos/ui/viewer/album_slideshow/album_slideshow.dart";
import "package:photos/ui/viewer/gallery/component/album_cover_app_bar.dart";
import "package:photos/ui/viewer/gallery/gallery.dart" show GalleryLoader;
import "package:photos/ui/viewer/gallery/gallery_app_bar_config.dart";
import "package:photos/ui/viewer/gallery/hooks/album_sort_sheet.dart";
import 'package:photos/utils/dialog_util.dart';

class GalleryAppBarWidget extends StatefulWidget {
  static const double toolbarHeight = kToolbarHeight;
  static const double _sliverExpandedHeight = 92.0;

  static Color backgroundColor(BuildContext context) {
    return getEnteColorScheme(context).backgroundColour;
  }

  static GalleryAppBarConfig sliverConfig(
    GalleryType type,
    String? title,
    SelectedFiles selectedFiles, {
    String? subtitle,
    GalleryLoader? folderLoader,
    EnteFile? cover,
    Widget? coverWidget,
    List<Widget> Function({required bool onCover, Color? foregroundColor})?
    actionsBuilder,
    String? coverHeroTag,
    Key? coverAppBarKey,
    List<EnteFile>? files,
    MagicSortType magicSortType = MagicSortType.mostRelevant,
    PreferredSizeWidget? bottom,
  }) {
    assert(cover == null || folderLoader != null || files != null);
    return GalleryAppBarConfig(
      extendBodyForCollapse:
          (cover != null || coverWidget != null) && bottom == null,
      sliverBuilder: (_) => GalleryAppBarWidget._(
        type,
        title,
        selectedFiles,
        subtitle: subtitle,
        folderLoader: folderLoader,
        cover: cover,
        coverWidget: coverWidget,
        actionsBuilder: actionsBuilder,
        coverHeroTag: coverHeroTag,
        coverAppBarKey: coverAppBarKey,
        files: files,
        magicSortType: magicSortType,
        bottom: bottom,
      ),
      geometryBuilder: (context) => _resolveSliverGeometry(
        context,
        subtitle: subtitle,
        bottomHeight: bottom?.preferredSize.height,
        hasCover: cover != null || coverWidget != null,
      ),
    );
  }

  static HeaderAppBarGeometry _resolveSliverGeometry(
    BuildContext context, {
    String? subtitle,
    double? bottomHeight,
    required bool hasCover,
  }) {
    final hasCustomBottom = bottomHeight != null;
    if (hasCover && !hasCustomBottom) {
      return AlbumCoverAppBar.resolveGeometry(
        context,
        collapsedHeight: toolbarHeight,
        bottomHeight: 0,
      );
    }
    return SliverAppBarComponent.resolveGeometry(
      context,
      subtitle: subtitle,
      expandedHeight: _sliverExpandedHeight,
      collapsedHeight: toolbarHeight,
      titleBuilderHeight: null,
      bottomHeight: bottomHeight ?? 0,
    );
  }

  final GalleryType type;
  final String? title;
  final String? subtitle;
  final SelectedFiles selectedFiles;
  final GalleryLoader? folderLoader;
  final EnteFile? cover;
  final Widget? coverWidget;
  final List<Widget> Function({required bool onCover, Color? foregroundColor})?
  actionsBuilder;
  final String? coverHeroTag;
  final Key? coverAppBarKey;
  final List<EnteFile>? files;
  final MagicSortType magicSortType;
  final PreferredSizeWidget? bottom;

  const GalleryAppBarWidget._(
    this.type,
    this.title,
    this.selectedFiles, {
    this.subtitle,
    this.folderLoader,
    this.cover,
    this.coverWidget,
    this.actionsBuilder,
    this.coverHeroTag,
    this.coverAppBarKey,
    this.files,
    required this.magicSortType,
    this.bottom,
  });

  @override
  State<GalleryAppBarWidget> createState() => _GalleryAppBarWidgetState();
}

class _GalleryAppBarWidgetState extends State<GalleryAppBarWidget> {
  final _logger = Logger("GalleryAppBar");
  String get _appBarTitle => widget.title ?? "";

  @override
  void initState() {
    super.initState();
    widget.selectedFiles.addListener(_onSelectionChanged);
  }

  @override
  void dispose() {
    widget.selectedFiles.removeListener(_onSelectionChanged);
    super.dispose();
  }

  void _onSelectionChanged() => setState(() {});

  @override
  Widget build(BuildContext context) {
    if (widget.type == GalleryType.homepage) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    if ((widget.cover != null || widget.coverWidget != null) &&
        widget.bottom == null) {
      return _albumCoverAppBar();
    }
    return _GallerySliverAppBar(
      title: _appBarTitle,
      subtitle: widget.subtitle,
      actions: _getDefaultActions(context, onCover: false),
      bottom: widget.bottom,
    );
  }

  Widget _albumCoverAppBar() {
    final strings = context.strings;
    return AlbumCoverAppBar(
      key: widget.coverAppBarKey,
      cover: widget.cover,
      coverWidget: widget.coverWidget,
      subtitle: widget.subtitle,
      heroTag: widget.coverHeroTag,
      title: _appBarTitle,
      backgroundColor: GalleryAppBarWidget.backgroundColor(context),
      collapsedHeight: GalleryAppBarWidget.toolbarHeight,
      actionsBuilder: (foregroundColor) => _getDefaultActions(
        context,
        onCover: true,
        foregroundColor: foregroundColor,
      ),
      coverActions: [
        if (widget.selectedFiles.files.isEmpty) ...[
          AlbumCoverActionButton(
            icon: HugeIcons.strokeRoundedPlay,
            tooltip: strings.slideshow,
            onTap: _startAlbumSlideshow,
          ),
        ],
      ],
    );
  }

  List<Widget> _getDefaultActions(
    BuildContext context, {
    required bool onCover,
    Color? foregroundColor,
  }) {
    if (widget.selectedFiles.files.isNotEmpty) return [];
    if (widget.actionsBuilder != null) {
      return widget.actionsBuilder!(
        onCover: onCover,
        foregroundColor: foregroundColor,
      );
    }
    final List<Widget> actions = <Widget>[];
    final iconButtonVariant = onCover
        ? IconButtonComponentVariant.unfilled
        : IconButtonComponentVariant.primary;

    final strings = context.strings;
    if (widget.type == GalleryType.magic) {
      actions.add(
        IconButtonComponent(
          tooltip: strings.sort,
          icon: HugeIcon(
            icon: HugeIcons.strokeRoundedFilterHorizontal,
            color: foregroundColor,
          ),
          variant: iconButtonVariant,
          size: onCover ? kMinInteractiveDimension : 36,
          iconSize: onCover ? IconSizes.medium : IconSizes.small,
          shouldSurfaceExecutionStates: false,
          onTap: () async {
            final sortType = await showMagicSortSheet(
              context,
              sortType: widget.magicSortType,
            );
            if (mounted &&
                sortType != null &&
                sortType != widget.magicSortType) {
              Bus.instance.fire(MagicSortChangeEvent(sortType));
            }
          },
        ),
      );
    }

    if (!onCover && widget.folderLoader != null) {
      actions.add(
        IconButtonComponent(
          tooltip: strings.slideshow,
          icon: const HugeIcon(icon: HugeIcons.strokeRoundedPlay),
          onTap: _startAlbumSlideshow,
        ),
      );
    }
    return actions;
  }

  Future<void> _startAlbumSlideshow() async {
    final dialog = createProgressDialog(context, context.strings.pleaseWait);
    await dialog.show();
    List<EnteFile>? galleryFiles;
    try {
      galleryFiles = await _loadAllGalleryFiles();
    } catch (e, s) {
      _logger.severe("Failed to load files for album slideshow", e, s);
    } finally {
      await dialog.hide();
    }
    if (!mounted) return;
    if (galleryFiles == null) {
      showToast(context, context.strings.somethingWentWrong);
      return;
    }

    await showAlbumSlideshow(context, files: galleryFiles, title: _appBarTitle);
  }

  Future<List<EnteFile>?> _loadAllGalleryFiles() async {
    if (widget.files != null) {
      return widget.files!;
    }

    final folderLoader = widget.folderLoader;
    if (folderLoader != null) {
      final filesResult = await folderLoader(
        galleryLoadStartTime,
        galleryLoadEndTime,
      );
      return filesResult.files;
    }
    return null;
  }
}

class _GallerySliverAppBar extends StatelessWidget {
  const _GallerySliverAppBar({
    required this.title,
    this.subtitle,
    required this.actions,
    this.bottom,
  });

  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final PreferredSizeWidget? bottom;

  @override
  Widget build(BuildContext context) {
    return SliverAppBarComponent(
      title: title,
      subtitle: subtitle,
      actions: actions,
      bottom: bottom,
      expandedHeight: GalleryAppBarWidget._sliverExpandedHeight,
      collapsedHeight: GalleryAppBarWidget.toolbarHeight,
      backgroundColor: GalleryAppBarWidget.backgroundColor(context),
    );
  }
}
