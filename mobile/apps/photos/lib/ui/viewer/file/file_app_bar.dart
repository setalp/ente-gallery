import "dart:async";
import 'dart:io';

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/material.dart';
import "package:flutter_svg/flutter_svg.dart";
import "package:local_auth/local_auth.dart";
import 'package:logging/logging.dart';
import 'package:media_extension/media_extension.dart';
import "package:media_extension/media_extension_action_types.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/guest_view_event.dart";
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import "package:photos/models/gallery_type.dart";
import 'package:photos/module/download/file.dart';
import "package:photos/service_locator.dart";
import "package:photos/services/app_lifecycle_service.dart";
import "package:photos/states/detail_page_state.dart";
import "package:photos/theme/colors.dart";
import "package:photos/ui/actions/file/file_actions.dart";
import "package:photos/ui/device_folders/folder_actions.dart";
import 'package:photos/ui/notification/toast.dart';
import "package:photos/ui/viewer/file/detail_page.dart";
import "package:photos/ui/viewer/file/details_sheet_pager.dart";
import "package:photos/ui/viewer/file/pip/pip_action.dart";
import "package:photos/ui/viewer/file/video_control/video_speed_bottom_sheet.dart";
import "package:photos/ui/viewer/file/viewer_app_bar.dart";
import "package:photos/ui/viewer/file_details/favorite_widget.dart";
import 'package:photos/utils/device_info.dart';
import 'package:photos/utils/dialog_util.dart';

String _formatPlaybackSpeed(double speed) {
  return speed == 1.0 ? "1x" : "${speed}x";
}

class FileAppBar extends StatefulWidget {
  final EnteFile file;
  final bool Function(EnteFile) isCurrentFile;
  final Function(EnteFile) onFileRemoved;
  final Function(EnteFile) onEditRequested;
  final ValueNotifier<bool> enableFullScreenNotifier;
  final GalleryType? galleryType;
  final DetailPageMode mode;
  final bool isGuestView;
  final bool showEditAction;
  final FutureOr<void> Function(BuildContext context)? onBackPressed;
  final ValueNotifier<double> playbackSpeed;
  final VideoPipController? pipController;

  const FileAppBar(
    this.file,
    this.onFileRemoved,
    this.onEditRequested, {
    required this.isCurrentFile,
    required this.enableFullScreenNotifier,
    this.galleryType,
    this.mode = DetailPageMode.full,
    required this.isGuestView,
    this.showEditAction = true,
    this.onBackPressed,
    required this.playbackSpeed,
    this.pipController,
    super.key,
  });

  @override
  FileAppBarState createState() => FileAppBarState();
}

class FileAppBarState extends State<FileAppBar> {
  final _logger = Logger("FadingAppBar");
  final List<Widget> _actions = [];
  bool shouldLoopVideo = localSettings.shouldLoopVideo();
  bool _reloadActions = false;
  ValueNotifier<String?>? _showingThumbnailFallbackNotifier;

  @override
  void didUpdateWidget(FileAppBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pipController != widget.pipController) {
      oldWidget.pipController?.removeListener(_onPipStateChanged);
      widget.pipController?.addListener(_onPipStateChanged);
    }
    if (!identical(oldWidget.file, widget.file) ||
        oldWidget.showEditAction != widget.showEditAction ||
        oldWidget.pipController != widget.pipController) {
      _getActions();
    }
  }

  @override
  void initState() {
    super.initState();
    widget.pipController?.addListener(_onPipStateChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final detailPageState = InheritedDetailPageState.maybeOf(context);
    _updateShowingThumbnailFallbackNotifier(
      detailPageState?.showingThumbnailFallbackNotifier,
    );
  }

  void _onThumbnailFallbackChanged() {
    _requestActionsReload();
  }

  void _onPipStateChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestActionsReload();
    });
  }

  void _updateShowingThumbnailFallbackNotifier(
    ValueNotifier<String?>? notifier,
  ) {
    if (_showingThumbnailFallbackNotifier == notifier) {
      return;
    }
    _showingThumbnailFallbackNotifier?.removeListener(
      _onThumbnailFallbackChanged,
    );
    _showingThumbnailFallbackNotifier = notifier;
    _showingThumbnailFallbackNotifier?.addListener(_onThumbnailFallbackChanged);
  }

  @override
  void dispose() {
    _showingThumbnailFallbackNotifier?.removeListener(
      _onThumbnailFallbackChanged,
    );
    widget.pipController?.removeListener(_onPipStateChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _logger.info("building app bar ${widget.file.generatedID?.toString()}");

    // _getActions reads inherited state, so it cannot run in initState.
    if (_actions.isEmpty || _reloadActions) {
      _getActions();
      _reloadActions = false;
    }
    final shouldShowActions = !widget.isGuestView;
    return ValueListenableBuilder<bool>(
      valueListenable: widget.enableFullScreenNotifier,
      builder: (context, isFullScreen, _) => ViewerAppBar(
        visible: !isFullScreen,
        toolbarKey: ValueKey(widget.isGuestView),
        onBackPressed: () {
          final onBackPressed = widget.onBackPressed;
          if (onBackPressed != null && !widget.isGuestView) {
            unawaited(Future.sync(() => onBackPressed(context)));
            return;
          }
          unawaited(Navigator.maybePop(context));
        },
        actions: shouldShowActions ? _actions : [],
      ),
    );
  }

  void _requestActionsReload() {
    if (mounted) {
      setState(() {
        _reloadActions = true;
      });
    }
  }

  List<Widget> _getActions() {
    _actions.clear();
    if (AppLifecycleService.instance.mediaExtensionAction.action ==
        IntentAction.pick) {
      return _actions;
    }

    final fallbackFileId = InheritedDetailPageState.maybeOf(
      context,
    )?.showingThumbnailFallbackNotifier.value;
    final currentFileId = detailPageFileIdentifier(widget.file);
    final showingFallback =
        fallbackFileId != null && fallbackFileId == currentFileId;
    if (showingFallback) {
      _actions.add(
        Tooltip(
          message:
              "Your device doesn't support this image format. Showing a preview instead.",
          triggerMode: TooltipTriggerMode.tap,
          showDuration: const Duration(seconds: 4),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          margin: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: backgroundElevated2Dark,
            borderRadius: BorderRadius.circular(8),
          ),
          textStyle: const TextStyle(color: Colors.white, fontSize: 14),
          preferBelow: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            child: const Padding(
              padding: EdgeInsets.all(12.0),
              child: HugeIcon(
                icon: HugeIcons.strokeRoundedInformationCircle,
                color: Colors.white,
              ),
            ),
          ),
        ),
      );
    }

    if (widget.file.isLiveOrMotionPhoto) {
      _actions.add(
        IconButton(
          icon: SvgPicture.asset(
            "assets/icons/live-photo.svg",
            width: 24,
            height: 24,
            colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
          ),
          onPressed: () {
            showShortToast(
              context,
              context.strings.pressAndHoldToPlayVideoDetailed,
            );
          },
        ),
      );
    }
    if (widget.file.localID != null && !widget.file.isTrash) {
      _actions.add(
        Center(
          child: FavoriteWidget(widget.file, iconSize: 24, tapTargetSize: 48),
        ),
      );
    }

    final List<EntePopupMenuOption<int>> items = [];
    if (supportsDeviceFolders &&
        widget.file.localID != null &&
        !widget.file.isTrash &&
        widget.mode != DetailPageMode.minimalistic) {
      items.add(
        _fileMenuOption(
          context.strings.galleryMoveOrCopyToFolder,
          value: 17,
          hugeIcon: HugeIcons.strokeRoundedImageAdd01,
        ),
      );
    }
    final bool restrictFileActions =
        widget.mode == DetailPageMode.minimalistic || widget.file.isTrash;

    if (restrictFileActions) {
      items.add(
        _fileMenuOption(
          context.strings.info,
          value: 12,
          hugeIcon: HugeIcons.strokeRoundedInformationCircle,
        ),
      );
    } else {
      if (widget.showEditAction &&
          (widget.file.fileType == FileType.image ||
              widget.file.fileType == FileType.livePhoto ||
              widget.file.fileType == FileType.video)) {
        items.add(
          _fileMenuOption(
            context.strings.edit,
            value: 11,
            hugeIcon: HugeIcons.strokeRoundedSlidersHorizontal,
          ),
        );
      }

      if ((widget.file.fileType == FileType.image ||
              widget.file.fileType == FileType.livePhoto) &&
          Platform.isAndroid) {
        items.add(
          _fileMenuOption(
            context.strings.setAs,
            value: 3,
            hugeIcon: HugeIcons.strokeRoundedImage01,
          ),
        );
      }

      items.add(
        _fileMenuOption(
          context.strings.guestView,
          value: 6,
          hugeIcon: HugeIcons.strokeRoundedIncognito,
        ),
      );

      items.add(
        _fileMenuOption(
          context.strings.info,
          value: 12,
          hugeIcon: HugeIcons.strokeRoundedInformationCircle,
        ),
      );
    }

    if (widget.file.isVideo && !restrictFileActions) {
      final pipState = widget.pipController?.value;
      if (pipState != null) {
        items.add(
          _fileMenuOption(
            context.strings.pictureInPicture,
            value: 16,
            hugeIcon: HugeIcons.strokeRoundedPictureInPictureOn,
            enabled: pipState.canStart,
          ),
        );
      }

      items.add(
        _fileMenuOption(
          context.strings.playbackSpeed,
          value: 10,
          hugeIcon: HugeIcons.strokeRoundedDashboardSpeed02,
          trailing: ValueListenableBuilder<double>(
            valueListenable: widget.playbackSpeed,
            builder: (context, speed, _) =>
                Text(_formatPlaybackSpeed(speed), style: TextStyles.tiny),
          ),
        ),
      );

      items.add(
        _fileMenuOption(
          shouldLoopVideo
              ? context.strings.loopVideoOn
              : context.strings.loopVideoOff,
          value: 7,
          hugeIcon: shouldLoopVideo
              ? HugeIcons.strokeRoundedRepeatOff
              : HugeIcons.strokeRoundedRepeat,
        ),
      );
    }

    if (items.isNotEmpty) {
      _actions.add(
        EntePopupMenuButton<int>(
          optionsBuilder: () => items,
          onSelected: (selected) async {
            if (!mounted) {
              return;
            }
            await _handleFileMenuSelection(selected);
          },
          child: Tooltip(
            message: MaterialLocalizations.of(context).moreButtonTooltip,
            child: const SizedBox.square(
              dimension: kMinInteractiveDimension,
              child: Center(
                child: ExcludeSemantics(
                  child: HugeIcon(
                    icon: HugeIcons.strokeRoundedMoreVertical,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return _actions;
  }

  EntePopupMenuOption<int> _fileMenuOption(
    String label, {
    required int value,
    required List<List<dynamic>> hugeIcon,
    Widget? trailing,
    bool enabled = true,
  }) {
    return EntePopupMenuOption<int>(
      value: value,
      label: label,
      leadingWidget: HugeIcon(icon: hugeIcon, size: IconSizes.small),
      trailingWidget: trailing,
      enabled: enabled,
    );
  }

  Future<void> _handleFileMenuSelection(int value) async {
    if (value == 3) {
      await _setAs(widget.file);
    } else if (value == 6) {
      await _onTapGuestView();
    } else if (value == 7) {
      _onToggleLoopVideo();
    } else if (value == 10) {
      await showVideoSpeedBottomSheet(
        context,
        currentSpeed: widget.playbackSpeed.value,
        onSpeedSelected: (speed) => widget.playbackSpeed.value = speed,
      );
    } else if (value == 11) {
      widget.onEditRequested(widget.file);
    } else if (value == 12) {
      await showDetailsSheet(context, widget.file);
    } else if (value == 17) {
      await showFolderPicker(
        context,
        [widget.file],
        identities: DetailsSheetPager.maybeOf(context)?.identities,
        onMoved: widget.onFileRemoved,
      );
    } else if (value == 16) {
      final state = widget.pipController?.value;
      if (state?.canStart ?? false) state!.onStart();
    }
  }

  void _onToggleLoopVideo() {
    localSettings.setShouldLoopVideo(!shouldLoopVideo);
    setState(() {
      _reloadActions = true;
      shouldLoopVideo = !shouldLoopVideo;
    });
  }

  Future<void> _setAs(EnteFile file) async {
    final identities = DetailsSheetPager.maybeOf(context)?.identities;
    final dialog = createProgressDialog(context, context.strings.pleaseWait);
    await dialog.show();
    try {
      await identities?.verify([file]);
      final File? fileToSave = await getFile(file);
      if (fileToSave == null) {
        throw Exception("Fail to get file for setAs operation");
      }
      final m = MediaExtension();
      final bool result = await m.setAs("file://${fileToSave.path}", "image/*");
      if (result == false) {
        if (!mounted) {
          await dialog.hide();
          return;
        }
        showShortToast(context, context.strings.somethingWentWrong);
      }
      await dialog.hide();
    } catch (e) {
      await dialog.hide();
      _logger.severe("Failed to use as", e);
      if (!mounted) return;
      await showGenericErrorDialog(context: context, error: e);
    }
  }

  Future<void> _onTapGuestView() async {
    final file = widget.file;
    bool stillShowingFile() =>
        widget.isCurrentFile(file) && ModalRoute.isCurrentOf(context) == true;
    final supported = await LocalAuthentication().isDeviceSupported();
    if (!mounted || !stillShowingFile()) return;
    if (!supported) {
      await showErrorDialog(
        context,
        context.strings.noSystemLockFound,
        context.strings.guestViewEnablePreSteps,
      );
      return;
    }
    try {
      await DetailsSheetPager.maybeOf(context)?.identities?.verify([file]);
    } catch (error) {
      if (mounted && stillShowingFile()) {
        await showGenericErrorDialog(context: context, error: error);
      }
      return;
    }
    if (!mounted || !stillShowingFile()) return;
    Bus.instance.fire(GuestViewEvent(true, true));
    await localSettings.setOnGuestView(true);
  }
}
