import "dart:async";

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/location_tag_updated_event.dart";
import "package:photos/events/magic_cache_updated_event.dart";
import "package:photos/events/ml_consent_changed_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/events/people_sort_order_change_event.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/search_result.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/search_service.dart";
import "package:photos/ui/viewer/search_tab/search_tab_preview_limits.dart";

class AllSectionsExamplesData {
  final List<List<SearchResult>> sectionResults;
  final bool hasAnySearchableFiles;

  const AllSectionsExamplesData({
    required this.sectionResults,
    required this.hasAnySearchableFiles,
  });
}

class AllSectionsExamplesProvider extends StatefulWidget {
  final Widget child;
  final bool isActive;
  final SearchTabPreviewLimits previewLimits;

  const AllSectionsExamplesProvider({
    super.key,
    required this.child,
    required this.previewLimits,
    required this.isActive,
  });

  @override
  State<AllSectionsExamplesProvider> createState() =>
      _AllSectionsExamplesProviderState();
}

class _AllSectionsExamplesProviderState
    extends State<AllSectionsExamplesProvider> {
  Future<AllSectionsExamplesData> allSectionsExamplesFuture = Future.value(
    const AllSectionsExamplesData(
      sectionResults: [],
      hasAnySearchableFiles: false,
    ),
  );

  final _subscriptions = <StreamSubscription>[];
  bool hasPendingUpdate = true;
  final _logger = Logger("AllSectionsExamplesProvider");

  final _debouncer = Debouncer(
    const Duration(seconds: 3),
    executionInterval: const Duration(seconds: 12),
    leading: true,
  );

  @override
  void initState() {
    super.initState();
    for (final stream in [
      Bus.instance.on<FilesUpdatedEvent>(),
      Bus.instance.on<PeopleChangedEvent>(),
      Bus.instance.on<PeopleSortOrderChangeEvent>(),
      Bus.instance.on<LocationTagUpdatedEvent>(),
      Bus.instance.on<MagicCacheUpdatedEvent>(),
      Bus.instance.on<MLConsentChangedEvent>(),
    ]) {
      _subscriptions.add(stream.listen((_) => onDataUpdate()));
    }
    if (widget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.isActive && hasPendingUpdate) reloadAllSections();
      });
    }
  }

  @override
  void didUpdateWidget(AllSectionsExamplesProvider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive && hasPendingUpdate) {
      reloadAllSections();
    }
  }

  void onDataUpdate() {
    hasPendingUpdate = true;
    if (widget.isActive) reloadAllSections();
  }

  void reloadAllSections() {
    _logger.info('queue reload all sections');
    _debouncer.run(() async {
      if (!mounted || !widget.isActive) return;
      hasPendingUpdate = false;
      setState(() {
        _logger.info("'_debounceTimer: reloading all sections in search tab");
        final allSectionsExamples = <Future<List<SearchResult>>>[];
        final hasAnySearchableFilesFuture = SearchService.instance
            .hasAnyFilesForSearch();
        for (SectionType sectionType in SectionType.values) {
          // File types render lazily so they do not block the section preload.
          if (sectionType == SectionType.fileTypesAndExtension) {
            allSectionsExamples.add(Future.value([]));
          } else if (!hasGrantedMLConsent &&
              (sectionType == SectionType.face ||
                  sectionType == SectionType.magic)) {
            allSectionsExamples.add(
              Future.value(const <GenericSearchResult>[]),
            );
          } else {
            allSectionsExamples.add(
              sectionType.getData(context, limit: _fetchLimitFor(sectionType)),
            );
          }
        }
        try {
          allSectionsExamplesFuture = () async {
            final sectionResults = await Future.wait<List<SearchResult>>(
              allSectionsExamples,
              eagerError: false,
            );
            final hasAnySearchableFiles = await hasAnySearchableFilesFuture;
            return AllSectionsExamplesData(
              sectionResults: sectionResults,
              hasAnySearchableFiles: hasAnySearchableFiles,
            );
          }();
        } catch (e) {
          _logger.severe("Error reloading all sections: $e");
        }
      });
    });
  }

  int _fetchLimitFor(SectionType sectionType) {
    return switch (sectionType) {
      SectionType.face => widget.previewLimits.faceFetchLimit,
      SectionType.magic => widget.previewLimits.magicFetchLimit,
      SectionType.location => widget.previewLimits.locationFetchLimit,
      _ => 0,
    };
  }

  @override
  void dispose() {
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _debouncer.cancelDebounceTimer();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return InheritedAllSectionsExamples(
      allSectionsExamplesFuture,
      _debouncer.debounceActiveNotifier,
      child: widget.child,
    );
  }
}

class InheritedAllSectionsExamples extends InheritedWidget {
  final Future<AllSectionsExamplesData> allSectionsExamplesFuture;
  final ValueNotifier<bool> isDebouncingNotifier;
  const InheritedAllSectionsExamples(
    this.allSectionsExamplesFuture,
    this.isDebouncingNotifier, {
    super.key,
    required super.child,
  });

  static InheritedAllSectionsExamples of(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<InheritedAllSectionsExamples>()!;
  }

  @override
  bool updateShouldNotify(covariant InheritedAllSectionsExamples oldWidget) {
    return !identical(
      oldWidget.allSectionsExamplesFuture,
      allSectionsExamplesFuture,
    );
  }
}
