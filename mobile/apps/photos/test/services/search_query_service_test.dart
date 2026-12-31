import "dart:async";

import "package:flutter/foundation.dart";
import "package:flutter/widgets.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/models/search/device_album_search_result.dart";
import "package:photos/models/search/generic_search_result.dart";
import "package:photos/models/search/search_result.dart";
import "package:photos/services/search_query_service.dart";
import "package:photos/services/search_service.dart";

const _normalProviders = [
  #getHolidaySearchResults,
  #getFileTypeResults,
  #getPersonSearchResults,
  #getCaptionAndNameResults,
  #getFileExtensionResults,
  #getLocationResults,
  #getDeviceCollectionSearchResults,
  #getMonthSearchResults,
  #getDateResults,
  #getMagicSearchResults,
];

void main() {
  final context = _Context();

  test("empty and synchronous queries finish without losing batches", () async {
    final source = _SearchService(synchronous: true);
    final service = SearchQueryService(source);
    final empty = service.search(context, "");
    expect(await empty.toList(), [<SearchResult>[]]);
    expect(source.calls, isEmpty);
    expect(
      await service.search(context, "trip").length,
      _normalProviders.length,
    );
  });

  test(
    "local ID queries preserve parsing and bypass other providers",
    () async {
      const query = "local_ids:abc, def, ,abc";
      final source = _SearchService();
      final stream = SearchQueryService(source).search(context, query);
      final call = source.calls.single;
      expect(call.memberName, #getLocalFileIDsSearchResults);
      expect(call.positionalArguments, [
        query,
        {"abc", "def"},
      ]);
      final result = _Result("matching file");
      source.generic[call.memberName]!.single.complete([result]);
      expect(await stream.toList(), [
        <SearchResult>[result],
      ]);
    },
  );

  test("normal queries preserve providers and incremental results", () async {
    final source = _SearchService();
    final stream = SearchQueryService(source).search(context, "aLeX");
    expect(stream.isBroadcast, isTrue);
    expect(source.providers, _normalProviders);
    for (final call in source.calls) {
      expect(call.positionalArguments.last, "aLeX");
      if (call.positionalArguments.length == 2) {
        expect(call.positionalArguments.first, same(context));
      }
    }
    final batches = <List<SearchResult>>[];
    final done = Completer<void>();
    stream.listen(batches.add, onDone: done.complete);
    final magic = _Result("magic");
    source.generic[#getMagicSearchResults]!.single.complete([magic]);
    await Future<void>.delayed(Duration.zero);
    expect(batches, [
      <SearchResult>[magic],
    ]);
    final paris = _Result("Paris");
    source.generic[#getLocationResults]!.single.complete([paris]);
    await Future<void>.delayed(Duration.zero);
    expect(batches.last, [paris]);
    source.generic[#getCaptionAndNameResults]!.single.completeError(
      const FormatException("invalid regex"),
    );
    source.completeAll();
    await done.future;
    expect(batches, hasLength(_normalProviders.length));
    expect(batches.expand((batch) => batch), [magic, paris]);
  });

  test("other providers stream while magic search waits", () async {
    final source = _SearchService();
    final stream = SearchQueryService(source).search(context, "trip");
    final magicResults = source.generic[#getMagicSearchResults]!.single;
    final batches = <List<SearchResult>>[];
    final done = Completer<void>();
    stream.listen(batches.add, onDone: done.complete);
    final caption = _Result("caption");
    source.generic[#getCaptionAndNameResults]!.single.complete([caption]);
    await Future<void>.delayed(Duration.zero);
    expect(batches, [
      <SearchResult>[caption],
    ]);

    expect(done.isCompleted, isFalse);
    expect(magicResults.isCompleted, isFalse);
    final magic = _Result("magic");
    magicResults.complete([magic]);
    source.completeAll();
    await done.future;
    expect(batches, hasLength(_normalProviders.length));
    expect(batches.expand((batch) => batch), [caption, magic]);
  });

  test("year and device album queries use their providers", () async {
    for (final query in ["2024", "1899", "9999", "202", "word"]) {
      final source = _SearchService();
      final stream = SearchQueryService(source).search(context, query);
      expect(source.providers, [
        if (query == "2024") #getYearSearchResults,
        ..._normalProviders,
      ]);
      source.completeAll();
      expect(await stream.length, source.providers.length);
    }
    final source = _SearchService();
    final folder = _Result("device folder");
    final stream = SearchQueryService(
      source,
    ).search(context, "trip", deviceAlbumSearch: () async => [folder]);
    final expected = [..._normalProviders]
      ..remove(#getDeviceCollectionSearchResults);
    expect(source.providers, expected);
    source.completeAll();
    expect(await stream.expand((batch) => batch).toList(), [folder]);
  });

  test("buffered results survive late listeners and cancellation", () async {
    final source = _SearchService();
    final service = SearchQueryService(source);
    final early = service.search(context, "first");
    source.completeAll();
    await Future<void>.delayed(Duration.zero);
    expect(await early.length, _normalProviders.length);

    final canceled = service.search(context, "second");
    final canceledBatches = <List<SearchResult>>[];
    final subscription = canceled.listen(canceledBatches.add);
    final current = service.search(context, "third").toList();
    await subscription.cancel();
    source.generic[#getMagicSearchResults]![1].completeError(
      StateError("canceled request failed"),
    );
    final result = _Result("current result");
    source.generic[#getMagicSearchResults]![2].complete([result]);
    source.completeAll();
    final batches = await current;
    expect(batches, hasLength(_normalProviders.length));
    expect(batches.expand((batch) => batch), [result]);
    expect(canceledBatches, isEmpty);
  });
}

class _Result extends Fake implements GenericSearchResult {
  _Result(this.value);

  final String value;

  @override
  String name() => value;
}

class _Context extends Fake implements BuildContext {}

class _SearchService implements SearchService {
  _SearchService({this.synchronous = false});

  final bool synchronous;
  final calls = <Invocation>[];
  final generic = <Symbol, List<Completer<List<GenericSearchResult>>>>{};
  final _complete = <VoidCallback>[];

  Iterable<Symbol> get providers => calls.map((call) => call.memberName);

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add(invocation);
    if (invocation.memberName == #getDeviceCollectionSearchResults) {
      return _response<DeviceAlbumSearchResult>();
    }
    return _response<GenericSearchResult>(
      generic.putIfAbsent(invocation.memberName, () => []),
    );
  }

  Future<List<T>> _response<T extends SearchResult>([
    List<Completer<List<T>>>? pending,
  ]) {
    if (synchronous) return SynchronousFuture<List<T>>([]);
    final completer = Completer<List<T>>();
    pending?.add(completer);
    _complete.add(() {
      if (!completer.isCompleted) completer.complete([]);
    });
    return completer.future;
  }

  void completeAll() {
    for (final complete in _complete) {
      complete();
    }
  }
}
