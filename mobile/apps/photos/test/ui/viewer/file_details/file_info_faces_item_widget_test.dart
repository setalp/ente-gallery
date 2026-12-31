import 'dart:io';

import 'package:ente_strings/ente_strings.dart';
import 'package:ente_ui/components/loading_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/ente_theme_data.dart';
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/module/download/thumbnail.dart' show cachedFaceCropPath;
import 'package:photos/ui/viewer/file_details/file_info_face_widget.dart';
import 'package:photos/ui/viewer/file_details/file_info_faces_item_widget.dart';

import '../../../services/memories/memories_fixture.dart';
import '../../../services/memories/memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();
  late EnteFile photo;
  late int id;
  setUp(() async {
    final person = await seedPerson('Alex', [laneGroup]);
    await seedTimeline(personId: person);
    final entry = (await cache.getTimeline(person))!.entries.first;
    id = entry.fileId;
    photo = (await lane.getTimelineFiles([id]))[id]!;
    await cachedFaceCropPath(
      entry.faceId,
      true,
    ).writeAsBytes(await File('assets/memories.jpg').readAsBytes());
  });

  testWidgets('Details refreshes edited faces once and hides removed files', (
    tester,
  ) async {
    final sheet = MaterialApp(
      theme: lightThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: Scaffold(body: FacesItemWidget(photo)),
    );
    await tester.pumpWidget(sheet);
    Future<void> waitFor(Finder expected, {bool visible = true}) async {
      for (
        var i = 0;
        i < 100 && expected.evaluate().isNotEmpty != visible;
        i++
      ) {
        await tester.runAsync(() => pumpEventQueue(times: 2));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(expected, visible ? findsOneWidget : findsNothing);
    }

    final face = find.byType(FileInfoFaceWidget);
    await waitFor(face);
    await tester.runAsync(() => FilesDB.instance.queueMlEdits([id]));
    final strings = tester.element(face).strings;
    Bus.instance.fire(
      LocalPhotosUpdatedEvent([photo], source: 'syncAllChange'),
    );
    await waitFor(find.text(strings.imageNotAnalyzed));
    expect(face, findsNothing);

    await tester.runAsync(
      () => FilesDB.instance.invalidatePendingEdits((_) async {}),
    );
    final reads = api.store.faceLookups..clear();
    Bus.instance.fire(LocalPhotosUpdatedEvent.backgroundSync());
    Bus.instance.fire(PeopleChangedEvent());
    await waitFor(face);
    expect(reads, [id]);

    final removed = await tester.runAsync(
      () => FilesDB.instance.deleteUnSyncedLocalFiles([photo.localID!]),
    );
    Bus.instance.fire(
      LocalPhotosUpdatedEvent(
        removed!,
        type: EventType.deletedFromDevice,
        source: 'localSync',
      ),
    );
    Bus.instance.fire(PeopleChangedEvent());
    await tester.pump();
    await tester.pump();
    expect(face, findsNothing);
    expect(find.text(strings.addPerson), findsNothing);

    // The open pager can rebuild a page from its original snapshot.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(sheet);
    await waitFor(find.byType(EnteLoadingWidget), visible: false);
    expect(face, findsNothing);
    expect(find.text(strings.addPerson), findsNothing);
  });
}
