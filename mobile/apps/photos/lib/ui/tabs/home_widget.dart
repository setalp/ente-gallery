import "dart:async";
import "dart:io";

import "package:flutter/material.dart";
import "package:flutter_local_notifications/flutter_local_notifications.dart";
import "package:logging/logging.dart";
import "package:media_extension/media_extension_action_types.dart";
import "package:move_to_background/move_to_background.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/clear_and_unfocus_search_bar_event.dart";
import "package:photos/events/homepage_swipe_to_select_in_progress_event.dart";
import "package:photos/events/opened_settings_event.dart";
import "package:photos/events/permission_granted_event.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/events/tab_changed_event.dart";
import "package:photos/models/home_tab.dart";
import "package:photos/models/search/index_of_indexed_stack.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/app_lifecycle_service.dart";
import "package:photos/services/app_navigation_service.dart";
import "package:photos/services/machine_learning/semantic_search/semantic_search_service.dart";
import "package:photos/services/memory_home_widget_service.dart";
import "package:photos/services/notification_service.dart";
import "package:photos/services/sync/local_sync_service.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/extents_page_view.dart";
import "package:photos/ui/home/grant_permissions_widget.dart";
import "package:photos/ui/home/header_widget.dart";
import "package:photos/ui/home/home_bottom_nav_bar.dart";
import "package:photos/ui/home/home_gallery_widget.dart";
import "package:photos/ui/rituals/rituals_banner.dart";
import "package:photos/ui/settings_page.dart";
import "package:photos/ui/tabs/albums_tab.dart";
import "package:photos/ui/viewer/actions/file_viewer.dart";
import "package:photos/ui/viewer/search_tab/search_tab.dart";
import "package:photos/utils/device_info.dart";
import "package:photos/utils/gallery_entry_policy.dart";
import "package:photos/utils/intent_util.dart";
import "package:receive_sharing_intent/receive_sharing_intent.dart";

class HomeWidget extends StatefulWidget {
  const HomeWidget({super.key});

  @override
  State<StatefulWidget> createState() => _HomeWidgetState();
}

class _HomeWidgetState extends State<HomeWidget> with WidgetsBindingObserver {
  final _logger = Logger("HomeWidgetState");
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final _selectedFiles = SelectedFiles();
  final _hasSelectedFilesNotifier = ValueNotifier<bool>(false);

  final PageController _pageController = PageController();
  int _selectedTabIndex = 0;
  final ValueNotifier<int> _selectedTabIndexNotifier = ValueNotifier<int>(0);

  // ignore: unused_field
  StreamSubscription? _intentDataStreamSubscription;
  bool _mediaViewFallbackNavigationScheduled = false;
  final isOnSearchTabNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isAlbumsSearchActiveNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<bool> _shouldAlbumsSearchConsumeBackNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<bool> _shouldSearchTabSearchConsumeBackNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<bool> _swipeToSelectInProgressNotifier =
      ValueNotifier<bool>(false);

  late StreamSubscription<TabChangedEvent> _tabChangedEventSubscription;
  late StreamSubscription<PermissionGrantedEvent> _permissionGrantedEvent;
  late StreamSubscription<SyncStatusUpdate> _firstImportEvent;
  late StreamSubscription<HomepageSwipeToSelectInProgressEvent>
  _homepageSwipeToSelectInProgressEventSubscription;

  @override
  void initState() {
    _logger.info("initstate");
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _selectedFiles.addListener(_selectedFilesListener);

    NotificationService.instance
        .initialize(_onDidReceiveNotificationResponse)
        .ignore();

    if (LocalSyncService.instance.hasCompletedFirstImport()) {
      syncWidget();
    }
    _tabChangedEventSubscription = Bus.instance.on<TabChangedEvent>().listen((
      event,
    ) {
      final pageIndex = homeTabIndices.indexOf(event.selectedIndex);
      if (pageIndex < 0) return;
      final previousTabIndex = _selectedTabIndex;
      _selectedTabIndex = event.selectedIndex;
      _selectedTabIndexNotifier.value = event.selectedIndex;

      if (event.selectedIndex == searchTabIndex) {
        isOnSearchTabNotifier.value = true;
        unawaited(SemanticSearchService.instance.prepareForInteractiveSearch());
      } else {
        isOnSearchTabNotifier.value = false;
      }
      if (event.source != TabChangedEventSource.pageView) {
        debugPrint(
          "TabChange going from $previousTabIndex to ${event.selectedIndex} source: ${event.source}",
        );
        if (_pageController.hasClients) {
          final pageDelta =
              (pageIndex - homeTabIndices.indexOf(previousTabIndex)).abs();
          if (pageDelta <= 1) {
            _pageController.animateToPage(
              pageIndex,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeInOut,
            );
          } else {
            _pageController.jumpToPage(pageIndex);
          }
        }
      }
    });
    _permissionGrantedEvent = Bus.instance.on<PermissionGrantedEvent>().listen((
      event,
    ) async {
      if (mounted) {
        setState(() {});
      }
    });
    _firstImportEvent = Bus.instance.on<SyncStatusUpdate>().listen((
      event,
    ) async {
      if (mounted && event.status == SyncStatus.completedFirstGalleryImport) {
        Future.delayed(Duration.zero, () {
          if (mounted) {
            setState(() {});
            syncWidget();
          }
        });
      }
    });
    _initMediaShareSubscription();

    _homepageSwipeToSelectInProgressEventSubscription = Bus.instance
        .on<HomepageSwipeToSelectInProgressEvent>()
        .listen((inProgress) {
          _swipeToSelectInProgressNotifier.value = inProgress.isInProgress;
        });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshPhotoPermissions());
    }
  }

  Future<void> _refreshPhotoPermissions() async {
    final hadFullAccess = permissionService.hasGrantedFullPermission();
    await permissionService.refreshPermission();
    if (mounted) setState(() {});
    if (hadFullAccess != permissionService.hasGrantedFullPermission()) {
      await MemoryHomeWidgetService.instance.checkPendingMemorySync();
    }
  }

  Future<void> syncWidget() async {
    await Future.delayed(const Duration(seconds: 5));

    _logger.info("Syncing home widget");
    await MemoryHomeWidgetService.instance.checkPendingMemorySync();
  }

  bool get _isGuestViewActive =>
      AppNavigationService.instance.isGuestViewActive;

  void _selectedFilesListener() {
    _hasSelectedFilesNotifier.value = _selectedFiles.files.isNotEmpty;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _selectedFiles.removeListener(_selectedFilesListener);
    _hasSelectedFilesNotifier.dispose();
    _tabChangedEventSubscription.cancel();
    _permissionGrantedEvent.cancel();
    _firstImportEvent.cancel();
    _intentDataStreamSubscription?.cancel();
    isOnSearchTabNotifier.dispose();
    _isAlbumsSearchActiveNotifier.dispose();
    _shouldAlbumsSearchConsumeBackNotifier.dispose();
    _shouldSearchTabSearchConsumeBackNotifier.dispose();
    _pageController.dispose();
    _homepageSwipeToSelectInProgressEventSubscription.cancel();
    _swipeToSelectInProgressNotifier.dispose();
    _selectedTabIndexNotifier.dispose();
    super.dispose();
  }

  void _initMediaShareSubscription() {
    _intentDataStreamSubscription = ReceiveSharingIntent.instance
        .getMediaStream()
        .listen(
          (List<SharedMediaFile> value) {
            unawaited(_handleSharedMediaStream(value));
          },
          onError: (err) {
            _logger.severe("getIntentDataStream error: $err");
          },
        );
    ReceiveSharingIntent.instance.getInitialMedia().then((
      List<SharedMediaFile> value,
    ) {
      unawaited(_handleSharedMediaStream(value));
    });
  }

  Future<void> _handleSharedMediaStream(List<SharedMediaFile> value) async {
    if (!mounted || _isGuestViewActive) return;

    if (await _consumeAndroidMediaViewIntent()) {
      if (!mounted || _isGuestViewActive) return;
      _scheduleMediaViewFallbackNavigation();
      return;
    }

    if (!mounted || _isGuestViewActive || value.isEmpty) return;
    final file = value.first;
    if (!isLocalGalleryMedia(file.path, file.mimeType)) return;
    await ReceiveSharingIntent.instance.reset();
    if (!mounted || _isGuestViewActive) return;
    unawaited(
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => FileViewer(sharedMediaFile: file)),
      ),
    );
  }

  Future<bool> _consumeAndroidMediaViewIntent() async {
    if (!Platform.isAndroid || _isGuestViewActive) {
      return false;
    }

    final mediaExtensionAction = await initIntentAction();
    if (!mounted || _isGuestViewActive) return false;

    final isMediaView = _isMediaViewAction(mediaExtensionAction);
    if (isMediaView) {
      _logger.info("Consuming shared media callback for Android media view");
      await ReceiveSharingIntent.instance.reset();
      if (!mounted || _isGuestViewActive) return false;
    }

    AppLifecycleService.instance.setMediaExtensionAction(mediaExtensionAction);
    return isMediaView;
  }

  bool _isMediaViewAction(MediaExtentionAction action) {
    return action.action == IntentAction.view &&
        (action.type == MediaType.image || action.type == MediaType.video);
  }

  void _scheduleMediaViewFallbackNavigation() {
    if (_mediaViewFallbackNavigationScheduled) {
      return;
    }
    _mediaViewFallbackNavigationScheduled = true;
    Future<void>.delayed(const Duration(milliseconds: 200), () {
      _mediaViewFallbackNavigationScheduled = false;
      if (!mounted ||
          _isGuestViewActive ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      unawaited(
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) {
              return const FileViewer();
            },
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    _logger.info("Building home_Widget with tab $_selectedTabIndex");
    final enableDrawer = _shouldEnableDrawer();
    final action = AppLifecycleService.instance.mediaExtensionAction.action;
    final isOnLocalGalleryPermissionScreen = _shouldShowPermissionWidget();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_selectedTabIndex == 0) {
          if (_selectedFiles.files.isNotEmpty) {
            _selectedFiles.clearAll();
            return;
          }
          if (_isDrawerOpen()) {
            Navigator.pop(context);
          } else if (Platform.isAndroid && action == IntentAction.main) {
            unawaited(MoveToBackground.moveTaskToBack());
          } else {
            Navigator.pop(context);
          }
          return;
        }
        if (_selectedTabIndex == 1) {
          if (_shouldAlbumsSearchConsumeBackNotifier.value) {
            _isAlbumsSearchActiveNotifier.value = false;
            return;
          }
          if (_isAlbumsSearchActiveNotifier.value) {
            _isAlbumsSearchActiveNotifier.value = false;
          }
        }
        if (_selectedTabIndex == searchTabIndex) {
          if (_shouldSearchTabSearchConsumeBackNotifier.value) {
            Bus.instance.fire(ClearAndUnfocusSearchBar());
            return;
          }
        }
        Bus.instance.fire(TabChangedEvent(0, TabChangedEventSource.backButton));
      },
      child: Scaffold(
        key: _scaffoldKey,
        drawerScrimColor: getEnteColorScheme(context).strokeFainter,
        drawerEnableOpenDragGesture: false,
        drawer: enableDrawer
            ? ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width < 600
                      ? double.infinity
                      : 430,
                ),
                child: const Drawer(
                  width: double.infinity,
                  shape: RoundedRectangleBorder(),
                  child: SettingsPage(),
                ),
              )
            : null,
        onDrawerChanged: (isOpened) {
          if (isOpened) {
            Bus.instance.fire(OpenedSettingsEvent());
          }
        },
        body: _TickerModeWhileRouteIsCurrent(child: Builder(builder: _getBody)),

        // Keep an AppBar so the status bar color follows the current screen.
        appBar: isOnLocalGalleryPermissionScreen
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(0),
                child: ValueListenableBuilder<bool>(
                  valueListenable: isOnSearchTabNotifier,
                  builder: (context, isOnSearchTab, _) {
                    return AnimatedBuilder(
                      animation: IndexOfStackNotifier(),
                      builder: (context, _) {
                        final colorScheme = getEnteColorScheme(context);
                        final resultsBackground = EnteTheme.isDark(context)
                            ? colorScheme.backgroundColour
                            : colorScheme.backgroundElevated2;
                        final isSearchResults =
                            isOnSearchTab && IndexOfStackNotifier().index == 1;
                        return AppBar(
                          backgroundColor: isSearchResults
                              ? resultsBackground
                              : colorScheme.backgroundColour,
                        );
                      },
                    );
                  },
                ),
              ),
        resizeToAvoidBottomInset: false,
      ),
    );
  }

  Widget _getBody(BuildContext context) {
    if (_shouldShowPermissionWidget()) {
      return const GrantPermissionsWidget();
    }

    return Stack(
      children: [
        Builder(
          builder: (context) {
            return ListenableBuilder(
              listenable: Listenable.merge([
                _swipeToSelectInProgressNotifier,
                _hasSelectedFilesNotifier,
              ]),
              builder: (context, child) {
                final isPageScrollLocked =
                    _swipeToSelectInProgressNotifier.value ||
                    _hasSelectedFilesNotifier.value;
                return ValueListenableBuilder<int>(
                  valueListenable: _selectedTabIndexNotifier,
                  builder: (context, selectedTabIndex, _) {
                    return ExtentsPageView(
                      onPageChanged: (page) {
                        if (page >= homeTabIndices.length) return;
                        Bus.instance.fire(
                          TabChangedEvent(
                            homeTabIndices[page],
                            TabChangedEventSource.pageView,
                          ),
                        );
                      },
                      controller: _pageController,
                      openDrawer: Scaffold.of(context).openDrawer,
                      physics: isPageScrollLocked
                          ? const NeverScrollableScrollPhysics()
                          : const NoLeftBounceScrollPhysics(),
                      children: [
                        _buildTab(0, selectedTabIndex, child!),
                        _buildTab(
                          1,
                          selectedTabIndex,
                          AlbumsTab(
                            isActive: selectedTabIndex == 1,
                            isSearchActiveNotifier:
                                _isAlbumsSearchActiveNotifier,
                            shouldConsumeBackNotifier:
                                _shouldAlbumsSearchConsumeBackNotifier,
                          ),
                        ),
                        _buildTab(
                          3,
                          selectedTabIndex,
                          SearchTab(
                            shouldConsumeBackNotifier:
                                _shouldSearchTabSearchConsumeBackNotifier,
                            isOnSearchTab: isOnSearchTabNotifier,
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
              child: HomeGalleryWidget(
                header: HeaderWidget(
                  key: ValueKey(
                    permissionService.hasGrantedLimitedPermissions(),
                  ),
                ),
                footer: const SizedBox(height: 160),
                selectedFiles: _selectedFiles,
              ),
            );
          },
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: MediaQuery.systemGestureInsetsOf(context).bottom,
          child: const AbsorbPointer(child: SizedBox.expand()),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: ValueListenableBuilder(
            valueListenable: isOnSearchTabNotifier,
            builder: (context, value, child) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  HomeBottomNavigationBar(
                    _selectedFiles,
                    selectedTabIndex: _selectedTabIndex,
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildTab(int tabIndex, int selectedTabIndex, Widget child) {
    final isSelected = tabIndex == selectedTabIndex;
    return ClipRect(
      child: HeroMode(
        enabled: isSelected,
        child: TickerMode(enabled: isSelected, child: child),
      ),
    );
  }

  bool _isDrawerOpen() {
    return _scaffoldKey.currentState?.isDrawerOpen ?? false;
  }

  void _onDidReceiveNotificationResponse(
    NotificationResponse notificationResponse,
  ) {
    if (!mounted || _isGuestViewActive || _shouldShowPermissionWidget()) {
      return;
    }
    if (supportsDeviceFolders &&
        ritualsService.isRitualNotification(notificationResponse.payload)) {
      unawaited(openRitual(context, notificationResponse.payload!));
    } else if (isOnThisDayNotification(notificationResponse.payload)) {
      unawaited(memoriesCacheService.goToOnThisDayMemory());
    }
  }

  bool _shouldEnableDrawer() => localSettings.isAppModeSet;

  bool _shouldShowPermissionWidget() {
    return !localSettings.isAppModeSet ||
        !permissionService.hasGrantedPermissions();
  }
}

class _TickerModeWhileRouteIsCurrent extends StatelessWidget {
  const _TickerModeWhileRouteIsCurrent({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TickerMode(
      enabled: ModalRoute.isCurrentOf(context) ?? true,
      child: child,
    );
  }
}
