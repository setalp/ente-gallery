import "dart:async";
import "dart:io";

import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:native_video_player/native_video_player.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/pause_video_event.dart";
import "package:photos/events/resume_video_event.dart";
import "package:photos/events/seekbar_triggered_event.dart";
import "package:photos/events/use_media_kit_for_video.dart";
import "package:photos/events/video_mute_changed_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/metadata/video.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/wake_lock_service.dart";
import "package:photos/states/detail_page_state.dart";
import "package:photos/theme/colors.dart";
import "package:photos/ui/actions/file/file_actions.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/ui/viewer/file/native_video_player_controls/play_pause_button.dart";
import "package:photos/ui/viewer/file/native_video_player_controls/seek_bar.dart";
import "package:photos/ui/viewer/file/pip/pip_action.dart";
import "package:photos/ui/viewer/file/pip/pip_session.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/file/video_control/gallery_video_controls.dart";
import "package:photos/ui/viewer/file/video_double_tap_seek.dart";
import "package:photos/ui/viewer/file/video_seek_controller.dart";
import "package:photos/ui/viewer/file/zoomable_video_viewer.dart";
import "package:photos/utils/gallery_entry_policy.dart";
import "package:video_player/video_player.dart" as vp;
import "package:visibility_detector/visibility_detector.dart";

class VideoWidgetNative extends StatefulWidget {
  final EnteFile file;
  final String? tagPrefix;
  final FullScreenRequestCallback? playbackCallback;
  final Function(bool)? shouldDisableScroll;
  final bool isGuestView;
  final bool isFromMemories;
  final bool isActive;
  final bool? isAudioMutedOverride;
  final ValueNotifier<double> playbackSpeed;
  final Function({required int memoryDuration})? onFinalFileLoad;
  final VideoPipController? pipController;

  const VideoWidgetNative(
    this.file, {
    this.tagPrefix,
    this.playbackCallback,
    this.shouldDisableScroll,
    required this.isGuestView,
    this.isFromMemories = false,
    required this.isActive,
    this.isAudioMutedOverride,
    super.key,
    this.onFinalFileLoad,
    required this.playbackSpeed,
    this.pipController,
  });

  @override
  State<VideoWidgetNative> createState() => _VideoWidgetNativeState();
}

class _VideoWidgetNativeState extends State<VideoWidgetNative>
    with WidgetsBindingObserver {
  final Logger _logger = Logger("VideoWidgetNative");
  late StreamSubscription<PauseVideoEvent> pauseVideoSubscription;
  late StreamSubscription<ResumeVideoEvent> resumeVideoSubscription;
  StreamSubscription<VideoMuteChangedEvent>? _muteSubscription;
  NativeVideoPlayerController? _controller;
  String? _filePath;
  String? duration;
  double? aspectRatio;
  final _isPlaybackReady = ValueNotifier(false);

  String? _temporaryCopy;
  bool _isPipSupported = false;
  PipRestore? _pipResume;
  bool _isCompletelyVisible = false;
  final _showControls = ValueNotifier(true);
  final _isSeeking = ValueNotifier(false);
  late final VideoSeekController _seekController;
  final _debouncer = Debouncer(const Duration(milliseconds: 2000));
  StreamSubscription<PlaybackEvent>? _subscription;
  final _transformationController = TransformationController();
  bool _isZooming = false;
  OverlayEntry? _longPressSpeedIndicatorEntry;

  bool get _canPlay => mounted && widget.isActive && canPlayVideo(context);

  @override
  void initState() {
    _logger.info(
      'initState for ${widget.file.generatedID} with tag ${widget.file.tag} and name ${widget.file.displayName}',
    );
    super.initState();
    _pipResume = PipSession.resumeFor(widget.file)?.restore;
    widget.playbackSpeed.addListener(_onPlaybackSpeedChanged);
    _seekController = VideoSeekController(
      seek: (target) async {
        final controller = _controller;
        if (controller != null) await controller.seekTo(target);
      },
      readPosition: () => _controller?.playbackPosition ?? Duration.zero,
      readDuration: () {
        final milliseconds = _controller?.videoInfo?.durationInMilliseconds;
        if (milliseconds != null && milliseconds > 0) {
          return Duration(milliseconds: milliseconds);
        }
        final seconds = durationToSeconds(duration);
        return seconds == null ? null : Duration(seconds: seconds);
      },
      onSeekError: (error, stackTrace) {
        _logger.warning("Could not seek video", error, stackTrace);
      },
    );
    _seekController.addListener(_syncSeekInteraction);
    WidgetsBinding.instance.addObserver(this);

    loadOriginal();

    pauseVideoSubscription = Bus.instance.on<PauseVideoEvent>().listen((event) {
      if (event.fileTag != null && event.fileTag != widget.file.tag) return;
      _controller?.pause();
    });
    resumeVideoSubscription = Bus.instance.on<ResumeVideoEvent>().listen((
      event,
    ) {
      if (_canPlay) _controller?.play();
    });
    if (!widget.isFromMemories) {
      _muteSubscription = Bus.instance.on<VideoMuteChangedEvent>().listen((
        event,
      ) async {
        final controller = _controller;
        if (controller == null) return;
        await controller.setVolume(event.isMuted ? 0.0 : 1.0);
      });
    }
    wakeLockService.updateWakeLock(
      enable: true,
      wakeLockFor: WakeLockFor.videoPlayback,
    );

    if (!widget.isFromMemories) {
      EntePip.isSupported().then((isSupported) {
        if (!isSupported || !mounted) return;
        _isPipSupported = true;
        EntePip.addRestoreHandler(_handlePipRestore);
        _isPlaybackReady.addListener(_publishPipState);
        _publishPipState();
      });
    }
  }

  @override
  void didUpdateWidget(covariant VideoWidgetNative oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive != widget.isActive) {
      unawaited(_syncPlayback());
    }
    if (oldWidget.isAudioMutedOverride != widget.isAudioMutedOverride) {
      unawaited(_applyVolume());
    }
    if (oldWidget.pipController != widget.pipController) {
      oldWidget.pipController?.clear(this);
      _publishPipState();
    }
  }

  Future<void> setVideoSource() async {
    _seekController.reset();
    if (_filePath == null) {
      _logger.info('Stop video player, file path is null');
      await _controller?.stop();
      return;
    }
    final videoSource = VideoSource(
      path: _filePath!,
      type: VideoSourceType.file,
    );
    await _controller?.loadVideo(videoSource);
    await _applyVolume();
    await _controller?.setPlaybackSpeed(widget.playbackSpeed.value);
    await _syncPlayback();

    Bus.instance.fire(SeekbarTriggeredEvent(position: 0));
  }

  void loadOriginal() async {
    final file = await getFile(widget.file, isOrigin: true);
    if (!mounted) return;
    if (file == null || !isLocalGalleryMediaSource(file.path)) {
      _onError("No accessible local video path");
      return;
    }
    _setFilePathForNativePlayer(file.path);
    if (Platform.isIOS) {
      _useTemporaryCopy(file.path);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      if (_controller?.playbackStatus == PlaybackStatus.playing) {
        _controller?.pause();
      }
    }
  }

  @override
  void dispose() {
    _longPressSpeedIndicatorEntry?.remove();
    widget.playbackSpeed.removeListener(_onPlaybackSpeedChanged);
    _subscription?.cancel();
    _controller?.stop().ignore();
    _controller?.dispose();
    //https://github.com/fluttercandies/flutter_photo_manager/blob/8afba2745ebaac6af8af75de9cbded9157bc2690/README.md#clear-caches
    final temporaryCopy = _temporaryCopy;
    if (temporaryCopy != null) {
      _logger.info("Clearing cache");
      EntePip.deleteWhenUnused(temporaryCopy);
    }
    EntePip.removeRestoreHandler(_handlePipRestore);
    _isPlaybackReady.removeListener(_publishPipState);
    widget.pipController?.clear(this);
    pauseVideoSubscription.cancel();
    resumeVideoSubscription.cancel();
    _muteSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _isPlaybackReady.dispose();
    _showControls.dispose();
    _isSeeking.removeListener(_seekListener);
    _isSeeking.dispose();
    _seekController.removeListener(_syncSeekInteraction);
    _seekController.dispose();
    _debouncer.cancelDebounceTimer();
    _transformationController.dispose();
    wakeLockService.updateWakeLock(
      enable: false,
      wakeLockFor: WakeLockFor.videoPlayback,
    );
    super.dispose();
  }

  void _onPlaybackSpeedChanged() {
    _controller?.setPlaybackSpeed(widget.playbackSpeed.value);
  }

  void _startLongPressSpeed() {
    final controller = _controller;
    if (_longPressSpeedIndicatorEntry != null || controller == null) return;
    _longPressSpeedIndicatorEntry = showVideoLongPressSpeedIndicator(context);
    controller.setPlaybackSpeed(kVideoLongPressPlaybackSpeed).ignore();
  }

  void _restorePlaybackSpeed() {
    if (_longPressSpeedIndicatorEntry == null) return;
    _longPressSpeedIndicatorEntry?.remove();
    _longPressSpeedIndicatorEntry = null;
    _controller?.setPlaybackSpeed(widget.playbackSpeed.value).ignore();
  }

  void _onInteractionLockChanged(bool shouldLock) {
    if (!mounted) return;
    if (_isZooming != shouldLock) {
      setState(() {
        _isZooming = shouldLock;
      });
    }
    widget.shouldDisableScroll?.call(shouldLock);
  }

  @override
  Widget build(BuildContext context) {
    return Hero(
      tag: widget.tagPrefix! + widget.file.tag,
      child: VisibilityDetector(
        key: Key(widget.file.generatedID?.toString() ?? widget.file.tag),
        onVisibilityChanged: (info) {
          if (info.visibleFraction == 1) {
            setState(() {
              _isCompletelyVisible = true;
            });
          }
        },
        child: GestureDetector(
          // During zoom, keep this recognizer out of multi-touch gesture arenas.
          onVerticalDragUpdate: widget.isGuestView || _isZooming
              ? null
              : (d) {
                  if (ModalRoute.of(context)?.isCurrent != true) return;
                  if (d.delta.dy > dragSensitivity) {
                    _stopPlaybackBeforeDismiss();
                    unawaited(Navigator.maybePop(context));
                  } else if (d.delta.dy < (dragSensitivity * -1)) {
                    showDetailsSheet(context, widget.file);
                  }
                },
          child: ValueListenableBuilder(
            valueListenable: _isPlaybackReady,
            builder: (context, isPlaybackReady, _) {
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 750),
                switchOutCurve: Curves.easeOutExpo,
                switchInCurve: Curves.easeInExpo,
                // Two high-resolution portrait videos can blank one another.
                // Load only the completely visible one.
                child: !_isCompletelyVisible || _filePath == null
                    ? _getLoadingWidget()
                    : Stack(
                        key: const ValueKey("video_ready"),
                        children: [
                          ZoomableVideoViewer(
                            transformationController: _transformationController,
                            onInteractionLockChanged: _onInteractionLockChanged,
                            child: Center(
                              child: AspectRatio(
                                aspectRatio: aspectRatio ?? 1,
                                child: NativeVideoPlayerView(
                                  onViewReady: _initializeController,
                                ),
                              ),
                            ),
                          ),
                          if (!widget.isFromMemories)
                            ValueListenableBuilder(
                              valueListenable: _showControls,
                              builder: (context, showControls, child) {
                                return AnimatedOpacity(
                                  duration: const Duration(milliseconds: 200),
                                  opacity: showControls ? 1 : 0,
                                  curve: Curves.easeInOutQuad,
                                  child: child,
                                );
                              },
                              child: VideoBottomScrim(
                                hasCaption:
                                    widget.file.caption?.isNotEmpty ?? false,
                              ),
                            ),
                          DoubleTapSeekOverlay(
                            enabled: () =>
                                !widget.isFromMemories && isPlaybackReady,
                            position: () => _seekController.position,
                            duration: () =>
                                _seekController.duration ?? Duration.zero,
                            seekBy: _seekController.seekBy,
                            onSeekInteraction: () {
                              _showControls.value = true;
                            },
                            onSingleTap: widget.isFromMemories
                                ? null
                                : () {
                                    _showControls.value = !_showControls.value;
                                    if (widget.playbackCallback != null) {
                                      widget.playbackCallback!(
                                        !_showControls.value,
                                        FullScreenRequestReason.userInteraction,
                                      );
                                    }
                                  },
                            onLongPress: () {
                              if (widget.isFromMemories) {
                                widget.playbackCallback?.call(
                                  false,
                                  FullScreenRequestReason.userInteraction,
                                );
                                _controller?.pause();
                              } else {
                                _startLongPressSpeed();
                              }
                            },
                            onLongPressUp: () {
                              if (widget.isFromMemories && _canPlay) {
                                widget.playbackCallback?.call(
                                  true,
                                  FullScreenRequestReason.userInteraction,
                                );
                                _controller?.play();
                              } else if (!widget.isFromMemories) {
                                _restorePlaybackSpeed();
                              }
                            },
                            onLongPressCancel: widget.isFromMemories
                                ? null
                                : _restorePlaybackSpeed,
                          ),
                          if (!widget.isFromMemories && isPlaybackReady)
                            Positioned.fill(
                              child: Center(
                                child: ValueListenableBuilder(
                                  valueListenable: _showControls,
                                  builder: (context, showControls, _) {
                                    return AnimatedOpacity(
                                      duration: const Duration(
                                        milliseconds: 200,
                                      ),
                                      opacity: showControls ? 1 : 0,
                                      curve: Curves.easeInOutQuad,
                                      child: IgnorePointer(
                                        ignoring: !showControls,
                                        child: PlayPauseButton(_controller),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          if (!isPlaybackReady)
                            Positioned.fill(child: _getLoadingWidget()),
                          widget.isFromMemories
                              ? const SizedBox.shrink()
                              : GalleryBottomControlsPositioned(
                                  bottom: kVideoProgressRowBottomInset,
                                  child: SafeArea(
                                    top: false,
                                    left: false,
                                    right: false,
                                    child: isPlaybackReady
                                        ? _VideoProgressControls(
                                            controller: _controller!,
                                            duration: duration,
                                            showControls: _showControls,
                                            seekController: _seekController,
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                                ),
                        ],
                      ),
              );
            },
          ),
        ),
      ),
    );
  }

  void _publishPipState() {
    final pipController = widget.pipController;
    if (pipController == null || !_isPipSupported) return;
    if (widget.isFromMemories) {
      pipController.clear(this);
      return;
    }
    pipController.update(
      this,
      VideoPipState(
        canStart: _isPlaybackReady.value && _filePath != null,
        onStart: () => unawaited(_startPip()),
      ),
    );
  }

  Future<void> _startPip() async {
    final controller = _controller;
    final path = _filePath;
    if (controller == null ||
        path == null ||
        !mounted ||
        !widget.isActive ||
        !PipSession.canPlay(context)) {
      return;
    }

    final wasPlaying = controller.playbackStatus == PlaybackStatus.playing;
    PipSession.willStart();
    final file = widget.file;
    final speed = widget.playbackSpeed.value;
    // Called before any await, so dispose() can't delete the file meanwhile.
    final start = EntePip.start(
      path: path,
      position: controller.playbackPosition,
      muted: widget.isAudioMutedOverride ?? localSettings.isMuted(),
      speed: speed,
      loop: localSettings.shouldLoopVideo(),
    );
    final pause = controller.pause().catchError((Object e) {
      _logger.info("Could not pause before picture in picture: $e");
    });
    try {
      final result = await start;
      await pause;
      switch (result) {
        case PipStartResult.started:
          PipSession.started(file, path, speed: speed);
        case PipStartResult.closed:
          if (mounted && wasPlaying && PipSession.canPlay(context)) {
            await _syncPlayback();
          }
        case PipStartResult.replaced:
          break;
      }
    } catch (e, s) {
      _logger.warning("Could not start picture in picture", e, s);
      await pause;
      if (!mounted || !PipSession.canPlay(context)) return;
      showShortToast(context, context.strings.couldNotStartPictureInPicture);
      if (wasPlaying) await _syncPlayback();
    }
  }

  bool _handlePipRestore(PipRestore restore) {
    final controller = _controller;
    if (!mounted || controller == null) return false;
    return PipSession.handOver(
      context,
      restore,
      isShowingVideo: restore.path == _filePath && widget.isActive,
      seek: controller.seekTo,
      play: () {
        _showControls.value = true;
        return _syncPlayback();
      },
      pause: controller.pause,
    );
  }

  void _stopPlaybackBeforeDismiss() {
    _controller?.pause();
    _controller?.stop().ignore();
    widget.playbackCallback?.call(
      false,
      FullScreenRequestReason.userInteraction,
    );
  }

  Future<void> _initializeController(
    NativeVideoPlayerController controller,
  ) async {
    try {
      _logger.info(
        "Initializing native video player controller for file gen id: ${widget.file.generatedID}",
      );
      _controller = controller;

      _subscription = controller.events.listen(_listen);

      _isSeeking.addListener(_seekListener);

      await setVideoSource();
    } catch (e) {
      _onError(e.toString());
    }
  }

  void _listen(PlaybackEvent event) {
    switch (event) {
      case PlaybackStatusChangedEvent():
        _onPlaybackStatusChanged();
      case PlaybackReadyEvent():
        _onPlaybackReady();
        break;
      case PlaybackEndedEvent():
        _onPlaybackEnded();
        break;
      case PlaybackErrorEvent():
        _onError(event.errorMessage);
        break;
      default:
    }
  }

  void _seekListener() {
    if (widget.isFromMemories) return;
    if (_isSeeking.value) {
      _debouncer.cancelDebounceTimer();
      return;
    }
    if (!_isSeeking.value &&
        _controller?.playbackStatus == PlaybackStatus.playing) {
      _debouncer.run(() async {
        if (mounted) {
          if (_isSeeking.value ||
              _controller?.playbackStatus != PlaybackStatus.playing) {
            return;
          }
          _showControls.value = false;
          if (widget.playbackCallback != null) {
            widget.playbackCallback!(
              true,
              FullScreenRequestReason.playbackStateChange,
            );
          }
        }
      });
    }
  }

  void _syncSeekInteraction() {
    final isSeeking = _seekController.state.isInteracting;
    if (_isSeeking.value != isSeeking) {
      _isSeeking.value = isSeeking;
    }
  }

  void _onPlaybackStatusChanged() {
    if (widget.isFromMemories) return;
    final duration = widget.file.duration != null
        ? widget.file.duration! * 1000
        : _controller?.videoInfo?.durationInMilliseconds;

    if (_isSeeking.value ||
        _controller?.playbackPosition.inMilliseconds == duration) {
      return;
    }
    if (_controller!.playbackStatus == PlaybackStatus.playing) {
      if (mounted) {
        _debouncer.run(() async {
          if (mounted) {
            if (_isSeeking.value ||
                _controller!.playbackStatus != PlaybackStatus.playing) {
              return;
            }
            _showControls.value = false;
            if (widget.playbackCallback != null) {
              widget.playbackCallback!(
                true,
                FullScreenRequestReason.playbackStateChange,
              );
            }
          }
        });
      }
    } else {
      _debouncer.cancelDebounceTimer();
      if (widget.playbackCallback != null && mounted) {
        widget.playbackCallback!(
          false,
          FullScreenRequestReason.playbackStateChange,
        );
      }
    }

    _handleWakeLockOnPlaybackChanges();
  }

  void _onError(String errorMessage) {
    _logger.severe(
      "Error in native video player controller for file gen id: ${widget.file.generatedID}",
    );
    _logger.severe(errorMessage);
    if (mounted) Bus.instance.fire(UseMediaKitForVideo(widget.file.tag));
  }

  Future<void> _onPlaybackReady() async {
    if (_isPlaybackReady.value) return;
    await _applyVolume();
    await _controller?.setPlaybackSpeed(widget.playbackSpeed.value);
    final pipResume = _pipResume;
    if (pipResume == null) await _syncPlayback();
    final durationInSeconds = durationToSeconds(duration) ?? 10;
    widget.onFinalFileLoad?.call(memoryDuration: durationInSeconds);
    _isPlaybackReady.value = true;
    if (pipResume != null) await _resumeFromPip(pipResume);
  }

  // The controls only reflect seeks and pauses that happen after they are built.
  Future<void> _resumeFromPip(PipRestore resume) async {
    await WidgetsBinding.instance.endOfFrame;
    _pipResume = null;
    try {
      await _controller?.seekTo(resume.position);
      await (resume.isPlaying && mounted && PipSession.canPlay(context)
          ? _syncPlayback()
          : _controller?.pause());
    } catch (e) {
      _logger.info("Could not continue from picture in picture: $e");
    }
    PipSession.resumed(resume);
    unawaited(EntePip.finishRestore());
  }

  void _onPlaybackEnded() async {
    _seekController.reset(duration: _seekController.duration);
    _debouncer.cancelDebounceTimer();
    await _controller?.stop();
    if (_canPlay && localSettings.shouldLoopVideo()) {
      Bus.instance.fire(SeekbarTriggeredEvent(position: 0));
      await _controller?.play();
    }
  }

  Future<void> _applyVolume() async {
    final controller = _controller;
    if (controller == null) return;
    final mutedOverride = widget.isAudioMutedOverride;
    if (mutedOverride != null) {
      await controller.setVolume(mutedOverride ? 0.0 : 1.0);
    } else if (!widget.isFromMemories) {
      await controller.setVolume(localSettings.isMuted() ? 0.0 : 1.0);
    }
  }

  Future<void> _syncPlayback() async {
    final controller = _controller;
    if (controller == null) return;
    if (_canPlay && _pipResume == null) {
      await controller.play();
    } else {
      await controller.pause();
    }
  }

  void _handleWakeLockOnPlaybackChanges() {
    final playbackStatus = _controller?.playbackStatus;
    if (playbackStatus == PlaybackStatus.playing) {
      wakeLockService.updateWakeLock(
        enable: true,
        wakeLockFor: WakeLockFor.videoPlayback,
      );
    } else {
      wakeLockService.updateWakeLock(
        enable: false,
        wakeLockFor: WakeLockFor.videoPlayback,
      );
    }
  }

  Widget _getLoadingWidget() {
    return Stack(
      key: const ValueKey("video_loading"),
      children: [
        Container(
          color: Colors.black,
          constraints: const BoxConstraints.expand(),
          child: _getThumbnail(),
        ),
        Container(
          color: Colors.black.withValues(alpha: 0.3),
          constraints: const BoxConstraints.expand(),
        ),
        Center(
          child: Container(
            width: 48,
            height: 48,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              color: Colors.black.withValues(alpha: 0.3),
              border: Border.all(color: strokeFaintDark, width: 1),
            ),
            child: const EnteLoadingWidget(
              size: 32,
              color: fillBaseDark,
              padding: 0,
            ),
          ),
        ),
      ],
    );
  }

  Widget _getThumbnail() {
    return ThumbnailWidget(
      widget.file,
      fit: BoxFit.contain,
      shouldShowVideoOverlayIcon: false,
      rawThumbnail: true,
    );
  }

  void _setFilePathForNativePlayer(String url) {
    if (!mounted) return;
    _isPlaybackReady.value = false;
    setState(() {
      _filePath = url;
    });
    _publishPipState();
    _setAspectRatioFromVideoProps().then((_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  void _useTemporaryCopy(String path) {
    final previous = _temporaryCopy;
    if (previous == path) return;
    _temporaryCopy = path;
    EntePip.useFile(path);
    if (previous != null) EntePip.deleteWhenUnused(previous);
  }

  Future<void> _setAspectRatioFromVideoProps() async {
    if (aspectRatio != null && duration != null) return;

    if (Platform.isIOS) {
      // FFprobe can crash on some iOS media; use AVPlayer metadata instead.
      if (widget.file.hasDimensions) {
        aspectRatio = widget.file.width / widget.file.height;
      } else {
        aspectRatio ??= 1;
      }
      if ((duration == null || duration == "0:00") &&
          (widget.file.duration ?? 0) > 0) {
        duration = secondsToDuration(widget.file.duration!);
      }
      await _setAspectAndDurationFromIosPlayerProbe();
      return;
    }
    final videoProps = await getVideoProps(File(_filePath!));
    if (videoProps != null) {
      duration = videoProps.propData?["duration"];

      if (videoProps.width != null && videoProps.height != null) {
        if (videoProps.width != null && videoProps.height != 0) {
          aspectRatio = videoProps.width! / videoProps.height!;
        } else {
          _logger.info("Video props height or width is 0");
          aspectRatio = 1;
        }
      } else {
        _logger.info("Video props width and height are null");
        aspectRatio = 1;
      }
    } else {
      _logger.info("Video props are null");
      aspectRatio = 1;
    }
  }

  Future<void> _setAspectAndDurationFromIosPlayerProbe() async {
    final path = _filePath;
    if (path == null) return;
    vp.VideoPlayerController? metadataController;
    try {
      metadataController = vp.VideoPlayerController.file(File(path));
      await metadataController.initialize().timeout(const Duration(seconds: 4));
      final value = metadataController.value;
      final probeAspectRatio = value.aspectRatio;
      // AVPlayer's aspect ratio includes rotation; stored dimensions may not.
      if (probeAspectRatio > 0) {
        aspectRatio = probeAspectRatio;
      }
      final durationInMilliseconds = value.duration.inMilliseconds;
      if ((duration == null || duration == "0:00") &&
          durationInMilliseconds > 0) {
        duration = secondsToDuration(durationInMilliseconds ~/ 1000);
      }
    } on TimeoutException catch (e, s) {
      _logger.warning(
        "_setAspectAndDurationFromIosPlayerProbe timed out for ${widget.file.generatedID}",
        e,
        s,
      );
    } catch (e, s) {
      _logger.warning(
        "_setAspectAndDurationFromIosPlayerProbe failed for ${widget.file.generatedID}",
        e,
        s,
      );
    } finally {
      try {
        await metadataController?.dispose();
      } catch (e, s) {
        _logger.warning(
          "_setAspectAndDurationFromIosPlayerProbe dispose failed for ${widget.file.generatedID}",
          e,
          s,
        );
      }
    }
  }
}

class _VideoProgressControls extends StatelessWidget {
  final NativeVideoPlayerController controller;
  final String? duration;
  final ValueNotifier<bool> showControls;
  final VideoSeekController seekController;

  const _VideoProgressControls({
    required this.controller,
    required this.duration,
    required this.showControls,
    required this.seekController,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: showControls,
      builder: (BuildContext context, bool value, _) {
        return AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeInQuad,
          opacity: value ? 1 : 0,
          child: IgnorePointer(
            ignoring: !value,
            child: NativeVideoProgressControls(
              controller,
              durationToSeconds(duration),
              seekController,
            ),
          ),
        );
      },
    );
  }
}
