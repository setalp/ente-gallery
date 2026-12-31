import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/location_tag_updated_event.dart';
import 'package:photos/models/base/id.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/location/location.dart';
import 'package:photos/models/rituals/ritual_models.dart';
import 'package:photos/models/search/search_types.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/device_folders/device_folder_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  late PathProviderPlatform previous;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('gallery_');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.prefs = await SharedPreferences.getInstance();
  });
  tearDownAll(() async {
    await (await FilesDB.instance.sqliteAsyncDB).close();
    PathProviderPlatform.instance = previous;
    await directory.delete(recursive: true);
  });

  test('Locations skips metadata batches with no location changes', () async {
    final changed = LocalPhotosUpdatedEvent.metadata(
      [],
      locationsChanged: true,
    );
    final refresh = SectionType.location.viewAllUpdateEvents().last.first;
    Bus.instance.fire(LocalPhotosUpdatedEvent.metadata([EnteFile()]));
    Bus.instance.fire(changed);
    expect(await refresh, same(changed));
  });

  test(
    'rituals use folder capture dates and follow renames on the correct volume',
    () async {
      const channel = MethodChannel('io.ente.photos.platform/local_media');
      const camera = MediaFolder(volume: 'card', path: 'DCIM/Camera/');
      const renamed = MediaFolder(volume: 'card', path: 'DCIM/Photos/');
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day, 10);
      final yesterday = DateTime(now.year, now.month, now.day - 1, 10);
      final db = await FilesDB.instance.sqliteAsyncDB;
      await db.execute(
        "INSERT INTO files (local_id, creation_time, title, modification_time, file_type) VALUES ('1', ?, 'photo.jpg', 0, 0)",
        [yesterday.microsecondsSinceEpoch],
      );
      var reads = 0;
      final changes = <Map<String, String>>[];
      var acks = 0;
      void changed(MediaFolder folder, [MediaFolder? to]) {
        changes.add({
          'key': 'done:${folder.id}',
          'volume': folder.volume,
          'path': folder.path,
          'target': to?.path ?? '',
        });
      }

      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'localMedia.folderCompletedChanges') return changes;
        if (call.method == 'localMedia.folderAcknowledgeMoves') {
          expect(call.arguments['keys'], changes.map((item) => item['key']));
          acks++;
          if (acks == 2) {
            expect(ritualsService.rituals.single.folder.id, renamed.id);
            throw PlatformException(code: 'interrupted');
          }
          changes.clear();
          return null;
        }
        reads++;
        expect(call.method, 'localMedia.folderAssetDates');
        expect(call.arguments['volume'], 'card');
        return [
          for (final id in ['1', '2', '3'])
            {
              'id': id,
              'title': 'photo.jpg',
              'createdSeconds': today.millisecondsSinceEpoch ~/ 1000,
              'modifiedSeconds': today.millisecondsSinceEpoch ~/ 1000,
            },
        ];
      });
      addTearDown(() {
        ritualsService.dispose();
        messenger.setMockMethodCallHandler(channel, null);
      });
      await ritualsService.init();
      final ritual = Ritual(
        id: newID('ritual'),
        title: 'Practice',
        folder: camera,
        daysOfWeek: List.filled(7, true),
        timeOfDay: const TimeOfDay(hour: 8, minute: 0),
        remindersEnabled: false,
      );
      await ritualsService.saveRitual(ritual);
      expect(ritualsService.rituals.single.toJson(), ritual.toJson());
      expect(ritualsService.stateNotifier.value.streaks[ritual.id], 2);
      expect(ritualsService.stateNotifier.value.completedToday, {ritual.id});
      expect(ritualsService.isRitualNotification(ritual.id), isTrue);
      expect(ritualsService.isRitualNotification('onThisDay'), isFalse);
      Bus.instance.fire(
        LocalPhotosUpdatedEvent.metadata([EnteFile()..localID = 'other']),
      );
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(reads, 1);
      changed(
        const MediaFolder(volume: 'external_primary', path: 'DCIM/Camera/'),
        renamed,
      );
      await ritualsService.recoverFolderChanges();
      expect(ritualsService.rituals.single.folder.id, camera.id);
      // Native rename completed while the app was stopped. Replay until acknowledged.
      ritualsService.dispose();
      changed(camera, renamed);
      await ritualsService.init();
      expect(changes, isNotEmpty);
      expect(ritualsService.rituals.single.folder.id, renamed.id);
      await ritualsService.recoverFolderChanges();
      expect(changes, isEmpty);
      changed(const MediaFolder(volume: 'external_primary', path: 'DCIM/'));
      await ritualsService.recoverFolderChanges();
      expect(ritualsService.rituals.single.folder.id, renamed.id);
      changed(const MediaFolder(volume: 'card', path: 'DCIM/'));
      await ritualsService.recoverFolderChanges();
      expect(ritualsService.rituals, isEmpty);
      expect(ritualsService.stateNotifier.value.completedToday, isEmpty);
      await ritualsService.saveRitual(ritual);
      expect(ritualsService.rituals.single.folder.id, camera.id);
      await ritualsService.deleteRitual(ritual.id);
      expect(ritualsService.rituals, isEmpty);
      expect(ritualsService.stateNotifier.value.streaks, isEmpty);
    },
  );

  test(
    'custom locations can be created, updated and removed without downloading place names',
    () async {
      const events = MethodChannel(
        'dev.fluttercommunity.plus/connectivity_status',
      );
      messenger.setMockMethodCallHandler(events, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(events, null));
      final places = locationService;
      const point = Location(latitude: 12, longitude: 34);
      const moved = Location(latitude: 15, longitude: 32);
      final updates = Bus.instance.on<LocationTagUpdatedEvent>();
      final created = updates.first;
      await places.saveLocation('Home', point, 2);
      await created;
      final original = (await places.getLocationTags()).single;
      expect(original.item.centerPoint, point);
      await places.saveLocation('Kitchen', moved, .5, id: original.id);
      final edited = (await places.getLocationTags()).single;
      expect(edited.id, original.id);
      expect(edited.item.name, 'Kitchen');
      expect(edited.item.radius, .5);
      expect(edited.item.centerPoint, moved);
      await places.deleteLocationTag(edited.id);
      await expectLater(
        places.saveLocation('Home', point, 2, id: edited.id),
        throwsStateError,
      );
      expect(await places.getLocationTags(), isEmpty);
      expect(places.downloadsEnabled, isFalse);
    },
  );
}

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}
