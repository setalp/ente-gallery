import "dart:async";
import "dart:io";

import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/cache/thumbnail_in_memory_cache.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/index_of_indexed_stack.dart";
import "package:photos/models/search/search_result.dart";
import "package:photos/models/search/search_types.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/viewer/search/search_suggestions.dart";
import "package:photos/ui/viewer/search/search_widget.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  final index = IndexOfStackNotifier();
  final results = SearchWidgetState.searchResultsStreamNotifier;
  Future<void> mount(WidgetTester tester, {Widget? home}) async {
    index.isSearchQueryEmpty = false;
    SearchWidgetState.query = 'test';
    addTearDown(() {
      results.value = null;
      SearchWidgetState.query = '';
      SearchWidgetState.isLoading.value = false;
      index
        ..isSearchQueryEmpty = true
        ..searchState = SearchState.empty;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: home ?? const SearchSuggestionsWidget(),
      ),
    );
  }

  testWidgets(
    'deleted matches cannot be tapped during debounce or tab reentry',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      ServiceLocator.instance.init(await SharedPreferences.getInstance());
      final file = EnteFile()
        ..localID = '7'
        ..fileType = FileType.image
        ..title = 'deleted.jpg';
      ThumbnailInMemoryLruCache.put(
        file,
        File('assets/memories.jpg').readAsBytesSync(),
        thumbnailSmallSize,
      );
      final active = ValueNotifier(true);
      addTearDown(active.dispose);
      await mount(
        tester,
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: active,
            builder: (_, visible, _) => Offstage(
              offstage: !visible,
              child: Column(
                children: [
                  SearchWidget(isActive: visible),
                  const Expanded(child: SearchSuggestionsWidget()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(EditableText), 'local_ids:');
      final removed = LocalPhotosUpdatedEvent(
        [file],
        type: EventType.deletedFromDevice,
        source: 'localSync',
      );
      for (final (hidden, event) in [
        (true, removed),
        (true, LocalPhotosUpdatedEvent.backgroundSync()),
        (false, removed),
        (false, LocalPhotosUpdatedEvent.backgroundSync()),
      ]) {
        await tester.pump(const Duration(milliseconds: 400));
        results.value = Stream.value([
          GenericSearchResult(ResultType.file, 'deleted.jpg', [file]),
        ]);
        await tester.pump();
        await tester.pump();
        final row = find.text('deleted.jpg').hitTestable();
        expect(row, findsOneWidget);
        if (hidden) {
          active.value = false;
        } else {
          await tester.enterText(
            find.byType(EditableText),
            '${SearchWidgetState.query},',
          );
        }
        await tester.pump();
        Bus.instance.fire(event);
        await tester.pump();
        active.value = true;
        await tester.pump();
        expect(row, findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('previous completion cannot hide queued search results', (
    tester,
  ) async {
    await mount(tester);
    results.value = Stream<List<SearchResult>>.value([]);
    await tester.pump();
    // A delayed empty check used to fall inside the next batching window.
    await tester.pump(const Duration(milliseconds: 44));
    results.value = Stream<List<SearchResult>>.value([
      GenericSearchResult(ResultType.file, 'test.jpg', []),
    ]);
    await tester.pump();
    expect(index.index, 1);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('test.jpg'), findsOneWidget);
    final shown = index.index;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(shown, 1, reason: 'The results tab should stay visible');
  });

  testWidgets('batches stream while loading and flush on completion', (
    tester,
  ) async {
    await mount(tester);
    final stream = StreamController<List<SearchResult>>();
    results.value = stream.stream;
    void send(String name) =>
        stream.add([GenericSearchResult(ResultType.file, name, [])]);
    send('a.jpg');
    send('b.jpg');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(SearchWidgetState.isLoading.value, isTrue);
    expect(find.text('b.jpg'), findsOneWidget);
    send('c.jpg');
    unawaited(stream.close());
    await tester.pump();
    await tester.pump();
    expect(SearchWidgetState.isLoading.value, isFalse);
    for (final name in ['a.jpg', 'b.jpg', 'c.jpg']) {
      expect(find.text(name), findsOneWidget);
    }
    await tester.pumpAndSettle();
  });

  testWidgets('a refresh shows fewer matches while providers are pending', (
    tester,
  ) async {
    await mount(tester);
    SearchResult row(String name) =>
        GenericSearchResult(ResultType.file, name, []);
    results.value = Stream.value([row('old.jpg'), row('removed.jpg')]);
    await tester.pumpAndSettle();
    final refresh = StreamController<List<SearchResult>>();
    results.value = refresh.stream;
    refresh.add([row('remaining.jpg')]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(SearchWidgetState.isLoading.value, isTrue);
    expect(find.text('removed.jpg'), findsNothing);
    expect(find.text('remaining.jpg'), findsOneWidget);
    unawaited(refresh.close());
    await tester.pumpAndSettle();
  });

  testWidgets('only a refresh of the same query restores the scroll position', (
    tester,
  ) async {
    await mount(tester);
    final batch = List<SearchResult>.generate(
      20,
      (i) => GenericSearchResult(ResultType.file, 'test$i.jpg', []),
    );
    ScrollPosition position() =>
        tester.state<ScrollableState>(find.byType(Scrollable)).position;
    results.value = Stream.value(batch);
    await tester.pumpAndSettle();
    position().jumpTo(420);
    await tester.pumpAndSettle();
    expect(position().pixels, 420);

    // A deletion clears the displayed stream before its replacement arrives.
    results.value = null;
    await tester.pump();
    expect(find.byType(ListView), findsNothing);
    final interrupted = StreamController<List<SearchResult>>();
    results.value = interrupted.stream;
    await tester.pumpAndSettle();
    expect(find.byType(ListView), findsNothing);
    final refresh = StreamController<List<SearchResult>>();
    results.value = refresh.stream;
    unawaited(interrupted.close());
    refresh.add(batch.take(1).toList());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.text('test0.jpg'), findsOneWidget);
    refresh.add(batch.skip(1).toList());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(position().pixels, 420);
    position().jumpTo(210);
    unawaited(refresh.close());
    await tester.pumpAndSettle();
    expect(position().pixels, 210);

    SearchWidgetState.query = 'test.jpg';
    results.value = Stream.value(batch);
    await tester.pumpAndSettle();
    expect(position().pixels, 0);
  });

  testWidgets('a superseded search finishing last cannot publish its batch', (
    tester,
  ) async {
    await mount(tester);
    final previous = StreamController<List<SearchResult>>();
    results.value = previous.stream;
    previous.add([GenericSearchResult(ResultType.file, 'old.jpg', [])]);
    await tester.pump();
    results.value = Stream<List<SearchResult>>.value([
      GenericSearchResult(ResultType.file, 'current.jpg', []),
    ]);
    await tester.pump();
    await tester.pump();
    expect(find.text('current.jpg'), findsOneWidget);
    unawaited(previous.close());
    await tester.pump(const Duration(milliseconds: 100));
    expect(index.index, 1);
    expect(find.text('old.jpg'), findsNothing);
    expect(find.text('current.jpg'), findsOneWidget);

    results.value = const Stream<List<SearchResult>>.empty();
    await tester.pump();
    expect(index.index, 2);
    expect(find.text('current.jpg'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
