import "dart:async";
import "dart:math";
import "dart:typed_data";

import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/cache/thumbnail_in_memory_cache.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/core/exceptions.dart';
import 'package:photos/models/file/extensions/file_props.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/module/download/thumbnail.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/ui/viewer/file/file_icons_widget.dart';
import 'package:photos/ui/viewer/gallery/component/group/type.dart';
import 'package:photos/ui/viewer/gallery/state/gallery_context_state.dart';

class ThumbnailWidget extends StatefulWidget {
  final EnteFile file;
  final BoxFit fit;
  final Alignment alignment;

  final bool rawThumbnail;
  final bool shouldShowLivePhotoOverlay;
  final Duration? diskLoadDeferDuration;
  final int thumbnailSize;
  final bool useRequestedThumbnailSizeForLocalCache;
  final bool useCachedThumbnailAsPlaceholder;
  final bool gaplessPlayback;
  final bool shouldShowFavoriteIcon;
  final Color? placeholderColor;

  final bool shouldShowVideoDuration;
  final bool shouldShowVideoOverlayIcon;
  final VoidCallback? onLoadFailed;

  ThumbnailWidget(
    this.file, {
    Key? key,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.rawThumbnail = false,
    this.shouldShowLivePhotoOverlay = false,
    this.diskLoadDeferDuration,
    this.thumbnailSize = thumbnailSmallSize,
    this.useRequestedThumbnailSizeForLocalCache = false,
    this.useCachedThumbnailAsPlaceholder = false,
    this.gaplessPlayback = false,
    this.shouldShowFavoriteIcon = true,
    this.placeholderColor,
    this.shouldShowVideoDuration = false,
    this.shouldShowVideoOverlayIcon = true,
    this.onLoadFailed,
  }) : super(
         key: key ?? Key(ThumbnailInMemoryLruCache.key(file, thumbnailSize)),
       );

  @override
  State<ThumbnailWidget> createState() => _ThumbnailWidgetState();
}

class _ThumbnailWidgetState extends State<ThumbnailWidget> {
  static final _logger = Logger("ThumbnailWidget");
  int _generation = ThumbnailInMemoryLruCache.generation;
  bool _hasLoadedThumbnail = false;
  bool _isLoadingLocalThumbnail = false;
  ImageProvider? _imageProvider;
  int? optimizedImageHeight;
  int? optimizedImageWidth;
  String? _localThumbnailQueueTaskId;
  static const _maxLocalThumbnailRetries = 8;

  @override
  void initState() {
    super.initState();
    assignOptimizedImageDimensions();
    if (widget.shouldShowFavoriteIcon) {
      LocalOrganizationService.instance.addListener(_organizationChanged);
    }
  }

  void _organizationChanged() {
    if (mounted && widget.shouldShowFavoriteIcon) setState(() {});
  }

  @override
  void dispose() {
    if (widget.shouldShowFavoriteIcon) {
      LocalOrganizationService.instance.removeListener(_organizationChanged);
    }
    final task = _localThumbnailQueueTaskId;
    final size = widget.thumbnailSize;
    super.dispose();
    if (_hasLoadedThumbnail || task == null) return;
    Future.delayed(const Duration(milliseconds: 10), () {
      if (size == thumbnailLargeSize) {
        largeLocalThumbnailQueue.removeTask(task);
      } else if (size == thumbnailSmallSize) {
        smallLocalThumbnailQueue.removeTask(task);
      }
    });
  }

  @override
  void didUpdateWidget(ThumbnailWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.shouldShowFavoriteIcon != oldWidget.shouldShowFavoriteIcon) {
      if (widget.shouldShowFavoriteIcon) {
        LocalOrganizationService.instance.addListener(_organizationChanged);
      } else {
        LocalOrganizationService.instance.removeListener(_organizationChanged);
      }
    }
    if (widget.file.cacheKey() != oldWidget.file.cacheKey() ||
        widget.thumbnailSize != oldWidget.thumbnailSize) {
      _reset();
    }
  }

  static final TaskQueue<String, Uint8List?> smallLocalThumbnailQueue =
      _initSmallQueue();
  static final TaskQueue<String, Uint8List?> largeLocalThumbnailQueue =
      _initLargeQueue();

  static TaskQueue<String, Uint8List?> _initSmallQueue() {
    const maxConcurrent = 15;
    const timeoutSeconds = 60;
    const maxSize = 200;

    _logger.info(
      "Initializing Small Local Thumbnail Queue - "
      "MaxConcurrent: $maxConcurrent, Timeout: ${timeoutSeconds}s, MaxSize: $maxSize",
    );

    return TaskQueue<String, Uint8List?>(
      maxConcurrentTasks: maxConcurrent,
      taskTimeout: const Duration(seconds: timeoutSeconds),
      maxQueueSize: maxSize,
    );
  }

  static TaskQueue<String, Uint8List?> _initLargeQueue() {
    const maxConcurrent = 5;
    const timeoutSeconds = 60;
    const maxSize = 200;

    _logger.info(
      "Initializing Large Local Thumbnail Queue - "
      "MaxConcurrent: $maxConcurrent, Timeout: ${timeoutSeconds}s, MaxSize: $maxSize",
    );

    return TaskQueue<String, Uint8List?>(
      maxConcurrentTasks: maxConcurrent,
      taskTimeout: const Duration(seconds: timeoutSeconds),
      maxQueueSize: maxSize,
    );
  }

  void assignOptimizedImageDimensions() {
    if (widget.file.width == 0 || widget.file.height == 0) {
      return;
    }
    if (widget.file.width < widget.file.height) {
      optimizedImageWidth = widget.thumbnailSize;
    } else {
      optimizedImageHeight = widget.thumbnailSize;
    }
  }

  @override
  Widget build(BuildContext context) {
    _loadLocalImage();
    Widget? image;
    if (_imageProvider != null) {
      image = Image(
        image: _imageProvider!,
        fit: widget.fit,
        alignment: widget.alignment,
        gaplessPlayback:
            widget.gaplessPlayback || widget.useCachedThumbnailAsPlaceholder,
      );
    }
    if (widget.rawThumbnail) {
      return image ?? ThumbnailPlaceHolder(color: widget.placeholderColor);
    }
    final galleryContext = GalleryContextState.of(context);
    // todo: [2ndJuly22] pref-review if the content Widget which depends on
    // thumbnail fetch logic should be part of separate stateFull widget.
    // If yes, parent thumbnail widget can be stateless
    Widget? content;
    if (image != null) {
      final List<Widget> contentChildren = [image];
      if (widget.shouldShowFavoriteIcon &&
          LocalOrganizationService.instance.isFavorite(widget.file)) {
        contentChildren.add(const FavoriteOverlayIcon());
      }

      if (widget.file.fileType != FileType.video &&
          widget.shouldShowLivePhotoOverlay &&
          widget.file.isLiveOrMotionPhoto) {
        contentChildren.add(const LivePhotoOverlayIcon());
      }
      content = contentChildren.length == 1
          ? contentChildren.first
          : Stack(fit: StackFit.expand, children: contentChildren);
    }
    final List<Widget> viewChildren = [
      ThumbnailPlaceHolder(color: widget.placeholderColor),
      content ?? const SizedBox(),
    ];
    if (!widget.rawThumbnail && widget.file.fileType == FileType.video) {
      if (widget.shouldShowVideoDuration) {
        viewChildren.add(VideoOverlayDuration(duration: widget.file.duration));
      } else if (widget.shouldShowVideoOverlayIcon) {
        viewChildren.add(const VideoOverlayIcon());
      }
    }

    if (widget.file.isTrash) {
      viewChildren.add(TrashedFileOverlayText(widget.file.asTrashFile!));
    } else if (galleryContext?.type == GroupType.size) {
      viewChildren.add(FileSizeOverlayText(widget.file));
    } else if (widget.file.debugCaption != null) {
      viewChildren.add(FileOverlayText(widget.file.debugCaption!));
    }
    if (localSettings.showLocalIDOverThumbnails &&
        widget.file.localID != null) {
      viewChildren.add(
        Positioned(
          bottom: 4,
          left: 4,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            decoration: BoxDecoration(
              color: const Color.fromRGBO(0, 0, 0, 0.8),
              borderRadius: BorderRadius.circular(4),
            ),
            child: FittedBox(
              child: Text(
                "${widget.file.localID}",
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: viewChildren,
    );
  }

  void _loadLocalImage() {
    if (_generation != ThumbnailInMemoryLruCache.generation) {
      _generation = ThumbnailInMemoryLruCache.generation;
      _reset();
    }
    if (!_hasLoadedThumbnail && !_isLoadingLocalThumbnail) {
      _isLoadingLocalThumbnail = true;
      final cached =
          ThumbnailInMemoryLruCache.get(widget.file, widget.thumbnailSize) ??
          (!widget.useRequestedThumbnailSizeForLocalCache &&
                  widget.thumbnailSize != thumbnailSmallSize
              ? ThumbnailInMemoryLruCache.get(widget.file, thumbnailSmallSize)
              : null);
      if (cached != null) {
        final imageProvider = Image.memory(
          cached,
          cacheHeight: optimizedImageHeight,
          cacheWidth: optimizedImageWidth,
        ).image;
        _cacheAndRender(imageProvider);
        return;
      }
      if (widget.useCachedThumbnailAsPlaceholder &&
          widget.thumbnailSize != thumbnailSmallSize) {
        final preview = ThumbnailInMemoryLruCache.get(
          widget.file,
          thumbnailSmallSize,
        );
        if (preview != null) {
          _imageProvider = Image.memory(
            preview,
            cacheWidth: optimizedImageWidth == null ? null : thumbnailSmallSize,
            cacheHeight: optimizedImageHeight == null
                ? null
                : thumbnailSmallSize,
          ).image;
        }
      }
      if (widget.diskLoadDeferDuration != null) {
        Future.delayed(widget.diskLoadDeferDuration!, () {
          if (mounted) {
            _getThumbnailFromDisk();
          }
        });
      } else {
        _getThumbnailFromDisk();
      }
    }
  }

  Future<void> _getThumbnailFromDisk() async {
    final file = widget.file;
    final generation = _generation;
    final key = file.cacheKey();
    bool current() =>
        mounted && generation == _generation && widget.file.cacheKey() == key;
    try {
      final thumbData = await _loadWithRetry();
      if (!current()) return;
      if (thumbData == null) {
        widget.onLoadFailed?.call();
        return;
      }
      final imageProvider = Image.memory(
        thumbData,
        cacheHeight: optimizedImageHeight,
        cacheWidth: optimizedImageWidth,
      ).image;
      _cacheAndRender(imageProvider);
    } on WidgetUnmountedException {
      return;
    } catch (e) {
      _logger.warning(
        "Could not load thumbnail from disk for localID: ${file.localID}",
        e,
      );
      if (current()) widget.onLoadFailed?.call();
    } finally {
      // Allow a later rebuild to retry without triggering a retry loop.
      if (current()) _isLoadingLocalThumbnail = false;
    }
  }

  Future<Uint8List?> _loadWithRetry() async {
    int retryAttempts = 0;
    while (retryAttempts <= _maxLocalThumbnailRetries) {
      try {
        return await _getLocalThumbnailUsingHeapPriorityQueue();
      } catch (e) {
        if (e is! TaskQueueTimeoutException &&
            e is! TaskQueueOverflowException &&
            e is! TaskQueueCancelledException) {
          rethrow;
        }
        if (!mounted) {
          throw WidgetUnmountedException(
            "Thumbnail loading cancelled: widget unmounted",
          );
        }

        retryAttempts++;
        final backoff = Duration(
          milliseconds: 100 * pow(2, retryAttempts).toInt(),
        );
        if (retryAttempts <= _maxLocalThumbnailRetries) {
          _logger.warning(
            "Error getting local thumbnail for ${widget.file.displayName} (localID: ${widget.file.localID}) due to ${e.runtimeType}, retrying (attempt $retryAttempts) in ${backoff.inMilliseconds} ms",
            e,
          );
          await Future.delayed(backoff);
        } else {
          rethrow;
        }
      }
    }

    return null;
  }

  Future<Uint8List?> _getLocalThumbnailUsingHeapPriorityQueue() async {
    final file = widget.file;
    if (file.localID == null) return null;
    final size = widget.thumbnailSize;
    assert(size == thumbnailSmallSize || size == thumbnailLargeSize);
    final queue = size == thumbnailLargeSize
        ? largeLocalThumbnailQueue
        : smallLocalThumbnailQueue;
    final key = ThumbnailInMemoryLruCache.key(file, size);
    _localThumbnailQueueTaskId = '${ThumbnailInMemoryLruCache.generation}:$key';
    return queue.runTask(
      _localThumbnailQueueTaskId!,
      () => getThumbnailFromLocal(file, size: size),
    );
  }

  void _cacheAndRender(ImageProvider<Object> imageProvider) {
    if (mounted) {
      setState(() {
        _imageProvider = imageProvider;
        _hasLoadedThumbnail = true;
      });
      precacheImage(imageProvider, context);
    }
  }

  void _reset() {
    _hasLoadedThumbnail = false;
    _isLoadingLocalThumbnail = false;
    _imageProvider = null;
  }
}
