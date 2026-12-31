import "package:ente_components/ente_components.dart";
import 'package:ente_pure_utils/ente_pure_utils.dart';
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/material.dart';
import "package:intl/intl.dart";
import "package:photos/models/search/device_album_search_result.dart";
import "package:photos/models/search/recent_searches.dart";
import 'package:photos/models/search/search_result.dart';
import "package:photos/models/search/search_types.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/components/thumbnail_list_item.dart";
import 'package:photos/ui/viewer/search/result/search_result_page.dart';
import 'package:photos/ui/viewer/search/result/search_thumbnail_widget.dart';

class SearchResultWidget extends StatelessWidget {
  final SearchResult searchResult;
  final Function? onResultTap;
  final EdgeInsetsGeometry padding;
  final bool showTypeLabel;

  const SearchResultWidget(
    this.searchResult, {
    super.key,
    this.onResultTap,
    this.padding = ThumbnailListItem.defaultPadding,
    this.showTypeLabel = true,
  });

  @override
  Widget build(BuildContext context) {
    final heroTagPrefix = searchResult.heroTag();
    final colors = context.componentColors;
    final colorScheme = getEnteColorScheme(context);
    final result = searchResult;
    final collection = result is DeviceAlbumSearchResult
        ? result.deviceCollection
        : null;
    final count = collection?.count ?? result.resultFiles().length;
    final subtitle = [
      if (collection?.folder case final folder?)
        folder.location
      else if (showTypeLabel)
        ?_resultTypeLabel(context, result.type()),
      if (count > 0)
        count > 9999 ? NumberFormat().format(count) : count.toString(),
    ].join(" \u2022 ");

    return SizedBox(
      key: ValueKey(searchResult.hashCode),
      child: ThumbnailListItem(
        backgroundColor: thumbnailListItemBackgroundColor(context),
        padding: padding,
        onTap: () {
          RecentSearches().add(searchResult.name());

          if (onResultTap != null) {
            onResultTap!();
          } else {
            routeToPage(
              context,
              SearchResultPage(searchResult),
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
        title: Text(
          searchResult.name(),
          style: TextStyles.body.copyWith(color: colors.textBase),
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: subtitle.isEmpty
            ? null
            : Text(
                subtitle,
                style: TextStyles.mini.copyWith(color: colors.textLight),
                overflow: TextOverflow.ellipsis,
              ),
        trailing: Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Icon(Icons.chevron_right, color: colorScheme.strokeMuted),
        ),
      ),
    );
  }

  String? _resultTypeLabel(BuildContext context, ResultType type) {
    final localizations = context.strings;
    switch (type) {
      case ResultType.file:
        return localizations.searchResultFileName;
      case ResultType.fileCaption:
        return localizations.searchResultDescription;
      case ResultType.fileType:
        return localizations.searchResultType;
      case ResultType.fileExtension:
        return localizations.searchResultFileExtension;
      case ResultType.faces:
        return localizations.searchResultPerson;
      case ResultType.cameraMake:
        return localizations.searchResultCameraMake;
      case ResultType.cameraModel:
        return localizations.searchResultCameraModel;
      case ResultType.deviceCollection:
        return localizations.onDevice;
      case ResultType.year:
      case ResultType.month:
      case ResultType.event:
      case ResultType.location:
      case ResultType.locationSuggestion:
      case ResultType.magic:
        return null;
    }
  }
}
