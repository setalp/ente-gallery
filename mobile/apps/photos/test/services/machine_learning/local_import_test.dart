import 'package:flutter_test/flutter_test.dart';
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/file.dart';

void main() {
  final old = EnteFile()
    ..localID = 'old'
    ..creationTime = 1;
  final recent = EnteFile()
    ..localID = 'recent'
    ..creationTime = DateTime.now().microsecondsSinceEpoch;

  test('open results drop removed device IDs even when row IDs differ', () {
    final files = [old, recent];
    final updated = EnteFile()
      ..localID = old.localID
      ..generatedID = 42;
    final metadata = LocalPhotosUpdatedEvent.metadata([updated]);
    expect(metadata.removeUnavailableFiles(files), isFalse);
    final removal = LocalPhotosUpdatedEvent(
      [updated],
      source: 'localSync',
      type: EventType.deletedFromDevice,
    );
    expect(removal.removeUnavailableFiles(files), isTrue);
    expect(files, [recent]);
    expect(removal.removeUnavailableFiles(files), isFalse);
  });

  test('new imports trigger indexing regardless of capture time', () {
    for (final file in [old, recent]) {
      final event = LocalPhotosUpdatedEvent.fromImport(
        updatedFiles: [file],
        newlyInsertedFiles: [file],
        source: 'loadedPhoto',
        hasOnlyNewFiles: true,
      );
      expect(event, isA<LocalPhotosAddedEvent>());
      expect(event.hasNewLocalDiscovery, isTrue);
      expect(event.hasRecentNewLocalDiscovery, file == recent);
    }
  });

  test('only inserted files count in mixed and metadata-only updates', () {
    for (final inserted in [
      <EnteFile>[],
      [old],
    ]) {
      final event = LocalPhotosUpdatedEvent.fromImport(
        updatedFiles: [recent, ...inserted],
        newlyInsertedFiles: inserted,
        source: 'loadedPhoto',
        hasOnlyNewFiles: false,
      );
      expect(event.hasNewLocalDiscovery, inserted.isNotEmpty);
      expect(event.hasRecentNewLocalDiscovery, isFalse);
    }
    expect(
      LocalPhotosUpdatedEvent.metadata([recent]).hasNewLocalDiscovery,
      isFalse,
    );
  });
}
