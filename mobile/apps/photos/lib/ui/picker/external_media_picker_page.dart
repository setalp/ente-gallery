import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart" show ValueListenable;
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:logging/logging.dart";
import "package:media_extension/media_extension.dart";
import "package:media_extension/media_extension_action_types.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file_load_result.dart";
import "package:photos/models/gallery_type.dart";
import "package:photos/models/search/device_album_search_result.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/search_result.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/module/download/file.dart";
import "package:photos/services/search_query_service.dart";
import "package:photos/services/search_service.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/components/selection_preview_button.dart";
import "package:photos/ui/device_picker/device_picker_controller.dart";
import "package:photos/ui/device_picker/device_picker_page.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/ui/picker/local_media_picker_search.dart";
import "package:photos/ui/viewer/file/detail_page.dart";
import "package:photos/ui/viewer/gallery/gallery.dart";
import "package:photos/ui/viewer/gallery/state/boundary_reporter_mixin.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";
import "package:photos/ui/viewer/gallery/swipe_selection_wrapper.dart";
import "package:photos/ui/viewer/search/search_suggestions.dart";
import "package:photos/utils/file_sort_util.dart";

typedef _PickerSearchResults = ({
  List<EnteFile> files,
  List<SearchResult> suggestions,
});

class ExternalMediaPickerPage extends StatelessWidget {
  final MediaType? requestedType;
  final bool allowMultiple;

  const ExternalMediaPickerPage({
    this.requestedType,
    this.allowMultiple = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final requestType = switch (requestedType) {
      MediaType.image => RequestType.image,
      MediaType.video => RequestType.video,
      null => RequestType.common,
    };
    return DevicePickerPage(
      requestType: requestType,
      selectionLimit: allowMultiple ? null : 1,
      contentBuilder: (local) =>
          _Picker(allowMultiple: allowMultiple, local: local),
    );
  }
}

class _Picker extends StatefulWidget {
  const _Picker({required this.allowMultiple, required this.local});

  final bool allowMultiple;
  final DevicePickerContents local;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> with WidgetsBindingObserver {
  final _selectedFiles = SelectedFiles(dedupeByUploadID: true);
  final _logger = Logger("ExternalMediaPicker");
  final _searchQueryService = SearchQueryService(SearchService.instance);
  late final StreamSubscription<LocalPhotosUpdatedEvent> _subscription;
  int _searchGeneration = 0;
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _headerScrollController = ScrollController();
  final _searchDebouncer = Debouncer(const Duration(milliseconds: 314));
  Stream<_PickerSearchResults>? _searchResults;
  GenericSearchResult? _searchResult;
  String _browseOriginQuery = "";
  String _query = "";
  bool _keyboardVisible = false;
  bool _keyboardRequested = false;
  bool _backStartedInSearch = false;
  bool _showAlbums = false;
  bool _isBusy = false;
  List<EnteFile>? _preparingFiles;
  final _showProgress = ValueNotifier(false);

  bool _refreshingDevice = false;
  Completer<void>? _deviceCheck;
  bool _deviceCheckFailed = false;
  ({Route<dynamic> route, List<EnteFile> files})? _preview;
  bool get _verifyingAccess => _deviceCheck != null || _deviceCheckFailed;
  AssetPathEntity? get _deviceFolder => widget.local.model.browsedFolder;

  bool get _isBrowsingResult => _searchResult != null || _deviceFolder != null;
  bool get _isShowingAlbums =>
      _showAlbums && _query.isEmpty && !_isBrowsingResult;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final device = widget.local.model;
    _refreshingDevice = device.refreshing;
    if (_refreshingDevice) _deviceCheck = Completer<void>();
    device.addListener(_deviceChanged);
    _subscription = Bus.instance.on<LocalPhotosUpdatedEvent>().listen((event) {
      if (_query.isEmpty || !device.hasAccess || device.refreshing) return;
      if (event.mayIncludeRemovals && _searchResults != null) {
        setState(() => _searchResults = null);
      }
      if (!_searchDebouncer.isActive()) _scheduleSearch();
    });
  }

  void _deviceChanged() {
    final device = widget.local.model;
    if (_refreshingDevice == device.refreshing) return;
    _refreshingDevice = device.refreshing;
    if (device.refreshing) {
      _deviceCheck?.complete();
      _deviceCheck = Completer<void>();
      ++_searchGeneration;
      _searchDebouncer.cancelDebounce();
      _searchResults = null;
    } else {
      if (!device.hasAccess || device.error != null) {
        if (!device.hasAccess) {
          _removeUnavailable(_selectedFiles.files.toSet());
          if (_searchResult != null) {
            _searchResult = null;
            _searchController.text = _query = _browseOriginQuery;
          }
        }
        _closePreview();
        _finishDeviceCheck(failed: device.error != null);
        return;
      }
      if (_query.isNotEmpty) _scheduleSearch();
      if (_selectedFiles.files.isNotEmpty ||
          _searchResult != null ||
          _preview != null) {
        unawaited(_checkLocalMedia(device));
      } else {
        _finishDeviceCheck();
      }
    }
  }

  void _finishDeviceCheck({bool failed = false}) {
    _deviceCheckFailed = failed;
    _deviceCheck?.complete();
    _deviceCheck = null;
  }

  void _removeUnavailable(Set<EnteFile> files) {
    if (!files.any(_selectedFiles.isFileSelected)) return;
    _selectedFiles.unSelectAll(files);
    if (ModalRoute.of(context)?.isCurrent == true ||
        _preview?.route.isCurrent == true) {
      showToastComponent(context, context.strings.devicePickerSelectionChanged);
    }
  }

  void _trackPreview(Route<dynamic> route, List<EnteFile> files) {
    if (identical(_preview?.route, route)) return;
    _preview = (route: route, files: files);
    unawaited(
      route.popped.then((_) {
        if (_preview?.route == route) _preview = null;
      }),
    );
  }

  void _closePreview() {
    final route = _preview?.route;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  Future<void> _checkLocalMedia(DevicePickerController device) async {
    final check = _deviceCheck;
    final selected = _selectedFiles.files.toList();
    final resultFiles = _searchResult?.resultFiles();
    final preview = _preview;
    bool isCurrent() => mounted && identical(_deviceCheck, check);
    try {
      final missingIDs =
          [
              ...selected,
              ...?resultFiles,
              ...?preview?.files,
            ].map((file) => file.localID).nonNulls.toSet()
            ..removeWhere(device.hasLoadedMedia);
      final remaining = await accessiblePickerAssets(
        device,
        missingIDs,
        isCurrent,
      );
      if (!isCurrent()) return;
      missingIDs.removeAll(remaining.keys);
      bool missing(EnteFile file) =>
          file.localID == null || missingIDs.contains(file.localID);
      _removeUnavailable(selected.where(missing).toSet());
      if (preview != null &&
          preview == _preview &&
          preview.files.any(missing)) {
        _closePreview();
      }
      resultFiles?.removeWhere(missing);
      setState(_finishDeviceCheck);
    } catch (error, stack) {
      _logger.warning("Could not check device media", error, stack);
      if (!isCurrent()) return;
      _closePreview();
      setState(() => _finishDeviceCheck(failed: true));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (visible) _keyboardRequested = false;
    if (_keyboardVisible && !visible && _backStartedInSearch) {
      _searchFocusNode.unfocus();
    }
    _keyboardVisible = visible;
    if (!visible &&
        _headerScrollController.hasClients &&
        _headerScrollController.offset != 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _headerScrollController.hasClients) {
          _headerScrollController.jumpTo(0);
        }
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _finishDeviceCheck();
    widget.local.model.removeListener(_deviceChanged);
    _searchDebouncer.cancelDebounce();
    unawaited(_subscription.cancel());
    _searchController.dispose();
    _searchFocusNode.dispose();
    _headerScrollController.dispose();
    _showProgress.dispose();
    _selectedFiles.dispose();
    super.dispose();
  }

  void _search(String value) {
    if (_isBrowsingResult) return;
    final query = value.trim();
    if (query == _query) return;
    _searchDebouncer.cancelDebounce();
    setState(() {
      _query = query;
      _searchResults = null;
    });
    if (query.isEmpty) {
      _searchGeneration++;
      return;
    }
    _scheduleSearch();
  }

  void _scheduleSearch() {
    final generation = ++_searchGeneration;
    _searchDebouncer.run(() async {
      if (!mounted || _query.isEmpty) return;
      setState(() => _searchResults = _findFiles(_query, generation));
    });
  }

  Stream<_PickerSearchResults> _findFiles(String query, int generation) async* {
    try {
      final device = widget.local.model;
      final batches = _searchQueryService.search(
        context,
        query,
        deviceAlbumSearch: () => searchLocalPickerAlbums(device, query),
      );
      final localFiles = <String, EnteFile?>{};
      bool isCurrent() => mounted && generation == _searchGeneration;
      var fileMatches = <EnteFile>[];
      final suggestions = <SearchResult>[];
      await for (final batch in batches) {
        if (!device.hasAccess || !isCurrent()) return;
        await resolveLocalSearchFiles(
          device,
          batch.whereType<GenericSearchResult>().expand(
            (result) => result.resultFiles(),
          ),
          localFiles,
          isCurrent,
        );
        if (!isCurrent()) return;
        var changed = false;
        for (final result in batch) {
          if (result is DeviceAlbumSearchResult) {
            suggestions.add(result);
            changed = true;
          } else if (result is GenericSearchResult) {
            final files = localPickerMatches(result, localFiles);
            if (files.isEmpty) continue;
            changed = true;
            if (result.type() == ResultType.file) {
              sortFilesByGalleryTime(files);
              fileMatches = [...fileMatches, ...files];
            } else {
              suggestions.add(
                GenericSearchResult(
                  result.type(),
                  result.name(),
                  files,
                  params: result.params,
                ),
              );
            }
          }
        }
        if (changed) {
          yield (files: fileMatches, suggestions: suggestions.toList());
        }
      }
    } catch (error, stack) {
      _logger.warning("Could not search picker media", error, stack);
      rethrow;
    }
  }

  void _browse(VoidCallback open) {
    if (_isBusy || _isBrowsingResult) return;
    final query = _query;
    _dismissSearch();
    _searchController.clear();
    _search("");
    setState(() {
      _browseOriginQuery = query;
      open();
    });
  }

  void _openFolder(AssetPathEntity folder, {bool filenameMatches = false}) {
    final device = widget.local.model;
    _browse(
      () =>
          unawaited(device.openAlbum(folder, filenameMatches: filenameMatches)),
    );
  }

  void _openSearchFolder(DeviceAlbumSearchResult result) {
    final folder = widget.local.model.albums
        .where((album) => album.id == result.deviceCollection.id)
        .firstOrNull;
    if (folder != null) _openFolder(folder);
  }

  Future<void> _previewSelection() async {
    if (_isBusy || _selectedFiles.files.isEmpty) return;
    _dismissSearch();
    setState(() => _isBusy = true);
    final files = _selectedFiles.files.toList();
    final bool? shouldAdd;
    try {
      shouldAdd = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) => SelectionState.preview(
            files: files,
            onPreview: _trackPreview,
            selectedFiles: _selectedFiles,
            child: Theme(
              data: darkThemeData,
              child: Builder(
                builder: (previewContext) =>
                    AnnotatedRegion<SystemUiOverlayStyle>(
                      value: SystemUiOverlayStyle.light.copyWith(
                        systemNavigationBarColor:
                            previewContext.componentColors.backgroundBase,
                      ),
                      child: DetailPage(
                        DetailPageConfiguration(
                          files,
                          files.length - 1,
                          "external_media_picker_selection",
                          mode: DetailPageMode.selection,
                          showEditAction: false,
                          showGalleryFilmstrip: true,
                          selectionLimit: widget.allowMultiple ? null : 1,
                          onBackPressed: (context) => Navigator.pop(context),
                          onSelectionRemoved: (file) =>
                              _selectedFiles.unSelectAll({file}),
                        ),
                        bottomBar: _PickerActionBar(
                          selectedFiles: _selectedFiles,
                          isCompleting: false,
                          onAdd: () async =>
                              Navigator.pop(previewContext, true),
                        ),
                      ),
                    ),
              ),
            ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
    if (!mounted || shouldAdd != true) return;
    if (files.length == _selectedFiles.files.length &&
        files.every(_selectedFiles.isFileSelected)) {
      await _completeSelection();
    }
  }

  Future<List<String>?> _localPickerUris(
    DevicePickerController device,
    List<EnteFile> selected,
  ) async {
    final route = ModalRoute.of(context);
    bool current() =>
        mounted &&
        identical(_preparingFiles, selected) &&
        route?.isCurrent == true;
    bool canReturn() =>
        !_deviceCheckFailed &&
        device.hasAccess &&
        _selectedFiles.files.containsAll(selected);
    while (current()) {
      if (_deviceCheck case final check?) {
        await check.future;
        continue;
      }
      if (!canReturn()) return null;
      final albums = device.albums;
      try {
        final assets = await accessiblePickerAssets(
          device,
          selected.map((file) => file.localID).nonNulls,
          current,
        );
        if (!current()) return null;
        if (_deviceCheck != null || !identical(albums, device.albums)) continue;
        final missing = selected.where((file) {
          final asset = assets[file.localID];
          return asset == null || file.title != asset.title;
        }).toSet();
        if (missing.isNotEmpty) {
          _removeUnavailable(missing);
          return null;
        }
        final uris = <String>[];
        for (final file in selected) {
          final uri =
              await assets[file.localID]!.getMediaUrl() ??
              (await getFile(file))?.uri.toString();
          if (!current()) return null;
          if (uri == null) throw StateError("Could not prepare device item");
          uris.add(uri);
        }
        final changed = await _selectedFiles.identities?.changed(selected);
        if (!current()) return null;
        if (changed != null && changed.isNotEmpty) {
          _removeUnavailable(changed);
          return null;
        }
        while (_deviceCheck != null) {
          await _deviceCheck!.future;
          if (!current()) return null;
        }
        if (!identical(albums, device.albums)) continue;
        return current() && canReturn() ? uris : null;
      } catch (_) {
        if (!current()) return null;
        if (_deviceCheck == null && identical(albums, device.albums)) rethrow;
      }
    }
    return null;
  }

  Future<void> _completeSelection() async {
    if (_isBusy || _selectedFiles.files.isEmpty) {
      return;
    }
    final selectedFiles = _selectedFiles.files.toList();
    setState(() {
      _isBusy = true;
      _preparingFiles = selectedFiles;
    });
    bool isCurrent() => mounted && identical(_preparingFiles, selectedFiles);
    final progressDelay = Timer(const Duration(milliseconds: 300), () {
      if (isCurrent()) _showProgress.value = true;
    });

    try {
      final uris = await _localPickerUris(widget.local.model, selectedFiles);
      if (!isCurrent() || uris == null) return;
      if (uris.isEmpty || !_selectedFiles.files.containsAll(selectedFiles)) {
        throw StateError("Picker selection is no longer available");
      }
      await _finishPicker(
        () => uris.length == 1
            ? MediaExtension().setResult(uris.first)
            : MediaExtension().setResults(uris),
      );
    } catch (error, stack) {
      if (!mounted || !isCurrent()) return;
      _logger.warning("Could not prepare picker selection", error, stack);
      showShortToast(context, context.strings.somethingWentWrong);
    } finally {
      progressDelay.cancel();
      if (isCurrent()) {
        _showProgress.value = false;
        setState(() {
          _isBusy = false;
          _preparingFiles = null;
        });
      }
    }
  }

  Future<void> _finishPicker(Future<void> Function() finish) async {
    if (_isBusy && _preparingFiles == null) return;
    setState(() {
      _isBusy = true;
      _preparingFiles = null;
    });
    try {
      await finish();
    } catch (error) {
      _logger.warning("Could not return picker result (${error.runtimeType})");
      if (mounted) showShortToast(context, context.strings.somethingWentWrong);
    } finally {
      if (mounted) {
        _showProgress.value = false;
        setState(() => _isBusy = false);
      }
    }
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent) _backStartedInSearch = false;
    return (_editingSearch || _backStartedInSearch) &&
        ModalRoute.isCurrentOf(context) == true;
  }

  bool get _editingSearch =>
      _searchFocusNode.hasFocus && (_keyboardVisible || _keyboardRequested);

  @override
  void handleCommitBackGesture() => _dismissSearch();

  void _dismissSearch() {
    _backStartedInSearch = _keyboardRequested = false;
    _searchFocusNode.unfocus();
  }

  Future<void> _handleBack() async {
    final dismissInput = _editingSearch || _backStartedInSearch;
    _dismissSearch();
    if (dismissInput) return;
    if (_isBusy || (_refreshingDevice && _isBrowsingResult)) {
      return;
    }
    if (_query.isNotEmpty) {
      _searchController.clear();
      _search("");
      return;
    }
    if (_isBrowsingResult) {
      if (_deviceFolder != null) {
        final recent = widget.local.model.recentAlbum;
        if (recent != null) unawaited(widget.local.model.openAlbum(recent));
      }
      setState(() => _searchResult = null);
      _searchController.text = _browseOriginQuery;
      _search(_browseOriginQuery);
      return;
    }
    if (_selectedFiles.files.isNotEmpty) {
      _selectedFiles.clearAll();
      return;
    }
    await _finishPicker(MediaExtension().cancelResult);
  }

  @override
  Widget build(BuildContext context) {
    final local = widget.local;
    final previewButton = ListenableBuilder(
      listenable: _selectedFiles,
      builder: (context, _) => _selectedFiles.files.isEmpty || _verifyingAccess
          ? const SizedBox.shrink()
          : SizedBox.square(
              dimension: 48,
              child: SelectionPreviewButton(
                file: _selectedFiles.files.last,
                count: _selectedFiles.files.length,
                onTap: _isBusy ? null : _previewSelection,
              ),
            ),
    );
    final addButton = _PickerActionBar(
      selectedFiles: _selectedFiles,
      isCompleting: _isBusy || _verifyingAccess,
      onAdd: _completeSelection,
      showProgress: _showProgress,
    );
    final deviceStatus = _deviceCheckFailed && _deviceCheck == null
        ? Center(
            child: ButtonComponent(
              label: context.strings.retry,
              onTap: () => local.model.refresh(),
            ),
          )
        : _verifyingAccess
        ? const Center(child: LoadingComponent())
        : null;
    final localResultFiles = _searchResult?.resultFiles();
    final isBrowsingResult = _isBrowsingResult;
    final bottomPadding = Spacing.md + MediaQuery.paddingOf(context).bottom;
    Widget revealTabs(Widget tabs) {
      final visible = !_keyboardVisible && _query.isEmpty;
      const hidden = SizedBox(width: double.infinity);
      if (MediaQuery.disableAnimationsOf(context)) {
        return visible ? tabs : hidden;
      }
      return AnimatedCrossFade(
        duration: Motion.standard,
        sizeCurve: Curves.easeOutCubic,
        crossFadeState: visible
            ? CrossFadeState.showSecond
            : CrossFadeState.showFirst,
        firstChild: hidden,
        secondChild: tabs,
      );
    }

    final pickerHeader = Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Spacing.md,
            vertical: Spacing.sm,
          ),
          child: TapRegion(
            groupId: _searchController,
            onTapOutside: (event) {
              _backStartedInSearch =
                  _editingSearch &&
                  isSystemBackGestureEdge(context, event.position.dx);
              if (!_backStartedInSearch) _dismissSearch();
            },
            onTapUpOutside: (event) {
              if (_backStartedInSearch &&
                  isSystemBackGestureEdge(context, event.position.dx)) {
                _dismissSearch();
              }
            },
            child: TapRegion(
              onTapInside: (_) {
                _backStartedInSearch = false;
                _keyboardRequested = !_keyboardVisible;
              },
              child: TextInputComponent(
                groupId: _searchFocusNode,
                controller: _searchController,
                focusNode: _searchFocusNode,
                hintText: context.strings.searchPhotosPeoplePlaces,
                isClearable: true,
                isDisabled: _isBusy,
                prefix: HugeIcon(
                  icon: HugeIcons.strokeRoundedSearch01,
                  size: 18,
                  color: context.componentColors.textLight,
                ),
                onChanged: _search,
              ),
            ),
          ),
        ),
        revealTabs(
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Spacing.md,
              0,
              Spacing.md,
              Spacing.sm,
            ),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                spacing: Spacing.sm,
                runSpacing: Spacing.sm,
                children: [
                  for (final (showAlbums, label) in [
                    (false, context.strings.photos),
                    (true, context.strings.galleryFolders),
                  ])
                    FilterChipComponent(
                      label: label,
                      showSelectedTrailing: false,
                      state: _showAlbums == showAlbums
                          ? FilterChipComponentState.selected
                          : FilterChipComponentState.unselected,
                      onChanged: _isBusy
                          ? null
                          : (_) => setState(() {
                              _showAlbums = showAlbums;
                            }),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    Widget gallery({required List<EnteFile> files, Widget? header}) => Gallery(
      key: ValueKey((_searchResult, _query, files)),
      initialFiles: files,
      asyncLoader: (start, end, {limit, asc}) async {
        final result = files
            .where(
              (file) =>
                  (file.creationTime ?? 0) >= start &&
                  (file.creationTime ?? 0) <= end,
            )
            .toList();
        return FileLoadResult(result, false);
      },
      reloadEvent: Bus.instance.on<LocalPhotosUpdatedEvent>(),
      tagPrefix: "external_media_picker",
      selectedFiles: _selectedFiles,
      header: header,
      scrollInitialPlaceholder: true,
      footer: SizedBox(height: bottomPadding),
      inSelectionMode: true,
      limitSelectionToOne: !widget.allowMultiple,
      showSelectAll: false,
      disableSelection: _isBusy,
      emptyState: Center(child: Text(context.strings.noResultsFound)),
      galleryType: GalleryType.homepage,
      enableFileGrouping: _searchResult?.type() != ResultType.magic,
      reloadDebounceTime: const Duration(seconds: 2),
      reloadDebounceExecutionInterval: const Duration(seconds: 5),
      priorityReloadDebounceTime: const Duration(milliseconds: 200),
    );

    Widget withGalleryTopBoundary(Widget child) => LayoutBuilder(
      builder: (context, _) {
        final boundaries = GalleryBoundariesProvider.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          final box = context.findRenderObject() as RenderBox?;
          if (box != null && box.hasSize) {
            boundaries?.setTopBoundary(box.localToGlobal(Offset.zero).dy);
          }
        });
        return child;
      },
    );

    Widget content;
    if (deviceStatus != null) {
      content = deviceStatus;
    } else if (!local.model.hasAccess) {
      content = local.media(_selectedFiles);
    } else if (_query.isNotEmpty) {
      content = StreamBuilder<_PickerSearchResults>(
        // A refresh can complete without yielding a batch for the same query.
        key: ObjectKey(_searchResults),
        stream: _searchResults,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(child: Text(context.strings.somethingWentWrong));
          }
          if (!snapshot.hasData &&
              snapshot.connectionState != ConnectionState.done) {
            return const Center(child: LoadingComponent());
          }
          final files = snapshot.data?.files ?? <EnteFile>[];
          final suggestions = snapshot.data?.suggestions ?? <SearchResult>[];
          final header = suggestions.isEmpty
              ? null
              : Padding(
                  padding: const EdgeInsets.all(Spacing.md),
                  child: SearchResultsSectionsWidget(
                    query: _query,
                    results: suggestions,
                    resultBuilder: (result) => SearchResultsWidgetGenerator(
                      result,
                      onResultTap: () => switch (result) {
                        PickerFilenameResult() => _openFolder(
                          result.album,
                          filenameMatches: true,
                        ),
                        DeviceAlbumSearchResult() => _openSearchFolder(result),
                        GenericSearchResult() => _browse(
                          () => _searchResult = result,
                        ),
                        _ => null,
                      },
                    ),
                  ),
                );
          if (files.isEmpty && header != null) {
            return ListView(
              padding: EdgeInsets.only(bottom: bottomPadding),
              children: [header],
            );
          }
          return gallery(files: files, header: header);
        },
      );
    } else if (localResultFiles == null) {
      content = _isShowingAlbums
          ? local.albums(_openFolder)
          : withGalleryTopBoundary(local.media(_selectedFiles));
    } else if (_searchResult?.type() == ResultType.magic) {
      content = withGalleryTopBoundary(gallery(files: localResultFiles));
    } else {
      content = gallery(files: localResultFiles);
    }

    final picker = PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          return;
        }
        unawaited(_handleBack());
      },
      child: GalleryBoundariesProvider(
        child: GalleryFilesState(
          child: SelectionState(
            selectedFiles: _selectedFiles,
            respectSystemGestureInsets: true,
            onPreview: _trackPreview,
            child: Scaffold(
              backgroundColor: context.componentColors.backgroundBase,
              appBar: AppBar(
                backgroundColor: context.componentColors.backgroundBase,
                surfaceTintColor: Colors.transparent,
                elevation: 0,
                scrolledUnderElevation: 0,
                leading: TapRegion(
                  groupId: _searchController,
                  child: IconButton(
                    tooltip: context.strings.back,
                    icon: const Icon(Icons.arrow_back, size: IconSizes.medium),
                    onPressed: _preparingFiles != null
                        ? () => _finishPicker(MediaExtension().cancelResult)
                        : _isBusy
                        ? null
                        : _handleBack,
                  ),
                ),
                title: AnimatedBuilder(
                  animation: _selectedFiles,
                  builder: (context, _) {
                    final selectedCount = _selectedFiles.files.length;
                    return Text(
                      _searchResult?.name() ??
                          _deviceFolder?.name ??
                          (selectedCount == 0
                              ? context.strings.selectItemsToAdd
                              : context.strings.selectedPhotos(
                                  count: selectedCount,
                                )),
                      style: getEnteTextTheme(context).largeBold,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    );
                  },
                ),
                actions: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: Spacing.sm),
                    child: previewButton,
                  ),
                ],
              ),
              body: LayoutBuilder(
                builder: (context, constraints) => Column(
                  children: [
                    Expanded(
                      child: CustomScrollView(
                        controller: _headerScrollController,
                        primary: false,
                        physics: _keyboardVisible
                            ? null
                            : const NeverScrollableScrollPhysics(),
                        slivers: [
                          if (!isBrowsingResult)
                            SliverToBoxAdapter(child: pickerHeader),
                          SliverFillRemaining(
                            child: ClipRect(
                              child: AbsorbPointer(
                                absorbing: _isBusy,
                                child: content,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight,
                      ),
                      child: SingleChildScrollView(
                        primary: false,
                        child: addButton,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return TextFieldTapRegion(groupId: _searchFocusNode, child: picker);
  }
}

class _PickerActionBar extends StatefulWidget {
  final SelectedFiles selectedFiles;
  final bool isCompleting;
  final Future<void> Function() onAdd;
  final ValueListenable<bool>? showProgress;

  const _PickerActionBar({
    required this.selectedFiles,
    required this.isCompleting,
    required this.onAdd,
    this.showProgress,
  });

  @override
  State<_PickerActionBar> createState() => _PickerActionBarState();
}

class _PickerActionBarState extends State<_PickerActionBar>
    with BoundaryReporter {
  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([widget.selectedFiles, widget.showProgress]),
      builder: (context, _) {
        final selectedCount = widget.selectedFiles.files.length;
        final progressLabel = widget.showProgress?.value == true
            ? context.strings.pleaseWait
            : null;
        final bar = AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          child: selectedCount == 0
              ? const SizedBox.shrink()
              : ColoredBox(
                  color: context.componentColors.backgroundBase,
                  child: SafeArea(
                    top: false,
                    child: PickerAddButton(
                      isDisabled: widget.isCompleting,
                      onTap: widget.onAdd,
                      progressLabel: progressLabel,
                    ),
                  ),
                ),
        );
        return GalleryBoundariesProvider.of(context) == null
            ? bar
            : boundaryWidget(position: BoundaryPosition.bottom, child: bar);
      },
    );
  }
}
