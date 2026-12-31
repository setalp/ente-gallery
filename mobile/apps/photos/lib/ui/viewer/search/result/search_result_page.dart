import 'package:flutter/material.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file_load_result.dart';
import 'package:photos/models/gallery_type.dart';
import 'package:photos/models/search/search_result.dart';
import 'package:photos/models/search/search_types.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/services/search_service.dart';
import 'package:photos/ui/viewer/actions/file_selection_overlay_bar.dart';
import 'package:photos/ui/viewer/gallery/gallery.dart';
import 'package:photos/ui/viewer/gallery/gallery_app_bar_widget.dart';
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/selection_state.dart";

class SearchResultPage extends StatefulWidget {
  final SearchResult searchResult;
  final bool enableGrouping;
  final String tagPrefix;

  static const GalleryType appBarType = GalleryType.searchResults;
  static const GalleryType overlayType = GalleryType.searchResults;

  const SearchResultPage(
    this.searchResult, {
    this.enableGrouping = true,
    this.tagPrefix = "",
    super.key,
  });

  @override
  State<SearchResultPage> createState() => _SearchResultPageState();
}

class _SearchResultPageState extends State<SearchResultPage> {
  final _selectedFiles = SelectedFiles();
  final _coverAppBarKey = GlobalKey();
  late final List<EnteFile> files;

  @override
  void initState() {
    super.initState();
    files = widget.searchResult.resultFiles();
  }

  @override
  Widget build(BuildContext context) {
    final isLocation =
        widget.searchResult.type() == ResultType.location ||
        widget.searchResult.type() == ResultType.locationSuggestion;
    final heroTag = widget.tagPrefix + widget.searchResult.heroTag();
    final filesTagPrefix = isLocation ? "${heroTag}_files" : heroTag;
    final appBar = GalleryAppBarWidget.sliverConfig(
      SearchResultPage.appBarType,
      widget.searchResult.name(),
      _selectedFiles,
      coverAppBarKey: _coverAppBarKey,
      cover: isLocation ? files.firstOrNull : null,
      coverHeroTag: isLocation ? heroTag : null,
      files: isLocation ? files : null,
    );
    final gallery = Gallery(
      appBar: appBar,
      asyncLoader: files.loadInRange,
      reloadEvent: SearchService.instance
          .resultUpdates(files, sortOnTime: widget.enableGrouping)
          .map((event) {
            if (isLocation) setState(() {});
            return event;
          }),
      tagPrefix: filesTagPrefix,
      selectedFiles: _selectedFiles,
      enableFileGrouping: widget.enableGrouping,
      initialFiles: files.isNotEmpty ? [files.first] : null,
    );

    return GalleryBoundariesProvider(
      child: GalleryFilesState(
        child: Scaffold(
          body: SelectionState(
            selectedFiles: _selectedFiles,
            child: Stack(
              alignment: Alignment.bottomCenter,
              children: [
                gallery,
                FileSelectionOverlayBar(
                  SearchResultPage.overlayType,
                  _selectedFiles,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
