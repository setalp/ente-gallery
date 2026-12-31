import "dart:async";

import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/location_tag_updated_event.dart";
import "package:photos/events/magic_cache_updated_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/models/search/search_result.dart";
import "package:photos/services/search_service.dart";

enum ResultType {
  deviceCollection,
  file,
  location,
  locationSuggestion,
  month,
  year,
  fileType,
  fileExtension,
  fileCaption,
  event,
  faces,
  magic,
  cameraMake,
  cameraModel,
}

enum SectionType { face, magic, location, fileTypesAndExtension }

extension SectionTypeExtensions on SectionType {
  String sectionTitle(BuildContext context) {
    switch (this) {
      case SectionType.face:
        return context.strings.people;
      case SectionType.magic:
        return context.strings.discover;
      case SectionType.location:
        return context.strings.locations;
      case SectionType.fileTypesAndExtension:
        return context.strings.fileTypes;
    }
  }

  String getEmptyStateText(BuildContext context) {
    switch (this) {
      case SectionType.face:
        return context.strings.searchPersonsEmptySection;
      case SectionType.magic:
        return context.strings.searchDiscoverEmptySection;
      case SectionType.location:
        return context.strings.searchLocationEmptySection;
      case SectionType.fileTypesAndExtension:
        return context.strings.searchFileTypesAndNamesEmptySection;
    }
  }

  bool get sortByName => this != SectionType.face && this != SectionType.magic;

  Future<List<SearchResult>> getData(BuildContext? context, {int? limit}) {
    switch (this) {
      case SectionType.face:
        return SearchService.instance.getAllFace(
          limit,
          coverHeroTagPrefix: "people_discover",
        );
      case SectionType.magic:
        return SearchService.instance.getMagicSectionResults(
          context!,
          limit: limit,
        );
      case SectionType.location:
        return SearchService.instance.getAllLocationTags(limit);
      case SectionType.fileTypesAndExtension:
        return SearchService.instance.getAllFileTypesAndExtensionsResults(
          context!,
          limit,
        );
    }
  }

  List<Stream<Event>> viewAllUpdateEvents() {
    switch (this) {
      case SectionType.location:
        return [
          Bus.instance.on<LocationTagUpdatedEvent>(),
          Bus.instance.on<LocalPhotosUpdatedEvent>().where(
            (event) => event.affectsLocations,
          ),
        ];
      case SectionType.magic:
        return [
          Bus.instance.on<MagicCacheUpdatedEvent>(),
          Bus.instance.on<LocalPhotosUpdatedEvent>().where(
            (event) => event.affectsSemanticResults,
          ),
        ];
      case SectionType.face:
        return [
          Bus.instance.on<PeopleChangedEvent>(),
          Bus.instance.on<LocalPhotosUpdatedEvent>().where(
            (event) => event.isRemoval,
          ),
        ];
      default:
        return [];
    }
  }
}
