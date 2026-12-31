import 'dart:async';
import "dart:math";

import "package:ente_components/ente_components.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:ente_ui/components/loading_widget.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/device_files_db.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/backup_folders_updated_event.dart';
import 'package:photos/events/event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/device_collection.dart';
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/collections/device/device_folder_list_item.dart";
import "package:photos/ui/collections/device/device_folder_row_item.dart";
import 'package:photos/ui/components/thumbnail_list_item.dart';
import "package:photos/ui/tabs/albums/empty_states/on_device_empty_state.dart";
import 'package:photos/ui/viewer/gallery/empty_state.dart';
import "package:photos/utils/device_collection_sort_util.dart";

class DeviceFolderVerticalGridSliver extends StatefulWidget {
  final String searchQuery;
  final AlbumViewType albumViewType;
  final AlbumSortKey sortKey;
  final AlbumSortDirection sortDirection;
  final bool showEmptyState;
  final Stream<Event>? refreshEvents;
  final double topPadding;
  final double bottomPadding;
  final Widget? sectionHeader;
  final Widget? emptyStateSliver;
  final Widget Function(double? sideOfThumbnail)? leadingItemBuilder;
  final Future<List<DeviceCollection>> Function()? loadCollections;
  final Widget Function(DeviceCollection collection, double radius)?
  coverBuilder;
  final void Function(DeviceCollection collection)? onOpen;
  final bool isActive;
  final bool Function(DeviceCollection collection, String query)? matchesQuery;
  final Widget Function(Object error, VoidCallback retry)? errorBuilder;

  const DeviceFolderVerticalGridSliver({
    required this.searchQuery,
    this.albumViewType = AlbumViewType.grid,
    this.sortKey = AlbumSortKey.newestPhoto,
    this.sortDirection = AlbumSortDirection.ascending,
    this.showEmptyState = true,
    this.refreshEvents,
    this.topPadding = 16,
    this.bottomPadding = 200,
    this.sectionHeader,
    this.emptyStateSliver,
    this.leadingItemBuilder,
    this.loadCollections,
    this.coverBuilder,
    this.onOpen,
    this.isActive = true,
    this.matchesQuery,
    this.errorBuilder,
    super.key,
  });

  @override
  State<DeviceFolderVerticalGridSliver> createState() =>
      _DeviceFolderVerticalGridViewBodyState();
}

class _DeviceFolderVerticalGridViewBodyState
    extends State<DeviceFolderVerticalGridSliver>
    with WidgetsBindingObserver {
  static List<DeviceCollection>? _cachedDeviceCollections;

  StreamSubscription<Event>? _refreshEvents;
  StreamSubscription<LocalPhotosUpdatedEvent>? _localFilesSubscription;
  Future<List<DeviceCollection>>? _deviceCollectionsFuture;
  bool _loading = false;
  bool _refreshPending = false;
  final logger = Logger((_DeviceFolderVerticalGridViewBodyState).toString());
  final _debouncer = Debouncer(
    const Duration(milliseconds: 1500),
    executionInterval: const Duration(seconds: 4),
  );
  static const maxThumbnailWidth = 224.0;
  static const horizontalPadding = 16.0;
  static const crossAxisSpacing = 8.0;
  static const listItemSpacing = 8.0;
  static const _thumbnailToTextSpacing = 8.0;
  static const _titleToSubtitleSpacing = 4.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.isActive) _deviceCollectionsFuture = _loadDeviceCollections();
    _refreshEvents =
        (widget.refreshEvents ?? Bus.instance.on<BackupFoldersUpdatedEvent>())
            .listen(
              (_) => _debouncer.run(() async => _refreshDeviceCollections()),
            );
    _localFilesSubscription = Bus.instance
        .on<LocalPhotosUpdatedEvent>()
        .where((event) => event.affectsFolderCovers)
        .listen((_) => _debouncer.run(() async => _refreshDeviceCollections()));
  }

  Future<List<DeviceCollection>> _loadDeviceCollections() async {
    _loading = true;
    try {
      if (widget.loadCollections != null) {
        return await widget.loadCollections!();
      }
      final deviceCollections = await FilesDB.instance.getDeviceCollections(
        includeCoverThumbnail: true,
      );
      _cachedDeviceCollections = deviceCollections;
      return deviceCollections;
    } finally {
      _loading = false;
      if (_refreshPending && mounted) {
        _refreshPending = false;
        scheduleMicrotask(_refreshDeviceCollections);
      }
    }
  }

  @override
  void didUpdateWidget(DeviceFolderVerticalGridSliver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive &&
        !oldWidget.isActive &&
        (_deviceCollectionsFuture == null || _refreshPending)) {
      _refreshDeviceCollections();
    }
  }

  void _refreshDeviceCollections() {
    if (!mounted) {
      return;
    }
    if (!widget.isActive || _loading) {
      _refreshPending = true;
      return;
    }
    _refreshPending = false;
    setState(() {
      _deviceCollectionsFuture = _loadDeviceCollections();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshDeviceCollections();
  }

  @override
  Widget build(BuildContext context) {
    if (_deviceCollectionsFuture == null) return const SliverToBoxAdapter();
    return FutureBuilder<List<DeviceCollection>>(
      future: _deviceCollectionsFuture,
      initialData: widget.loadCollections == null
          ? _cachedDeviceCollections
          : null,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          List<DeviceCollection> deviceCollections = snapshot.data!.toList();
          final hasDeviceCollections = deviceCollections.isNotEmpty;
          if (widget.searchQuery.trim().isNotEmpty) {
            final String query = widget.searchQuery.trim().toLowerCase();
            deviceCollections = deviceCollections
                .where(
                  (deviceCollection) =>
                      widget.matchesQuery?.call(deviceCollection, query) ??
                      deviceCollection.name.toLowerCase().contains(query),
                )
                .toList();
          }
          sortDeviceCollections(
            deviceCollections,
            widget.sortKey,
            widget.sortDirection,
          );

          if (deviceCollections.isEmpty && widget.leadingItemBuilder == null) {
            if (widget.emptyStateSliver != null) {
              return widget.emptyStateSliver!;
            }
            return widget.showEmptyState
                ? SliverFillRemaining(
                    child: !hasDeviceCollections
                        ? const OnDeviceEmptyState()
                        : Padding(
                            padding: const EdgeInsets.all(22),
                            child: EmptyState(
                              text: context.strings.noResultsFound,
                            ),
                          ),
                  )
                : const SliverToBoxAdapter(child: SizedBox.shrink());
          }

          final contentSliver = widget.albumViewType == AlbumViewType.grid
              ? _buildGridView(context, deviceCollections)
              : _buildListView(deviceCollections);
          if (widget.sectionHeader == null) {
            return contentSliver;
          }
          return SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(child: widget.sectionHeader!),
              contentSliver,
            ],
          );
        } else if (snapshot.hasError) {
          logger.severe("failed to load device gallery", snapshot.error);
          if (widget.errorBuilder != null) {
            return widget.errorBuilder!(
              snapshot.error!,
              _refreshDeviceCollections,
            );
          }
          return widget.showEmptyState
              ? SliverFillRemaining(
                  child: Center(
                    child: Text(context.strings.failedToLoadAlbums),
                  ),
                )
              : const SliverToBoxAdapter(child: SizedBox.shrink());
        } else {
          return widget.showEmptyState
              ? const SliverFillRemaining(child: EnteLoadingWidget())
              : const SliverToBoxAdapter(child: SizedBox.shrink());
        }
      },
    );
  }

  Widget _buildGridView(
    BuildContext context,
    List<DeviceCollection> deviceCollections,
  ) {
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final int albumsCountInCrossAxis = max(screenWidth ~/ maxThumbnailWidth, 3);

    final double totalCrossAxisSpacing =
        (albumsCountInCrossAxis - 1) * crossAxisSpacing;
    final double sideOfThumbnail =
        (screenWidth - totalCrossAxisSpacing - horizontalPadding) /
        albumsCountInCrossAxis;
    final double gridItemTextHeight = _gridItemTextHeight(context);
    final leading = widget.leadingItemBuilder;

    return SliverPadding(
      padding: EdgeInsets.only(
        top: widget.topPadding,
        left: horizontalPadding / 2,
        right: horizontalPadding / 2,
        bottom: widget.bottomPadding,
      ),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: albumsCountInCrossAxis,
          mainAxisSpacing: 24,
          crossAxisSpacing: crossAxisSpacing,
          childAspectRatio:
              sideOfThumbnail / (sideOfThumbnail + gridItemTextHeight),
        ),
        delegate: SliverChildBuilderDelegate((BuildContext context, int index) {
          if (leading != null && index == 0) return leading(sideOfThumbnail);
          final deviceCollection =
              deviceCollections[leading == null ? index : index - 1];
          return DeviceFolderRowItem(
            deviceCollection,
            sideOfThumbnail: sideOfThumbnail,
            coverWidget: widget.coverBuilder?.call(deviceCollection, 20),
            onTap: widget.onOpen == null
                ? null
                : () => widget.onOpen!(deviceCollection),
          );
        }, childCount: deviceCollections.length + (leading == null ? 0 : 1)),
      ),
    );
  }

  Widget _buildListView(List<DeviceCollection> deviceCollections) {
    final leading = widget.leadingItemBuilder;
    return SliverPadding(
      padding: EdgeInsets.only(
        top: widget.topPadding,
        left: 8,
        right: 8,
        bottom: widget.bottomPadding,
      ),
      sliver: SliverList.builder(
        itemBuilder: (context, index) {
          final folder = leading != null && index == 0
              ? null
              : deviceCollections[leading == null ? index : index - 1];
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: listItemSpacing / 2),
            child: folder == null
                ? leading!(null)
                : DeviceFolderListItem(
                    folder,
                    coverWidget: widget.coverBuilder?.call(
                      folder,
                      ThumbnailListItem.defaultLeadingRadius,
                    ),
                    onTap: widget.onOpen == null
                        ? null
                        : () => widget.onOpen!(folder),
                  ),
          );
        },
        itemCount: deviceCollections.length + (leading == null ? 0 : 1),
      ),
    );
  }

  double _gridItemTextHeight(BuildContext context) {
    final textScaler = MediaQuery.textScalerOf(context);
    return (_thumbnailToTextSpacing +
            _scaledLineHeight(textScaler, TextStyles.body) +
            _titleToSubtitleSpacing +
            _scaledLineHeight(textScaler, TextStyles.mini))
        .ceilToDouble();
  }

  double _scaledLineHeight(TextScaler textScaler, TextStyle style) {
    final fontSize = style.fontSize ?? 14;
    return textScaler.scale(fontSize) * (style.height ?? 1);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refreshEvents?.cancel();
    _localFilesSubscription?.cancel();
    _debouncer.cancelDebounceTimer();
    super.dispose();
  }
}
