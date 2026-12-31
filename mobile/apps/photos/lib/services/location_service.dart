import "dart:convert";

import "package:connectivity_plus/connectivity_plus.dart";
import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:logging/logging.dart";
import "package:path_provider/path_provider.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/core/network/network.dart";
import "package:photos/events/location_tag_updated_event.dart";
import "package:photos/gateways/entity/models/type.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/local_entity_data.dart";
import "package:photos/models/location/location.dart";
import 'package:photos/models/location_tag/location_tag.dart';
import "package:photos/service_locator.dart";
import "package:photos/services/native_country_locales.dart";
import "package:photos/src/rust/api/location_api.dart" as rust;

class LocationService {
  final Logger _logger = Logger((LocationService).toString());

  // Refresh discovery if it ran before the city index loaded.
  bool needsPlaceNames = false;
  bool get loadingPlaceNames => _loading != null;
  bool get downloadsEnabled =>
      ServiceLocator.instance.prefs.getBool(
        NetworkClient.locationDownloadsKey,
      ) ??
      false;

  rust.LocationIndex? _index;
  Future<rust.LocationIndex?>? _loading;
  bool _indexLoadFailed = false;
  bool _retryIndexAfterLoad = false;
  final _countryNames = <String, CountryNames>{};

  LocationService() {
    Connectivity().onConnectivityChanged.listen((connections) {
      if (!connections.any((result) => result != ConnectivityResult.none)) {
        return;
      }
      if (_loading != null) {
        _retryIndexAfterLoad = true;
      } else if (_indexLoadFailed) {
        _indexLoadFailed = false;
        _loadIndex();
      }
    });
    Future.delayed(const Duration(seconds: 3), () {
      _loadIndex();
    });
  }

  Future<Map<City, List<EnteFile>>> getFilesInCity(
    List<EnteFile> allFiles,
    String query,
  ) async {
    // A missing or downloading city index should never block the other search sections.
    if (query.isEmpty) {
      needsPlaceNames = allFiles.isNotEmpty && _index == null;
      if (allFiles.isEmpty) return {};
      if (needsPlaceNames) {
        _loadIndex().ignore();
        return {};
      }
    }
    final index = await _loadIndex();
    if (index == null) return {};
    final files = allFiles.where((file) => file.hasLocation).toList();
    final groups = await index.groupCities(
      coordinates: _coordinates(files),
      query: query,
    );
    return {
      for (final group in groups)
        _city(group.city): [
          for (final position in group.coordinateIndices) files[position],
        ],
    };
  }

  Future<Map<String, List<EnteFile>>> getFilesInCountry(
    List<EnteFile> allFiles,
    String query,
    String locale,
  ) async {
    if (query.isEmpty) return {};
    final index = await _loadIndex();
    if (index == null) return {};
    final names = _countryNames[locale] ??= await CountryNamesClient.get(
      locale,
      nativeLocales: nativeCountryLocales,
    );
    final matchingCodes = names.matchingCodes(query);
    if (matchingCodes.isEmpty) return {};
    final files = allFiles.where((file) => file.hasLocation).toList();
    final groups = await index.groupCountries(
      coordinates: _coordinates(files),
      region: names.region,
    );
    return {
      for (final group in groups)
        if (matchingCodes.contains(group.code))
          names.names[group.code]!: [
            for (final position in group.coordinateIndices) files[position],
          ],
    };
  }

  Future<rust.LocationIndex?> getLocationIndex() => _loadIndex();

  Future<void> setDownloadsEnabled(bool enabled) async {
    await ServiceLocator.instance.prefs.setBool(
      NetworkClient.locationDownloadsKey,
      enabled,
    );
    if (!enabled) return;
    // An in-flight cache-only lookup may have started before the opt-in.
    await _loading;
    _indexLoadFailed = false;
    await _loadIndex();
  }

  City _city(rust.LocationCity city) => City(
    city: city.name,
    country: city.country,
    lat: city.latitude,
    lng: city.longitude,
  );

  Future<rust.LocationIndex?> _loadIndex() {
    if (_index != null) return Future.value(_index);
    if (_indexLoadFailed) return Future.value(null);
    return _loading ??= _openIndex();
  }

  Future<rust.LocationIndex?> _openIndex() async {
    final startTime = DateTime.now();
    try {
      final root = (await getApplicationSupportDirectory()).path;
      _index = downloadsEnabled
          ? await rust.openLocationIndex(assetRoot: root)
          : await rust.openCachedLocationIndex(assetRoot: root);
      if (_index == null) return null;
      _logger.info(
        "Loaded location index in ${DateTime.now().difference(startTime).inMilliseconds}ms",
      );
      return _index;
    } catch (e) {
      _logger.warning("Failed to load location index: $e");
      return null;
    } finally {
      final retryAfterLoad = _retryIndexAfterLoad;
      _retryIndexAfterLoad = false;
      _loading = null;
      if (needsPlaceNames) {
        needsPlaceNames = _index == null;
        Bus.instance.fire(LocationTagUpdatedEvent());
      }
      if (_index == null) {
        if (retryAfterLoad) {
          _loadIndex().ignore();
        } else {
          _indexLoadFailed = true;
        }
      }
    }
  }

  Future<List<LocalEntity<LocationTag>>> getLocationTags() async {
    final data = await entityService.getEntities(EntityType.location);
    return [
      for (final entry in data)
        LocalEntity(LocationTag.fromJson(json.decode(entry.data)), entry.id),
    ];
  }

  Future<LocalEntity<LocationTag>> saveLocation(
    String name,
    Location centerPoint,
    double radius, {
    String? id,
  }) async {
    final tag = LocationTag(
      name: name,
      radius: radius,
      centerPoint: centerPoint,
    );
    final saved = await entityService.addOrUpdate(
      EntityType.location,
      tag.toJson(),
      id: id,
    );
    Bus.instance.fire(LocationTagUpdatedEvent());
    return LocalEntity(tag, saved.id);
  }

  List<String>? convertLocationToDMS(Location centerPoint) {
    if (centerPoint.latitude == null || centerPoint.longitude == null) {
      return null;
    }
    final lat = centerPoint.latitude!;
    final long = centerPoint.longitude!;
    final latRef = lat >= 0 ? "N" : "S";
    final longRef = long >= 0 ? "E" : "W";
    final latDMS = _convertCoordinateToDMS(lat.abs());
    final longDMS = _convertCoordinateToDMS(long.abs());

    return [
      "${latDMS[0]}°${latDMS[1]}'${latDMS[2]}\" $latRef",
      "${longDMS[0]}°${longDMS[1]}'${longDMS[2]}\" $longRef",
    ];
  }

  List<int> _convertCoordinateToDMS(double coordinate) {
    final degrees = coordinate.floor();
    final minutes = ((coordinate - degrees) * 60).floor();
    final seconds = ((coordinate - degrees - minutes / 60) * 3600).floor();
    return [degrees, minutes, seconds];
  }

  Future<void> deleteLocationTag(String locTagEntityId) async {
    await entityService.deleteEntry(locTagEntityId);
    Bus.instance.fire(LocationTagUpdatedEvent());
  }
}

List<EnteFile> filesInsideLocationTag(
  List<EnteFile> files,
  Location centerPoint,
  double radius,
) {
  final indices = rust.indicesWithinRadiusKm(
    points: _coordinates(files),
    center: _coordinate(centerPoint),
    radiusKm: radius,
  );
  return [for (final index in indices) files[index]];
}

List<rust.LocationCoordinate> _coordinates(List<EnteFile> files) => [
  for (final file in files) _coordinate(file.location!),
];

rust.LocationCoordinate _coordinate(Location location) =>
    rust.LocationCoordinate(
      latitude: location.latitude!,
      longitude: location.longitude!,
    );

class City {
  final String city;
  final String country;
  final double lat;
  final double lng;

  const City({
    required this.city,
    required this.country,
    required this.lat,
    required this.lng,
  });
}

class GPSData {
  final String? latRef;
  final List<double>? lat;
  final String? longRef;
  final List<double>? long;

  GPSData(this.latRef, this.lat, this.longRef, this.long);

  Location? toLocationObj() {
    final lat = this.lat;
    final long = this.long;
    if (lat == null || long == null || lat.length < 3 || long.length < 3) {
      return null;
    }

    final latRef = this.latRef?.toLowerCase();
    final longRef = this.longRef?.toLowerCase();
    int? latSign;
    int? longSign;
    if (latRef == null && longRef == null) {
      latSign = lat.any((element) => element < 0) ? -1 : 1;
      longSign = long.any((element) => element < 0) ? -1 : 1;
    } else if (latRef == null || longRef == null) {
      return null;
    } else {
      if (latRef.startsWith('n')) {
        latSign = 1;
      } else if (latRef.startsWith('s')) {
        latSign = -1;
      }
      if (longRef.startsWith('e')) {
        longSign = 1;
      } else if (longRef.startsWith('w')) {
        longSign = -1;
      }
    }

    if (latSign == null || longSign == null) {
      return null;
    }

    final latParts = latRef == null
        ? lat.map((part) => part.abs()).toList()
        : lat;
    final longParts = longRef == null
        ? long.map((part) => part.abs()).toList()
        : long;
    final result = Location(
      latitude: latSign * (latParts[0] + latParts[1] / 60 + latParts[2] / 3600),
      longitude:
          longSign * (longParts[0] + longParts[1] / 60 + longParts[2] / 3600),
    );
    if (Location.isValidLocation(result)) {
      return result;
    } else {
      return null;
    }
  }
}
