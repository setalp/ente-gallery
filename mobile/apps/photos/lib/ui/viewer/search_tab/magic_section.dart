import "package:ente_components/ente_components.dart";
import "package:figma_squircle/figma_squircle.dart";
import "package:flutter/material.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/recent_searches.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/viewer/file/no_thumbnail_widget.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/search_tab/search_tab_horizontal_scroll.dart";
import "package:photos/ui/viewer/search_tab/section_header.dart";

class MagicSection extends StatelessWidget {
  final List<GenericSearchResult> magicSearchResults;
  final int resultLimit;

  const MagicSection(
    this.magicSearchResults, {
    super.key,
    required this.resultLimit,
  });

  @override
  Widget build(BuildContext context) {
    if (magicSearchResults.isEmpty) {
      return const SizedBox.shrink();
    } else {
      final visibleResults = magicSearchResults
          .take(resultLimit)
          .toList(growable: false);
      return Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(
              SectionType.magic,
              hasMore: magicSearchResults.length > resultLimit,
            ),
            const SizedBox(height: 4),
            SearchTabHorizontalRow(
              spacing: 10,
              children: [
                for (final magicSearchResult in visibleResults)
                  MagicRecommendation(magicSearchResult),
              ],
            ),
          ],
        ),
      );
    }
  }
}

class MagicRecommendation extends StatelessWidget {
  static const _width = 108.0;
  static const _thumbnailSize = 108.0;
  static const _cornerRadius = 20.0;
  static const _cornerSmoothing = 1.0;
  final GenericSearchResult magicSearchResult;
  const MagicRecommendation(this.magicSearchResult, {super.key});

  @override
  Widget build(BuildContext context) {
    final heroTag =
        magicSearchResult.heroTag() +
        (magicSearchResult.previewThumbnail()?.tag ?? "");
    final textTheme = getEnteTextTheme(context);
    return GestureDetector(
      onTap: () {
        RecentSearches().add(magicSearchResult.name());

        magicSearchResult.onResultTap!(context);
      },
      child: SizedBox(
        width: _width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Hero(
              tag: heroTag,
              createRectTween: (begin, end) =>
                  RectTween(begin: begin, end: end),
              transitionOnUserGestures: true,
              child: ClipSmoothRect(
                radius: SmoothBorderRadius(
                  cornerRadius: _cornerRadius,
                  cornerSmoothing: _cornerSmoothing,
                ),
                child: SizedBox(
                  width: _thumbnailSize,
                  height: _thumbnailSize,
                  child: magicSearchResult.previewThumbnail() != null
                      ? ThumbnailWidget(magicSearchResult.previewThumbnail()!)
                      : const NoThumbnailWidget(),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              magicSearchResult.name(),
              style: TextStyles.body.copyWith(color: textTheme.body.color),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}
