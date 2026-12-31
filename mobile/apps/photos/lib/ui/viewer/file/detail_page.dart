import "dart:async";
import "dart:io";
import "dart:math";

import "package:ente_components/ente_components.dart"
    show TextStyles, IconSizes, ThemeContext;
import "package:ente_components/hugeicons.dart";
import 'package:ente_lock_screen/local_authentication_service.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart";
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import "package:flutter_svg/flutter_svg.dart";
import 'package:logging/logging.dart';
import 'package:photos/core/constants.dart';
import "package:photos/core/event_bus.dart";
import "package:photos/events/details_sheet_event.dart";
import "package:photos/events/guest_view_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/pause_video_event.dart";
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/models/file/file_type.dart";
import "package:photos/models/gallery_type.dart";
import "package:photos/models/selected_files.dart";
import 'package:photos/module/download/file.dart';
import "package:photos/module/download/thumbnail.dart";
import "package:photos/service_locator.dart";
import "package:photos/states/detail_page_state.dart";
import "package:photos/theme/colors.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/actions/file/file_actions.dart";
import "package:photos/ui/common/fast_scroll_physics.dart";
import 'package:photos/ui/notification/toast.dart';
import "package:photos/ui/tools/editor/image_editor/image_editor_page.dart";
import "package:photos/ui/tools/editor/video_editor_page.dart";
import "package:photos/ui/viewer/file/details_sheet_pager.dart";
import "package:photos/ui/viewer/file/file_app_bar.dart";
import "package:photos/ui/viewer/file/file_bottom_bar.dart";
import "package:photos/ui/viewer/file/file_viewer_filmstrip_coordinator.dart";
import "package:photos/ui/viewer/file/file_viewer_image_page_readiness.dart";
import 'package:photos/ui/viewer/file/file_widget.dart';
import "package:photos/ui/viewer/file/gallery_file_viewer_filmstrip.dart";
import "package:photos/ui/viewer/file/image_zoom/viewer_jpeg_image.dart";
import "package:photos/ui/viewer/file/ocr/inline_text_detection.dart";
import "package:photos/ui/viewer/file/panorama_viewer_screen.dart";
import "package:photos/ui/viewer/file/pip/pip_action.dart";
import "package:photos/ui/viewer/file/qr_code_detection_helper.dart";
import "package:photos/ui/viewer/file/qr_code_highlight_overlay.dart";
import "package:photos/ui/viewer/file/video_control/gallery_video_controls.dart";
import 'package:photos/utils/dialog_util.dart';

const _galleryBottomBarHeight = 60.0;
const _galleryCaptionGap = 12.0;
const _galleryCaptionLineHeight = 16.0;
const _galleryCaptionScrimTopPadding = 12.0;

enum DetailPageMode { minimalistic, full, selection }

class DetailPageConfiguration {
  final List<EnteFile> files;
  final int selectedIndex;
  final String tagPrefix;
  final SelectionIdentities? guestIdentities;
  final DetailPageMode mode;
  final bool showEditAction;
  final bool showGalleryFilmstrip;
  final int? selectionLimit;
  final GalleryType? galleryType;
  final FutureOr<void> Function(BuildContext context)? onBackPressed;
  final ValueChanged<EnteFile>? onDismissed;
  final ValueChanged<EnteFile>? onSelectionRemoved;

  final void Function(BuildContext context)? onPageReady;

  DetailPageConfiguration(
    this.files,
    this.selectedIndex,
    this.tagPrefix, {
    this.guestIdentities,
    this.mode = DetailPageMode.full,
    this.showEditAction = true,
    this.showGalleryFilmstrip = false,
    this.selectionLimit = maxPickAssetLimit,
    this.galleryType,
    this.onBackPressed,
    this.onDismissed,
    this.onSelectionRemoved,
    this.onPageReady,
  }) : assert(mode != DetailPageMode.selection || onSelectionRemoved != null);

  DetailPageConfiguration copyWith({
    List<EnteFile>? files,
    int? selectedIndex,
    String? tagPrefix,
    DetailPageMode? mode,
    bool? showEditAction,
    bool? showGalleryFilmstrip,
    int? selectionLimit,
    GalleryType? galleryType,
    FutureOr<void> Function(BuildContext context)? onBackPressed,
    ValueChanged<EnteFile>? onDismissed,
    ValueChanged<EnteFile>? onSelectionRemoved,
    void Function(BuildContext context)? onPageReady,
  }) {
    return DetailPageConfiguration(
      files ?? this.files,
      selectedIndex ?? this.selectedIndex,
      tagPrefix ?? this.tagPrefix,
      guestIdentities: guestIdentities,
      mode: mode ?? this.mode,
      showEditAction: showEditAction ?? this.showEditAction,
      showGalleryFilmstrip: showGalleryFilmstrip ?? this.showGalleryFilmstrip,
      selectionLimit: selectionLimit ?? this.selectionLimit,
      galleryType: galleryType ?? this.galleryType,
      onBackPressed: onBackPressed ?? this.onBackPressed,
      onDismissed: onDismissed ?? this.onDismissed,
      onSelectionRemoved: onSelectionRemoved ?? this.onSelectionRemoved,
      onPageReady: onPageReady ?? this.onPageReady,
    );
  }
}

class DetailPage extends StatefulWidget {
  final DetailPageConfiguration config;
  final Widget? bottomBar;

  const DetailPage(this.config, {super.key, this.bottomBar});

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  final _enableFullScreenNotifier = ValueNotifier(false);
  final _showingThumbnailFallbackNotifier = ValueNotifier<String?>(null);
  final _isZoomedNotifier = ValueNotifier(false);
  final _zoomTransformNotifier = ValueNotifier(ZoomTransform.identity);
  final _bottomControlsAdditionalInsetNotifier = ValueNotifier(0.0);

  @override
  void initState() {
    super.initState();
    _bottomControlsAdditionalInsetNotifier.value =
        shouldShowGalleryFileViewerFilmstrip(
          isEnabled: widget.config.showGalleryFilmstrip,
          isMinimalistic: widget.config.mode == DetailPageMode.minimalistic,
          isGuestView: localSettings.isOnGuestView(),
          itemCount: widget.config.files.length,
        )
        ? GalleryFileViewerFilmstripLayout.compact.additionalBottomInset
        : 0;
  }

  @override
  void dispose() {
    _enableFullScreenNotifier.dispose();
    _showingThumbnailFallbackNotifier.dispose();
    _isZoomedNotifier.dispose();
    _zoomTransformNotifier.dispose();
    _bottomControlsAdditionalInsetNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Keep InheritedDetailPageState above the rebuilding body so its state
    // survives body rebuilds.
    return InheritedDetailPageState(
      enableFullScreenNotifier: _enableFullScreenNotifier,
      showingThumbnailFallbackNotifier: _showingThumbnailFallbackNotifier,
      isZoomedNotifier: _isZoomedNotifier,
      zoomTransformNotifier: _zoomTransformNotifier,
      bottomControlsAdditionalInsetNotifier:
          _bottomControlsAdditionalInsetNotifier,
      child: _Body(widget.config, bottomBar: widget.bottomBar),
    );
  }
}

class _Body extends StatefulWidget {
  final DetailPageConfiguration config;
  final Widget? bottomBar;

  const _Body(this.config, {this.bottomBar});

  @override
  State<_Body> createState() => _BodyState();
}

class _BodyState extends State<_Body> {
  final _logger = Logger("DetailPageState");
  bool _shouldDisableScroll = false;
  List<EnteFile>? _files;
  late PageController _pageController;
  final _selectedIndexNotifier = ValueNotifier(0);
  late final _identities =
      widget.config.guestIdentities ??
      (widget.config.mode == DetailPageMode.selection
          ? null
          : SelectionIdentities.capture(const []));
  late final FileViewerFilmstripCoordinator _filmstripCoordinator;
  late final FileViewerImagePageReadinessRegistration
  _imagePageReadinessRegistration;
  final _inlineTextDetectionController = InlineTextDetectionController();
  bool isGuestView = localSettings.isOnGuestView();
  bool swipeLocked = false;
  late final StreamSubscription<GuestViewEvent> _guestViewEventSubscription;
  late final StreamSubscription<DetailsSheetEvent> _detailsSheetSubscription;
  QrCodeDetectionHelper? _qrHelper;
  final Map<String, File> _renderedFiles = {};
  Size _jpegViewport = Size.zero;
  int _jpegPreloadGeneration = 0;
  int _swipeDirection = 1;
  final _playbackSpeed = ValueNotifier<double>(1.0);
  final Map<EnteFile, int> _fileIndexByIdentity = Map.identity();
  final Map<EnteFile, VideoPipController> _videoPipControllers = Map.identity();
  ValueNotifier<double>? _bottomControlsAdditionalInsetNotifier;
  GalleryFileViewerFilmstripLayout _filmstripLayout =
      GalleryFileViewerFilmstripLayout.compact;

  @override
  void initState() {
    super.initState();
    _files = widget.config.files;
    _rebuildFileIndex();

    final configuredIndex = widget.config.selectedIndex;
    final selectedIndex = _fileAt(configuredIndex) == null
        ? -1
        : configuredIndex;
    _selectedIndexNotifier.value = selectedIndex;
    if (_identities != null) {
      // Only the owner may add identities, including newly saved edits.
      void captureDisplayedFile() {
        if (!isGuestView) _identities.add([?_selectedFile]);
      }

      captureDisplayedFile();
      _selectedIndexNotifier.addListener(captureDisplayedFile);
    }
    _pageController = PageController(initialPage: max(0, selectedIndex));
    _filmstripCoordinator = FileViewerFilmstripCoordinator(
      currentIndex: () => _selectedIndexNotifier.value,
      identityAt: _fileAt,
      jumpToPageImmediately: (index) {
        if (!_pageController.hasClients) return false;
        _pageController.jumpToPage(index);
        return true;
      },
      requestPauseCurrentMedia: () {
        final selectedFile = _selectedFile;
        if (selectedFile?.fileType == FileType.video) {
          Bus.instance.fire(PauseVideoEvent(fileTag: selectedFile!.tag));
        }
      },
      waitsForImageFrame: (identity) =>
          identity is EnteFile &&
          (identity.fileType == FileType.image ||
              identity.fileType == FileType.livePhoto),
    );
    _imagePageReadinessRegistration = _registerImagePageReadiness;
    _guestViewEventSubscription = Bus.instance.on<GuestViewEvent>().listen((
      event,
    ) {
      if (isGuestView == event.isGuestView &&
          swipeLocked == event.swipeLocked) {
        return;
      }
      if (isGuestView != event.isGuestView && _identities != null) {
        _clearZoomStateForSelectedFileChange();
      }
      setState(() {
        isGuestView = event.isGuestView;
        swipeLocked = event.swipeLocked;
      });
      _syncBottomControlsInset();
    });
    _detailsSheetSubscription = Bus.instance.on<DetailsSheetEvent>().listen((
      event,
    ) {
      if (!mounted ||
          !event.moved ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final file = _selectedFile;
      if (file != null && file.localID == event.localID) {
        unawaited(_onFileRemoved(file));
      }
    });
    if (widget.config.mode == DetailPageMode.full) {
      _qrHelper = QrCodeDetectionHelper();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final selectedFile = _selectedFile;
      if (selectedFile == null) {
        Navigator.maybePop(context).ignore();
        return;
      }
      _evaluateQrIfEligible(selectedFile);
      widget.config.onPageReady?.call(context);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _filmstripLayout = GalleryFileViewerFilmstripLayout.fromMediaQuery(
      MediaQuery.of(context),
    );
    _bottomControlsAdditionalInsetNotifier = InheritedDetailPageState.of(
      context,
    ).bottomControlsAdditionalInsetNotifier;
    _syncBottomControlsInset();
  }

  @override
  void dispose() {
    _guestViewEventSubscription.cancel();
    _detailsSheetSubscription.cancel();
    _filmstripCoordinator.dispose();
    for (final controller in _videoPipControllers.values) {
      controller.dispose();
    }
    _pageController.dispose();
    _selectedIndexNotifier.dispose();
    _qrHelper?.dispose();
    _playbackSpeed.dispose();
    super.dispose();

    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(systemNavigationBarColor: Color(0x00010000)),
    );

    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  @override
  Widget build(BuildContext context) {
    final selectedFile = _selectedFile;
    if (selectedFile == null) {
      _logger.warning("Closing detail page without a selected file");
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.maybePop(context).ignore();
        }
      });
      return const Scaffold(backgroundColor: Colors.black);
    }
    _logger.info(
      "Opening " +
          selectedFile.toString() +
          ". " +
          (_selectedIndexNotifier.value + 1).toString() +
          " / " +
          _files!.length.toString() +
          " files .",
    );
    final page = PopScope(
      canPop: !isGuestView,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          final file = _selectedFile;
          if (file != null) widget.config.onDismissed?.call(file);
          return;
        }
        if (isGuestView) {
          final authenticated = await _requestAuthentication();
          if (authenticated) {
            Bus.instance.fire(GuestViewEvent(false, false));
            await localSettings.setOnGuestView(false);
          }
        }
      },
      child: Scaffold(
        extendBody: widget.bottomBar != null,
        bottomNavigationBar: widget.bottomBar,
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(80),
          child: ValueListenableBuilder<int?>(
            valueListenable: _filmstripCoordinator.previewIndex,
            builder: (context, previewIndex, child) =>
                AbsorbPointer(absorbing: previewIndex != null, child: child),
            child: ValueListenableBuilder(
              builder: (BuildContext context, int selectedIndex, _) {
                if (widget.config.mode == DetailPageMode.selection) {
                  final onBack = widget.config.onBackPressed;
                  return AppBar(
                    backgroundColor: context.componentColors.backgroundBase,
                    foregroundColor: context.componentColors.textBase,
                    elevation: 0,
                    centerTitle: true,
                    leading: onBack == null
                        ? IconButton(
                            icon: const Icon(Icons.close),
                            tooltip: context.strings.close,
                            onPressed: () => Navigator.of(context).pop(),
                          )
                        : BackButton(onPressed: () => onBack(context)),
                    title: Text(
                      widget.config.selectionLimit == null
                          ? context.strings.selectedCount(count: _files!.length)
                          : context.strings.selectedCountWithLimit(
                              count: _files!.length,
                              limit: widget.config.selectionLimit!,
                            ),
                      style: TextStyles.body.copyWith(
                        color: context.componentColors.textBase,
                      ),
                    ),
                    actions: [
                      IconButton(
                        tooltip: context.strings.remove,
                        icon: HugeIcon(
                          icon: HugeIcons.strokeRoundedDelete02,
                          size: IconSizes.medium,
                          color: context.componentColors.textBase,
                        ),
                        onPressed: () {
                          final file = _files![selectedIndex];
                          widget.config.onSelectionRemoved?.call(file);
                          unawaited(_onFileRemoved(file));
                        },
                      ),
                    ],
                  );
                }
                return FileAppBar(
                  _files![selectedIndex],
                  _onFileRemoved,
                  _onEditFileRequested,
                  isCurrentFile: _isCurrentFile,
                  enableFullScreenNotifier: InheritedDetailPageState.of(
                    context,
                  ).enableFullScreenNotifier,
                  galleryType: widget.config.galleryType,
                  mode: widget.config.mode,
                  isGuestView: isGuestView,
                  showEditAction: widget.config.showEditAction,
                  onBackPressed: widget.config.onBackPressed,
                  playbackSpeed: _playbackSpeed,
                  pipController: _videoPipControllerFor(_files![selectedIndex]),
                );
              },
              valueListenable: _selectedIndexNotifier,
            ),
          ),
        ),
        extendBodyBehindAppBar: true,
        resizeToAvoidBottomInset: false,
        backgroundColor: Colors.black,
        body: Center(
          child: Stack(
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final physicalViewport =
                      constraints.biggest *
                      MediaQuery.devicePixelRatioOf(context);
                  if (physicalViewport != _jpegViewport) {
                    _jpegViewport = physicalViewport;
                    scheduleMicrotask(_warmAdjacentJpegs);
                  }
                  return NotificationListener<ScrollEndNotification>(
                    onNotification: (event) {
                      if (event.depth == 0) {
                        scheduleMicrotask(_warmAdjacentJpegs);
                      }
                      return false;
                    },
                    child: _buildPageView(),
                  );
                },
              ),
              if (widget.config.mode == DetailPageMode.full)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: max(
                    MediaQuery.paddingOf(context).bottom,
                    MediaQuery.systemGestureInsetsOf(context).bottom,
                  ),
                  child: const AbsorbPointer(child: SizedBox.expand()),
                ),
              if (MediaQuery.systemGestureInsetsOf(context).left > 0)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: MediaQuery.systemGestureInsetsOf(context).left,
                  child: const AbsorbPointer(child: SizedBox.expand()),
                ),
              if (MediaQuery.systemGestureInsetsOf(context).right > 0)
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: MediaQuery.systemGestureInsetsOf(context).right,
                  child: const AbsorbPointer(child: SizedBox.expand()),
                ),
              // Keep viewer controls above OCR so their real hit boxes, rather
              // than approximated screen insets, decide which gestures they own.
              ValueListenableBuilder(
                valueListenable: _selectedIndexNotifier,
                builder: (BuildContext context, int selectedIndex, _) {
                  if (widget.config.mode != DetailPageMode.full) {
                    return const SizedBox.shrink();
                  }
                  if (hasGrantedMLConsent) {
                    final file = _files![selectedIndex];
                    return InlineTextDetection(
                      file: file,
                      controller: _inlineTextDetectionController,
                      isGuestView: isGuestView,
                      getFinalStill: () => identical(_selectedFile, file)
                          ? _renderedFiles[file.cacheKey()]
                          : null,
                      onLongPressSelection: _enterFullScreenForSelectedText,
                    );
                  }
                  return const SizedBox.shrink();
                },
              ),
              ValueListenableBuilder(
                builder: (BuildContext context, int selectedIndex, _) {
                  final file = _files![selectedIndex];
                  final fullScreenNotifier = InheritedDetailPageState.of(
                    context,
                  ).enableFullScreenNotifier;
                  return _GalleryFileViewerBottomOverlay(
                    file: file,
                    mode: widget.config.mode,
                    isGuestView: isGuestView,
                    hasFilmstrip: _shouldShowFilmstrip,
                    filmstripLayout: _filmstripLayout,
                    enableFullScreenNotifier: fullScreenNotifier,
                  );
                },
                valueListenable: _selectedIndexNotifier,
              ),
              if (_qrHelper != null)
                ValueListenableBuilder(
                  valueListenable: _selectedIndexNotifier,
                  builder: (BuildContext context, int selectedIndex, _) {
                    if (widget.config.mode != DetailPageMode.full ||
                        isGuestView ||
                        _files![selectedIndex].isTrash) {
                      return const SizedBox.shrink();
                    }
                    return ValueListenableBuilder(
                      valueListenable: _qrHelper!.qrDetectionsNotifier,
                      builder: (context, result, _) {
                        final file = _files![selectedIndex];
                        return QrCodeHighlightOverlay(
                          detections: result?.forFile(file) ?? const [],
                          file: file,
                        );
                      },
                    );
                  },
                ),
              ValueListenableBuilder(
                valueListenable: _selectedIndexNotifier,
                builder: (BuildContext context, int selectedIndex, _) {
                  if (_files![selectedIndex].isPanorama() == true) {
                    return ValueListenableBuilder(
                      valueListenable: InheritedDetailPageState.of(
                        context,
                      ).enableFullScreenNotifier,
                      builder: (context, value, child) {
                        return IgnorePointer(
                          ignoring: value,
                          child: AnimatedOpacity(
                            duration: const Duration(milliseconds: 200),
                            opacity: !value ? 1.0 : 0.0,
                            child: Align(
                              alignment: Alignment.center,
                              child: Tooltip(
                                message: context.strings.panorama,
                                child: IconButton(
                                  style: IconButton.styleFrom(
                                    backgroundColor: const Color(0xAA252525),
                                    fixedSize: const Size(44, 44),
                                  ),
                                  icon: SvgPicture.asset(
                                    "assets/icons/panorama.svg",
                                    width: 24,
                                    height: 24,
                                    colorFilter: const ColorFilter.mode(
                                      Colors.white,
                                      BlendMode.srcIn,
                                    ),
                                  ),
                                  onPressed: () async {
                                    await openPanoramaViewerPage(
                                      _files![selectedIndex],
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  }
                  return const SizedBox();
                },
              ),
              if (_shouldShowFilmstrip)
                GalleryFileViewerFilmstripPreviewLayer(
                  files: _files!,
                  previewIndex: _filmstripCoordinator.previewIndex,
                ),
              if (widget.config.mode == DetailPageMode.full && !isGuestView)
                ValueListenableBuilder<int?>(
                  valueListenable: _filmstripCoordinator.previewIndex,
                  builder: (context, previewIndex, child) => AbsorbPointer(
                    // The toolbar stays visible, but must not act on the old
                    // committed file while another file is being previewed.
                    absorbing: previewIndex != null,
                    child: child,
                  ),
                  child: ValueListenableBuilder(
                    valueListenable: _selectedIndexNotifier,
                    builder: (BuildContext context, int selectedIndex, _) {
                      return FileBottomBar(
                        _files![selectedIndex],
                        onFileRemoved: _onFileRemoved,
                        enableFullScreenNotifier: InheritedDetailPageState.of(
                          context,
                        ).enableFullScreenNotifier,
                      );
                    },
                  ),
                ),
              if (_shouldShowFilmstrip)
                ValueListenableBuilder(
                  valueListenable: _selectedIndexNotifier,
                  builder: (BuildContext context, int selectedIndex, _) {
                    return GalleryFileViewerFilmstripOverlay(
                      files: _files!,
                      selectedIndex: selectedIndex,
                      bottomControlsHeight: widget.bottomBar == null
                          ? _galleryBottomBarHeight
                          : 0,
                      findChildIndexCallback: _findChildIndex,
                      enableFullScreenNotifier: InheritedDetailPageState.of(
                        context,
                      ).enableFullScreenNotifier,
                      layout: _filmstripLayout,
                      onEvent: _filmstripCoordinator.handleEvent,
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
    return DetailsSheetPager(
      files: swipeLocked ? [selectedFile] : _files!,
      identities: _identities,
      onFileChanged: _showFileFromDetailsSheet,
      child: page,
    );
  }

  void _showFileFromDetailsSheet(EnteFile file) {
    final index = _indexOfFile(file);
    if (index < 0 || !_pageController.hasClients) return;
    unawaited(
      _pageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
      ),
    );
  }

  void _enterFullScreenForSelectedText() {
    if (_filmstripCoordinator.isUserScrollSessionActive ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    InheritedDetailPageState.of(context).requestFullScreen(
      shouldEnable: true,
      reason: FullScreenRequestReason.userInteraction,
    );
  }

  Future<void> openPanoramaViewerPage(EnteFile file) async {
    if (isGuestView &&
        _identities != null &&
        !await _identities.canView(file)) {
      return;
    }
    final fetchedFile = await getFile(file);
    if (fetchedFile == null) {
      return;
    }
    final fetchedThumbnail = await getThumbnail(file);
    if (!mounted) return;
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) {
              return PanoramaViewerScreen(
                file: fetchedFile,
                thumbnail: fetchedThumbnail,
              );
            },
          ),
        )
        .ignore();
  }

  Widget _buildPageView() {
    return PageView.builder(
      clipBehavior: Clip.none,
      itemBuilder: (context, index) {
        final file = _files![index];
        if (!isGuestView && !_filmstripCoordinator.isUserScrollSessionActive) {
          _preloadFiles(index);
        }
        Widget buildPage(bool? isSelectedViewerPage) {
          final fileContent = FileWidget(
            file,
            isGuestView: isGuestView,
            isSelectedViewerPage: isSelectedViewerPage,
            tagPrefix: widget.config.tagPrefix,
            shouldDisableScroll: (value) {
              if (_selectedFile?.tag != file.tag) return;
              if (_shouldDisableScroll != value) {
                setState(() {
                  _logger.info('setState $_shouldDisableScroll to $value');
                  _shouldDisableScroll = value;
                });
              }
            },
            playbackCallback: (shouldEnable, reason) {
              if (widget.config.mode == DetailPageMode.selection) return;
              Future.delayed(Duration.zero, () {
                if (!context.mounted) return;
                InheritedDetailPageState.of(
                  context,
                ).requestFullScreen(shouldEnable: shouldEnable, reason: reason);
              });
            },
            backgroundDecoration: const BoxDecoration(color: Colors.black),
            onFinalImageLoaded: (localFile) {
              if (!mounted) return;
              _renderedFiles[file.cacheKey()] = localFile;
              final selectedFile = _selectedFile;
              if (identical(selectedFile, file)) {
                _inlineTextDetectionController.onFinalStillLoaded(file);
              }
              if (selectedFile?.tag == file.tag) {
                _evaluateQrIfEligible(file);
                unawaited(_warmAdjacentJpegs());
              }
            },
            onImagePageReadinessRegistration: _shouldShowFilmstrip
                ? _imagePageReadinessRegistration
                : null,
            qrDetectionsNotifier: _qrHelper?.qrDetectionsNotifier,
            playbackSpeed: _playbackSpeed,
            pipController: _videoPipControllerFor(file),
            onTextSelectionStart:
                hasGrantedMLConsent &&
                    widget.config.mode == DetailPageMode.full &&
                    !file.isLiveOrMotionPhoto
                ? (details) => _inlineTextDetectionController
                      .startTextSelectionAt(file, details.globalPosition)
                : null,
          );
          return GestureDetector(
            onTap: () {
              if (widget.config.mode != DetailPageMode.selection &&
                  file.fileType != FileType.video) {
                InheritedDetailPageState.of(context).toggleFullScreenByUser();
              }
            },
            child: fileContent,
          );
        }

        final page = ValueListenableBuilder(
          valueListenable: _selectedIndexNotifier,
          child: isViewerJpeg(file) ? null : buildPage(null),
          builder: (context, selectedIndex, child) {
            final selected = index == selectedIndex;
            return HeroMode(
              enabled: selected,
              child: child ?? buildPage(selected),
            );
          },
        );
        return KeyedSubtree(
          key: ObjectKey(file),
          child: isGuestView && _identities != null
              ? _GuestPage(file, _identities, page, () {
                  if (identical(file, _selectedFile)) {
                    _clearZoomStateForSelectedFileChange();
                  }
                })
              : page,
        );
      },
      findChildIndexCallback: _findChildIndex,
      onPageChanged: (index) {
        final file = _fileAt(index);
        if (file == null) {
          return;
        }
        final selectedFileChanged = _selectedFile?.tag != file.tag;
        if (selectedFileChanged) {
          _swipeDirection = index >= _selectedIndexNotifier.value ? 1 : -1;
          _clearZoomStateForSelectedFileChange();
        }
        if (_selectedIndexNotifier.value == index) {
          if (kDebugMode) {
            debugPrint("onPageChanged called with same index $index");
          }
          // The file count may have changed even when the index did not.
          // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
          _selectedIndexNotifier.notifyListeners();
        } else {
          _selectedIndexNotifier.value = index;
        }
        _filmstripCoordinator.handlePageChanged(index, file);
        if (!_filmstripCoordinator.isUserScrollSessionActive) {
          _evaluateQrIfEligible(file);
        }
      },
      physics: _shouldDisableScroll || swipeLocked
          ? const NeverScrollableScrollPhysics()
          : const FastScrollPhysics(speedFactor: 4.0),
      controller: _pageController,
      itemCount: _files!.length,
    );
  }

  void _registerImagePageReadiness(
    Object fileIdentity,
    ValueListenable<bool> readiness, {
    required bool isAttached,
  }) {
    if (isAttached) {
      _filmstripCoordinator.attachImagePage(fileIdentity, readiness);
    } else {
      _filmstripCoordinator.detachImagePage(fileIdentity, readiness);
    }
  }

  void _evaluateQrIfEligible(EnteFile file) {
    _qrHelper?.evaluateFile(
      file,
      isGuestView || file.isTrash ? null : _renderedFiles[file.cacheKey()],
    );
  }

  void _preloadFiles(int index) {
    if (index > 0) {
      preloadThumbnail(_files![index - 1]);
      preloadFile(_files![index - 1]);
    }
    if (index < _files!.length - 1) {
      preloadThumbnail(_files![index + 1]);
      preloadFile(_files![index + 1]);
    }
  }

  bool _isCurrentFile(EnteFile file) =>
      mounted &&
      !isGuestView &&
      identical(file, _selectedFile) &&
      _pageController.hasClients &&
      !_pageController.position.isScrollingNotifier.value &&
      !_filmstripCoordinator.isUserScrollSessionActive;

  Future<void> _warmAdjacentJpegs() async {
    if (!mounted || isGuestView || !_pageController.hasClients) return;
    final current = _selectedFile;
    if (current == null) return;
    final currentFile = _renderedFiles[current.cacheKey()];
    if (current.fileType != FileType.video && currentFile == null) return;

    final generation = ++_jpegPreloadGeneration;
    final viewport = _jpegViewport;
    bool stillCurrent() =>
        generation == _jpegPreloadGeneration && _isCurrentFile(current);
    if (!stillCurrent() || viewport.isEmpty) return;
    Future<void> warm(EnteFile photo, File file) => precacheImage(
      ViewerJpegImage.fit(file, viewport, cacheKey: photo.cacheKey()),
      context,
      onError: (error, _) =>
          _logger.fine("JPEG preview prefetch failed: $error"),
    );

    final index = _selectedIndexNotifier.value;
    final neighbors = [
      _fileAt(index + _swipeDirection),
      _fileAt(index - _swipeDirection),
    ];
    if (currentFile != null && isViewerJpeg(current)) {
      // A resize can leave the selected photo's old preview in the cache.
      await warm(current, currentFile);
    }
    for (final neighbor in neighbors) {
      if (!stillCurrent()) return;
      if (neighbor == null || !isViewerJpeg(neighbor)) continue;
      final file = await getFile(neighbor);
      if (!mounted || !stillCurrent()) return;
      if (file != null) await warm(neighbor, file);
    }
  }

  Future<void> _onFileRemoved(EnteFile file) async {
    if (!mounted || _files == null) return;
    _filmstripCoordinator.reset();
    final files = _files!;
    final removedIndex = _indexOfFile(file);
    if (removedIndex < 0) {
      _logger.warning("Ignoring removal for a file outside the viewer");
      return;
    }
    final totalFiles = files.length;
    if (totalFiles == 1) {
      Navigator.of(context).pop();
      return;
    }

    final oldSelectedIndex = _selectedIndexNotifier.value;
    final nextSelectedIndex = removedIndex < oldSelectedIndex
        ? oldSelectedIndex - 1
        : removedIndex == oldSelectedIndex
        ? min(oldSelectedIndex, totalFiles - 2)
        : oldSelectedIndex;
    setState(() {
      _shouldDisableScroll = false;
      final removedFile = files.removeAt(removedIndex);
      final removedPipController = _videoPipControllers.remove(removedFile);
      if (removedPipController != null) {
        // The outgoing widgets detach their listeners during the removal frame.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          removedPipController.dispose();
        });
      }
      _rebuildFileIndex();
      if (_selectedIndexNotifier.value == nextSelectedIndex) {
        // The item at this index may have changed even though the index did not.
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        _selectedIndexNotifier.notifyListeners();
      } else {
        _selectedIndexNotifier.value = nextSelectedIndex;
      }
    });
    _clearZoomNotifiers();
    _syncBottomControlsInset();
    final selectedFile = _selectedFile;
    if (selectedFile != null) {
      _evaluateQrIfEligible(selectedFile);
    }

    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_pageController.hasClients) return;
    final currentPageIndex = _pageController.page?.round() ?? oldSelectedIndex;
    if (currentPageIndex != nextSelectedIndex) {
      await _pageController.animateToPage(
        nextSelectedIndex,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
      );
    }
  }

  void _clearZoomStateForSelectedFileChange() {
    if (_shouldDisableScroll) {
      setState(() => _shouldDisableScroll = false);
    }
    _clearZoomNotifiers();
  }

  void _clearZoomNotifiers() {
    final detailState = InheritedDetailPageState.maybeOf(context);
    if (detailState == null) return;
    if (detailState.isZoomedNotifier.value) {
      detailState.isZoomedNotifier.value = false;
    }
    if (detailState.zoomTransformNotifier.value != ZoomTransform.identity) {
      detailState.zoomTransformNotifier.value = ZoomTransform.identity;
    }
  }

  Future<void> _onEditFileRequested(EnteFile file) async {
    final dialog = createProgressDialog(context, context.strings.pleaseWait);
    await dialog.show();

    try {
      await _identities?.verify([file]);
      final ioFile = await getFile(file);
      if (ioFile == null || !await ioFile.exists()) {
        if (!mounted) return;
        showShortToast(context, context.strings.failedToFetchOriginalForEdit);
        await dialog.hide();
        return;
      }
      if (file.fileType == FileType.video) {
        await dialog.hide();
        if (!mounted) return;
        replacePage(
          context,
          VideoEditorPage(
            file: file,
            ioFile: ioFile,
            detailPageConfig: widget.config.copyWith(
              files: _files,
              selectedIndex: _selectedIndexNotifier.value,
            ),
          ),
        );
        return;
      }
      final imageBytes = await ioFile.readAsBytes();
      if (!mounted) {
        await dialog.hide();
        return;
      }
      final imageProvider = MemoryImage(imageBytes);
      await precacheImage(imageProvider, context);
      Size? imageSize;
      if (PaintingBinding.instance.imageCache
          .statusForKey(imageProvider)
          .live) {
        final listener = ImageStreamListener((info, _) {
          imageSize = Size(
            info.image.width.toDouble(),
            info.image.height.toDouble(),
          );
          info.dispose();
        });
        imageProvider.resolve(ImageConfiguration.empty)
          ..addListener(listener)
          ..removeListener(listener);
      }
      await dialog.hide();
      if (!mounted) return;
      replacePage(
        context,
        ImageEditorPage(
          originalFile: file,
          imageBytes: imageBytes,
          imageSize: imageSize,
          detailPageConfig: widget.config.copyWith(
            files: _files,
            selectedIndex: _selectedIndexNotifier.value,
          ),
        ),
      );
    } catch (e) {
      await dialog.hide();
      _logger.warning("Failed to initiate edit", e);
      if (mounted) {
        showShortToast(context, context.strings.failedToFetchOriginalForEdit);
      }
    }
  }

  Future<bool> _requestAuthentication() async {
    return await LocalAuthenticationService.instance.requestLocalAuthentication(
      context,
      "Please authenticate to view more photos and videos.",
      useDebugAuthCache: false,
    );
  }

  EnteFile? get _selectedFile => _fileAt(_selectedIndexNotifier.value);

  bool get _shouldShowFilmstrip => shouldShowGalleryFileViewerFilmstrip(
    isEnabled: widget.config.showGalleryFilmstrip,
    isMinimalistic: widget.config.mode == DetailPageMode.minimalistic,
    isGuestView: isGuestView,
    itemCount: _files?.length ?? 0,
  );

  void _syncBottomControlsInset() {
    final notifier = _bottomControlsAdditionalInsetNotifier;
    if (notifier == null) return;
    if (!_shouldShowFilmstrip) _filmstripCoordinator.reset();
    final inset = _shouldShowFilmstrip
        ? _filmstripLayout.additionalBottomInset
        : 0.0;
    notifier.value = widget.bottomBar == null
        ? inset
        : inset - kVideoProgressRowBottomInset;
  }

  EnteFile? _fileAt(int index) {
    final files = _files;
    if (files == null || index < 0 || index >= files.length) {
      return null;
    }
    return files[index];
  }

  int _indexOfFile(EnteFile file) {
    final files = _files;
    if (files == null) return -1;
    final identityIndex = _fileIndexByIdentity[file];
    if (identityIndex != null) return identityIndex;

    final identifier = detailPageFileIdentifier(file);
    if (identifier == null) return -1;
    return files.indexWhere(
      (item) => detailPageFileIdentifier(item) == identifier,
    );
  }

  int? _findChildIndex(Key key) {
    if (key is! ObjectKey) return null;
    final value = key.value;
    return value is EnteFile ? _fileIndexByIdentity[value] : null;
  }

  VideoPipController? _videoPipControllerFor(EnteFile file) {
    if (file.fileType != FileType.video) return null;
    return _videoPipControllers.putIfAbsent(file, VideoPipController.new);
  }

  void _rebuildFileIndex() {
    _fileIndexByIdentity.clear();
    final files = _files;
    if (files == null) return;
    for (var index = 0; index < files.length; index++) {
      _fileIndexByIdentity[files[index]] = index;
    }
  }
}

// Mount no media (including video) until this page matches the original
// selection. Keep the viewer and its authentication barrier in place on error.
class _GuestPage extends StatefulWidget {
  const _GuestPage(this.file, this.identities, this.child, this.onRecheck);
  final EnteFile file;
  final SelectionIdentities identities;
  final Widget child;
  final VoidCallback onRecheck;

  @override
  State<_GuestPage> createState() => _GuestPageState();
}

class _GuestPageState extends State<_GuestPage> {
  late final AppLifecycleListener _lifecycle;
  late final StreamSubscription<LocalPhotosUpdatedEvent> _updates;
  late Future<bool> _verified = widget.identities.canView(widget.file);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _verify);
    _updates = Bus.instance.on<LocalPhotosUpdatedEvent>().listen((event) {
      if (!event.isMetadataUpdate &&
          (event.updatedFiles.isEmpty ||
              event.updatedFiles.any(
                (f) => f.localID == widget.file.localID,
              ))) {
        _verify();
      }
    });
  }

  void _verify() {
    widget.onRecheck();
    setState(() {
      _verified = widget.identities.canView(widget.file);
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _updates.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _verified,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const SizedBox.shrink();
      }
      return snapshot.data == true
          ? widget.child
          : const Center(child: Icon(Icons.broken_image_outlined));
    },
  );
}

class _GalleryFileViewerBottomOverlay extends StatelessWidget {
  final EnteFile file;
  final DetailPageMode mode;
  final bool isGuestView;
  final bool hasFilmstrip;
  final GalleryFileViewerFilmstripLayout filmstripLayout;
  final ValueListenable<bool> enableFullScreenNotifier;

  const _GalleryFileViewerBottomOverlay({
    required this.file,
    required this.mode,
    required this.isGuestView,
    required this.hasFilmstrip,
    required this.filmstripLayout,
    required this.enableFullScreenNotifier,
  });

  @override
  Widget build(BuildContext context) {
    if (mode == DetailPageMode.selection) return const SizedBox.shrink();
    final isVideo = file.fileType == FileType.video;
    final caption = file.caption;
    final captionText = caption == null || caption.isEmpty ? null : caption;
    final hasBottomBar = mode != DetailPageMode.minimalistic && !isGuestView;
    if (captionText == null && (isVideo || !hasBottomBar)) {
      return const SizedBox.shrink();
    }

    final safePadding = MediaQuery.paddingOf(context);
    final filmstripInset = hasFilmstrip
        ? filmstripLayout.additionalBottomInset
        : 0.0;
    return ValueListenableBuilder<bool>(
      valueListenable: enableFullScreenNotifier,
      builder: (context, isFullScreen, _) {
        return IgnorePointer(
          ignoring: isFullScreen,
          child: AnimatedOpacity(
            opacity: isFullScreen ? 0 : 1,
            duration: const Duration(milliseconds: 200),
            child: Stack(
              children: [
                if (!isVideo)
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: IgnorePointer(
                      child: SizedBox(
                        width: double.infinity,
                        height:
                            safePadding.bottom +
                            _galleryBottomBarHeight +
                            filmstripInset +
                            (captionText == null
                                ? 0
                                : _galleryCaptionGap +
                                      _galleryCaptionLineHeight +
                                      _galleryCaptionScrimTopPadding),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.025),
                                Colors.black.withValues(alpha: 0.05),
                                Colors.black.withValues(alpha: 0.6),
                                Colors.black.withValues(alpha: 0.72),
                              ],
                              stops: const [0, 0.05, 0.1, 0.8, 1],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (captionText != null)
                  Positioned(
                    left: safePadding.left + 16,
                    right: safePadding.right + 16,
                    bottom:
                        safePadding.bottom +
                        (isVideo
                            ? kVideoProgressBottomInset +
                                  kVideoProgressHeight +
                                  filmstripInset +
                                  kVideoCaptionGap
                            : _galleryBottomBarHeight +
                                  filmstripInset +
                                  _galleryCaptionGap),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: GestureDetector(
                        onTap: isGuestView
                            ? null
                            : () => showDetailsSheet(context, file),
                        child: Text(
                          captionText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: getEnteTextTheme(context).mini.copyWith(
                            color: textBaseDark.withValues(alpha: 0.8),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
