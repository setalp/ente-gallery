import 'package:photos/events/files_updated_event.dart';
import 'package:photos/models/file/file.dart';

class LocalPhotosUpdatedEvent extends FilesUpdatedEvent {
  final bool hasNewLocalDiscovery;
  final bool hasRecentNewLocalDiscovery;
  final bool affectsLocations;
  final Set<String> changedDateIDs;

  LocalPhotosUpdatedEvent(
    super.updatedFiles, {
    super.type,
    required super.source,
    this.hasNewLocalDiscovery = false,
    this.hasRecentNewLocalDiscovery = false,
    this.affectsLocations = true,
    this.changedDateIDs = const {},
  });

  LocalPhotosUpdatedEvent.metadata(
    List<EnteFile> files, {
    bool locationsChanged = false,
    Set<String> changedDateIDs = const {},
  }) : this(
         files,
         source: 'offlineImportMetadata',
         changedDateIDs: changedDateIDs,
         affectsLocations:
             locationsChanged ||
             files.any(
               (f) => changedDateIDs.contains(f.localID) && f.hasLocation,
             ),
         type: changedDateIDs.isNotEmpty
             ? EventType.captureTimeChanged
             : EventType.metadataUpdated,
       );

  LocalPhotosUpdatedEvent.backgroundSync()
    : this([], source: 'backgroundSync', type: EventType.backgroundSync);

  bool get isRemoval => type == EventType.deletedFromDevice;
  bool get mayIncludeRemovals => isRemoval || type == EventType.backgroundSync;
  bool get isMetadataUpdate =>
      type == EventType.metadataUpdated || type == EventType.captureTimeChanged;
  bool get affectsFolderCovers => type != EventType.metadataUpdated;
  bool get affectsSemanticResults =>
      this is! LocalPhotosAddedEvent && type != EventType.metadataUpdated;

  late final _updatedIDs = updatedFiles
      .map((file) => file.localID)
      .nonNulls
      .toSet();

  bool removes(EnteFile file) =>
      isRemoval && _updatedIDs.contains(file.localID);

  bool affectsContentOf(String? localID) =>
      type == EventType.backgroundSync ||
      (!isMetadataUpdate &&
          this is! LocalPhotosAddedEvent &&
          _updatedIDs.contains(localID));

  bool removeUnavailableFiles(List<EnteFile> files) {
    if (!isRemoval || updatedFiles.isEmpty) return false;
    final before = files.length;
    files.removeWhere(removes);
    return files.length != before;
  }

  factory LocalPhotosUpdatedEvent.fromImport({
    required List<EnteFile> updatedFiles,
    required List<EnteFile> newlyInsertedFiles,
    required String source,
    required bool hasOnlyNewFiles,
  }) {
    final sevenDaysAgo = DateTime.now()
        .subtract(const Duration(days: 7))
        .microsecondsSinceEpoch;
    final hasRecentNewLocalDiscovery = newlyInsertedFiles.any(
      (file) => (file.creationTime ?? 0) > sevenDaysAgo,
    );
    if (hasOnlyNewFiles) {
      return LocalPhotosAddedEvent(
        newlyInsertedFiles,
        source: source,
        hasRecentNewLocalDiscovery: hasRecentNewLocalDiscovery,
      );
    }
    return LocalPhotosUpdatedEvent(
      updatedFiles,
      source: source,
      hasNewLocalDiscovery: newlyInsertedFiles.isNotEmpty,
      hasRecentNewLocalDiscovery: hasRecentNewLocalDiscovery,
    );
  }
}

class LocalPhotosAddedEvent extends LocalPhotosUpdatedEvent {
  LocalPhotosAddedEvent(
    super.updatedFiles, {
    required super.source,
    required super.hasRecentNewLocalDiscovery,
  }) : super(hasNewLocalDiscovery: true);
}
