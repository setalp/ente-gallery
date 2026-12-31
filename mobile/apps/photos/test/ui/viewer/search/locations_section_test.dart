import 'dart:async';
import 'dart:typed_data';

import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/ente_theme_data.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/location_tag_updated_event.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/location/location.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/src/rust/api/location_api.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/ui/viewer/search/search_widget.dart';
import 'package:photos/ui/viewer/search_tab/locations_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('active search refreshes after place and person edits', (
    tester,
  ) async {
    Future<void> showSearch(bool active) => tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: Scaffold(body: SearchWidget(isActive: active)),
      ),
    );
    await showSearch(true);
    final results = SearchWidgetState.searchResultsStreamNotifier;
    // Use an empty local ID list to exercise the real query path without a DB.
    await tester.enterText(find.byType(EditableText), 'local_ids:');
    // A metadata batch must not restart the pending input timer.
    await tester.pump(const Duration(milliseconds: 200));
    final dateChange = LocalPhotosUpdatedEvent.metadata(
      [EnteFile()..localID = '1'],
      changedDateIDs: {'1'},
    );
    Bus.instance.fire(dateChange);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(SearchWidgetState.query, 'local_ids:');
    expect(results.value, isNotNull);
    for (final event in [
      LocationTagUpdatedEvent(),
      PeopleChangedEvent(),
      dateChange,
      LocalPhotosUpdatedEvent.metadata([EnteFile()], locationsChanged: true),
    ]) {
      final previous = results.value;
      Bus.instance.fire(event);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(results.value, isNot(same(previous)));
      expect(SearchWidgetState.query, 'local_ids:');
    }
    final previous = results.value;
    Bus.instance.fire(PeopleChangedEvent());
    await tester.pump();
    await showSearch(false);
    await tester.pump(const Duration(milliseconds: 400));
    Bus.instance.fire(LocationTagUpdatedEvent());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(results.value, same(previous));
    await showSearch(true);
    await tester.pump(const Duration(milliseconds: 400));
    expect(results.value, isNot(same(previous)));
    await tester.enterText(find.byType(EditableText), '');
    await tester.pump(const Duration(milliseconds: 400));
    SearchWidgetState.isLoading.value = false;
  });

  testWidgets(
    'city search stays local until opt-in and recovers from a failed download',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      ServiceLocator.instance.prefs = await SharedPreferences.getInstance();
      const events = MethodChannel(
        'dev.fluttercommunity.plus/connectivity_status',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        events,
        (_) async => null,
      );
      final paths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths();
      final api = _Api();
      EntePhotosRust.initMock(api: api);
      addTearDown(() {
        PathProviderPlatform.instance = paths;
        EntePhotosRust.dispose();
      });
      final places = locationService;
      final files = [
        EnteFile()..location = const Location(latitude: 10, longitude: 20),
      ];
      Future<void> render() => tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [LocationsSection(List.empty(), resultLimit: 4)],
            ),
          ),
        ),
      );
      await render();
      expect(find.text('Download place names'), findsNothing);
      expect(await places.getFilesInCity(files, ''), isEmpty);
      await render();
      expect(places.loadingPlaceNames, isTrue);
      api.cached.complete(null);
      await tester.pump();
      await render();
      expect(places.downloadsEnabled, isFalse);
      expect(api.downloads, 0);
      await tester.tap(find.text('Download place names'));
      await tester.pumpAndSettle();
      await render();
      expect(places.downloadsEnabled, isTrue);
      expect(api.downloads, 1);
      final refreshed = Bus.instance.on<LocationTagUpdatedEvent>().first;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      await refreshed;
      expect(places.needsPlaceNames, isFalse);
      final cities = await places.getFilesInCity(files, '');
      expect(cities.keys.single.city, 'Test city');
      expect(cities.values.single, files);
      await tester.pump(const Duration(seconds: 4));
      expect(api.downloads, 2);
    },
  );
}

class _Paths extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async => '/unused';
}

class _Api extends Fake implements EntePhotosRustApi, LocationIndex {
  final cached = Completer<LocationIndex?>();
  int downloads = 0;

  @override
  Future<LocationIndex?> crateApiLocationApiOpenCachedLocationIndex({
    required String assetRoot,
  }) => cached.future;

  @override
  Future<LocationIndex> crateApiLocationApiOpenLocationIndex({
    required String assetRoot,
  }) async {
    if (++downloads == 1) throw StateError('offline');
    return this;
  }

  @override
  Future<List<LocationCityGroup>> groupCities({
    required List<LocationCoordinate> coordinates,
    required String query,
  }) async => [
    LocationCityGroup(
      city: const LocationCity(
        name: 'Test city',
        country: 'Test',
        latitude: 10,
        longitude: 20,
      ),
      coordinateIndices: Uint32List.fromList([0]),
    ),
  ];
}
