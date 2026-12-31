import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import 'package:flutter/material.dart';
import "package:photos/core/event_bus.dart";
import "package:photos/events/event.dart";
import "package:photos/events/people_sort_order_change_event.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/face_ml/face_filtering/face_filtering_constants.dart";
import "package:photos/services/search_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_actions.dart";
import "package:photos/ui/viewer/search_tab/people_section.dart";
import "package:photos/utils/people_sort_util.dart";

class PeopleSectionAllPage extends StatefulWidget {
  const PeopleSectionAllPage({super.key});

  @override
  State<PeopleSectionAllPage> createState() => _PeopleSectionAllPageState();
}

class _PeopleSectionAllPageState extends State<PeopleSectionAllPage> {
  late Future<List<GenericSearchResult>> sectionData;
  final streamSubscriptions = <StreamSubscription>[];
  bool _showingAllFaces = false;
  final Debouncer _peopleReloadDebouncer = Debouncer(
    const Duration(milliseconds: 400),
  );
  late PeopleSortKey _sortKey;
  bool _nameSortAscending = true;
  bool _updatedSortAscending = false;
  bool _photosSortAscending = false;

  @override
  void initState() {
    super.initState();
    final settings = localSettings;
    _sortKey = settings.peopleSortKey();
    _nameSortAscending = settings.peopleNameSortAscending;
    _updatedSortAscending = settings.peopleUpdatedSortAscending;
    _photosSortAscending = settings.peoplePhotosSortAscending;
    sectionData = getResults();

    final streamsToListenTo = SectionType.face.viewAllUpdateEvents();
    for (Stream<Event> stream in streamsToListenTo) {
      streamSubscriptions.add(
        stream.listen((_) {
          _peopleReloadDebouncer.run(() async {
            if (!mounted) return;
            setState(() {
              sectionData = getResults();
            });
          });
        }),
      );
    }
  }

  Future<List<GenericSearchResult>> getResults() =>
      SearchService.instance.getAllFace(null, coverHeroTagPrefix: "all_people");

  Future<void> _persistSortPreferences() async {
    await localSettings.setPeopleSortKey(_sortKey);
    await localSettings.setPeopleNameSortAscending(_nameSortAscending);
    await localSettings.setPeopleUpdatedSortAscending(_updatedSortAscending);
    await localSettings.setPeoplePhotosSortAscending(_photosSortAscending);
    Bus.instance.fire(PeopleSortOrderChangeEvent());
  }

  @override
  void dispose() {
    _peopleReloadDebouncer.cancelDebounceTimer();
    for (var subscriptions in streamSubscriptions) {
      subscriptions.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = getEnteTextTheme(context);
    final smallFontSize = textTheme.small.fontSize!;
    final textScaleFactor =
        MediaQuery.textScalerOf(context).scale(smallFontSize) / smallFontSize;
    const horizontalEdgePadding = 20.0;
    const gridPadding = 16.0;
    const labelHeight = 28.0;

    return FutureBuilder<List<GenericSearchResult>>(
      future: sectionData,
      builder: (context, snapshot) {
        final slivers = <Widget>[];
        if (!snapshot.hasData &&
            snapshot.connectionState == ConnectionState.waiting) {
          slivers.add(
            const SliverFillRemaining(
              child: Center(child: EnteLoadingWidget()),
            ),
          );
          return _buildScrollBody(slivers);
        } else if (snapshot.hasError) {
          slivers.add(
            const SliverFillRemaining(
              child: Center(child: Icon(Icons.error_outline_rounded)),
            ),
          );
          return _buildScrollBody(slivers);
        } else {
          final faces = snapshot.data!;
          if (faces.isEmpty) {
            slivers.add(
              SliverFillRemaining(
                child: Center(child: Text(context.strings.noResultsFound)),
              ),
            );
            return _buildScrollBody(slivers);
          }
          final normalFaces = <GenericSearchResult>[];
          final extraFaces = <GenericSearchResult>[];
          for (final face in faces) {
            if (face.name().isNotEmpty ||
                face.fileCount() >= kMinimumClusterSizeSearchResult) {
              normalFaces.add(face);
            } else {
              extraFaces.add(face);
            }
          }
          if (normalFaces.isEmpty) {
            normalFaces.addAll(extraFaces);
            extraFaces.clear();
          }
          final screenWidth = MediaQuery.of(context).size.width;
          final crossAxisCount = (screenWidth / 100).floor();

          final itemSize =
              (screenWidth -
                  ((horizontalEdgePadding * 2) +
                      ((crossAxisCount - 1) * gridPadding))) /
              crossAxisCount;
          final gridItemHeight = itemSize + (labelHeight * textScaleFactor);

          Widget grid(
            List<GenericSearchResult> items, {
            required bool isDefaultFace,
          }) {
            return SliverPadding(
              padding: const EdgeInsets.fromLTRB(
                horizontalEdgePadding,
                16,
                horizontalEdgePadding,
                16,
              ),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  mainAxisSpacing: gridPadding,
                  crossAxisSpacing: gridPadding,
                  crossAxisCount: crossAxisCount,
                  childAspectRatio: itemSize / gridItemHeight,
                ),
                delegate: SliverChildBuilderDelegate(childCount: items.length, (
                  context,
                  index,
                ) {
                  return PersonSearchExample(
                    searchResult: items[index],
                    size: itemSize,
                    heroTagPrefix: "all_people",
                    isDefaultFace: isDefaultFace,
                  );
                }),
              ),
            );
          }

          slivers.addAll([
            grid(normalFaces, isDefaultFace: true),
            if (extraFaces.isNotEmpty)
              SliverToBoxAdapter(child: _buildShowMoreOrLessButton(context)),
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
            if (_showingAllFaces && extraFaces.isNotEmpty)
              grid(extraFaces, isDefaultFace: false),
          ]);
          return _buildScrollBody(slivers, faces);
        }
      },
    );
  }

  Widget _buildScrollBody(
    List<Widget> slivers, [
    List<GenericSearchResult>? faces,
  ]) {
    final strings = context.strings;
    return Scaffold(
      body: AppBarComponent(
        title: SectionType.face.sectionTitle(context),
        physics: const BouncingScrollPhysics(),
        actions: [
          if (faces != null)
            galleryAppBarPopupMenuAction<PeopleSortKey>(
              icon: const HugeIcon(
                icon: HugeIcons.strokeRoundedFilterHorizontal,
              ),
              tooltip: strings.sort,
              optionsBuilder: () => [
                _buildSortMenuItem(PeopleSortKey.mostPhotos, strings),
                _buildSortMenuItem(PeopleSortKey.name, strings),
                _buildSortMenuItem(PeopleSortKey.lastUpdated, strings),
              ],
              onSelected: (key) => _selectSortKey(key, faces),
            ),
        ],
        slivers: slivers,
      ),
    );
  }

  void _selectSortKey(PeopleSortKey key, List<GenericSearchResult> faces) {
    setState(() {
      if (key != _sortKey) {
        _sortKey = key;
      } else if (key == PeopleSortKey.name) {
        _nameSortAscending = !_nameSortAscending;
      } else if (key == PeopleSortKey.mostPhotos) {
        _photosSortAscending = !_photosSortAscending;
      } else {
        _updatedSortAscending = !_updatedSortAscending;
      }
      sortPeopleFaces(
        faces,
        PeopleSortConfig(
          sortKey: _sortKey,
          nameSortAscending: _nameSortAscending,
          updatedSortAscending: _updatedSortAscending,
          photosSortAscending: _photosSortAscending,
        ),
      );
    });
    unawaited(_persistSortPreferences());
  }

  EntePopupMenuOption<PeopleSortKey> _buildSortMenuItem(
    PeopleSortKey key,
    StringsLocalizations l10n,
  ) {
    final (label, detail, ascending) = switch (key) {
      PeopleSortKey.name => (
        l10n.name,
        _nameSortAscending ? l10n.sortAToZ : l10n.sortZToA,
        !_nameSortAscending,
      ),
      PeopleSortKey.mostPhotos => (
        l10n.photos,
        l10n.count,
        _photosSortAscending,
      ),
      PeopleSortKey.lastUpdated => (
        l10n.updated,
        _updatedSortAscending ? l10n.sortOldestFirst : l10n.sortNewestFirst,
        _updatedSortAscending,
      ),
    };
    final isSelected = _sortKey == key;
    return EntePopupMenuOption(
      value: key,
      label: label,
      secondaryLabel: isSelected ? detail : null,
      isActive: isSelected,
      activeTrailingWidget: HugeIcon(
        icon: ascending
            ? HugeIcons.strokeRoundedArrowUp02
            : HugeIcons.strokeRoundedArrowDown02,
        size: 12,
        strokeWidth: 3,
      ),
    );
  }

  Widget _buildShowMoreOrLessButton(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: SizedBox(
        width: double.infinity,
        child: TextButton(
          onPressed: () => setState(() => _showingAllFaces = !_showingAllFaces),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(
                color: Theme.of(
                  context,
                ).colorScheme.outline.withValues(alpha: 0.3),
                width: 1,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _showingAllFaces
                    ? context.strings.showLessFaces
                    : context.strings.showMoreFaces,
                style: getEnteTextTheme(
                  context,
                ).small.copyWith(color: Theme.of(context).colorScheme.primary),
              ),
              const SizedBox(width: 8),
              Icon(
                _showingAllFaces
                    ? Icons.keyboard_double_arrow_up_outlined
                    : Icons.keyboard_double_arrow_down_outlined,
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
