import "package:ente_components/ente_components.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:figma_squircle/figma_squircle.dart";
import "package:flutter/material.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/recent_searches.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/service_locator.dart";
import "package:photos/theme/colors.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/viewer/file/no_thumbnail_widget.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/search/result/search_result_page.dart";
import "package:photos/ui/viewer/search_tab/search_tab_horizontal_scroll.dart";
import "package:photos/ui/viewer/search_tab/section_header.dart";

class LocationsSection extends StatelessWidget {
  final List<GenericSearchResult> locationsSearchResults;
  final int resultLimit;

  const LocationsSection(
    this.locationsSearchResults, {
    super.key,
    required this.resultLimit,
  });

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    if (locationsSearchResults.isEmpty) {
      final places = locationService;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(SectionType.location, hasMore: true),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              searchTabSectionHorizontalPadding,
              Spacing.sm,
              searchTabSectionHorizontalPadding,
              Spacing.xl,
            ),
            child: places.needsPlaceNames && places.loadingPlaceNames
                ? const LoadingComponent()
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        !places.needsPlaceNames
                            ? strings.galleryNoLocations
                            : places.downloadsEnabled
                            ? strings.downloadFailed
                            : strings.galleryDownloadPlaceNamesHint,
                        style: TextStyles.body.copyWith(
                          color: context.componentColors.textLight,
                        ),
                      ),
                      if (places.needsPlaceNames) ...[
                        const SizedBox(height: Spacing.md),
                        ButtonComponent(
                          variant: ButtonComponentVariant.secondary,
                          label: places.downloadsEnabled
                              ? strings.retry
                              : strings.galleryDownloadPlaceNames,
                          shouldShowSuccessState: false,
                          onTap: () => places.setDownloadsEnabled(true),
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      );
    } else {
      final visibleResults = locationsSearchResults
          .take(resultLimit)
          .toList(growable: false);
      return Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader(SectionType.location, hasMore: true),
            const SizedBox(height: 4),
            SearchTabHorizontalRow(
              spacing: 10,
              children: [
                for (final locationSearchResult in visibleResults)
                  LocationRecommendation(locationSearchResult),
              ],
            ),
          ],
        ),
      );
    }
  }
}

class LocationRecommendation extends StatelessWidget {
  static const width = 108.0;
  static const outerCornerRadius = 20.0;
  static const cornerSmoothing = 1.0;
  static const sideOfThumbnail = 108.0;
  final GenericSearchResult locationSearchResult;
  const LocationRecommendation(this.locationSearchResult, {super.key});

  @override
  Widget build(BuildContext context) {
    final heroTag = locationSearchResult.heroTag();
    final textTheme = getEnteTextTheme(context);
    return GestureDetector(
      onTap: () {
        RecentSearches().add(locationSearchResult.name());
        if (locationSearchResult.onResultTap != null) {
          locationSearchResult.onResultTap!(context);
        } else {
          routeToPage(
            context,
            SearchResultPage(locationSearchResult),
            useFadeTransition: true,
          );
        }
      },
      child: RepaintBoundary(
        child: SizedBox(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  Hero(
                    tag: heroTag,
                    createRectTween: (begin, end) =>
                        RectTween(begin: begin, end: end),
                    transitionOnUserGestures: true,
                    child: ClipSmoothRect(
                      radius: SmoothBorderRadius(
                        cornerRadius: outerCornerRadius,
                        cornerSmoothing: cornerSmoothing,
                      ),
                      child: SizedBox(
                        width: sideOfThumbnail,
                        height: sideOfThumbnail,
                        child: locationSearchResult.previewThumbnail() != null
                            ? ThumbnailWidget(
                                locationSearchResult.previewThumbnail()!,
                                shouldShowFavoriteIcon: false,
                              )
                            : const NoThumbnailWidget(),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 8,
                    bottom: 8,
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.center,
                      children: [
                        ClipOval(
                          child: Container(
                            color: const Color.fromRGBO(0, 0, 0, 0.6),
                            width: 15,
                            height: 15,
                          ),
                        ),
                        Container(
                          width: 16,
                          height: 16,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              width: 0.5,
                              color: strokeSolidMutedLight,
                            ),
                          ),
                        ),
                        const Icon(
                          Icons.location_on_sharp,
                          color: Colors.white,
                          size: 11,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                locationSearchResult.name(),
                style: TextStyles.body.copyWith(color: textTheme.body.color),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
