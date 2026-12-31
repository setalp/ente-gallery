import "package:ente_components/ente_components.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:intl/intl.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/recent_searches.dart";
import "package:photos/models/search/search_constants.dart";
import "package:photos/models/search/search_result.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/components/thumbnail_list_item.dart";
import "package:photos/ui/viewer/location/add_location_sheet.dart";
import "package:photos/ui/viewer/location/pick_center_point_widget.dart";
import "package:photos/ui/viewer/search/result/search_result_page.dart";
import "package:photos/ui/viewer/search/result/search_thumbnail_widget.dart";

class SearchableItemWidget extends StatelessWidget {
  final SearchResult searchResult;
  final Function? onResultTap;
  const SearchableItemWidget(this.searchResult, {super.key, this.onResultTap});

  @override
  Widget build(BuildContext context) {
    // Use separate hero tags for section examples and "view all" items.
    const additionalPrefix = "searchable_item";
    final heroTagPrefix = additionalPrefix + searchResult.heroTag();
    final colors = context.componentColors;
    final colorScheme = getEnteColorScheme(context);
    final result = searchResult;
    final noOfMemories = result.resultFiles().length;
    final bool isCluster =
        result.type() == ResultType.faces &&
        result is GenericSearchResult &&
        result.params.containsKey(kClusterParamId);

    return ThumbnailListItem(
      backgroundColor: thumbnailListItemBackgroundColor(context),
      onTap: () {
        RecentSearches().add(searchResult.name());
        if (onResultTap != null) {
          onResultTap!();
        } else {
          routeToPage(
            context,
            SearchResultPage(searchResult, tagPrefix: additionalPrefix),
            useFadeTransition:
                searchResult.type() == ResultType.location ||
                searchResult.type() == ResultType.locationSuggestion,
          );
        }
      },
      leading: SearchThumbnailWidget(
        searchResult.previewThumbnail(),
        heroTagPrefix,
        searchResult: searchResult,
        size: ThumbnailListItem.defaultLeadingSize,
        borderRadius: ThumbnailListItem.defaultLeadingRadius,
      ),
      title: isCluster
          ? const SizedBox.shrink()
          : Text(
              searchResult.name(),
              style: TextStyles.body.copyWith(color: colors.textBase),
              overflow: TextOverflow.ellipsis,
            ),
      subtitle: noOfMemories == 0
          ? null
          : Text(
              context.strings.memoryCount(
                count: noOfMemories,
                formattedCount: NumberFormat().format(noOfMemories),
              ),
              style: TextStyles.mini.copyWith(color: colors.textLight),
              overflow: TextOverflow.ellipsis,
            ),
      trailing: Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Icon(
          Icons.chevron_right_outlined,
          color: colorScheme.blurStrokePressed,
        ),
      ),
    );
  }
}

class SearchableItemPlaceholder extends StatelessWidget {
  const SearchableItemPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    final colors = context.componentColors;
    return ThumbnailListItem(
      backgroundColor: thumbnailListItemBackgroundColor(context),
      onTap: () async {
        final centerPoint = await showPickCenterPointSheet(context);
        if (centerPoint != null && context.mounted) {
          await showAddLocationSheet(context, centerPoint);
        }
      },
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(
          ThumbnailListItem.defaultLeadingRadius,
        ),
        child: Container(
          color: colorScheme.fillFaint,
          child: Center(
            child: Icon(
              Icons.add_location_alt_outlined,
              color: colorScheme.strokeMuted,
            ),
          ),
        ),
      ),
      title: Text(
        context.strings.addNew,
        style: TextStyles.body.copyWith(color: colors.textBase),
      ),
    );
  }
}
