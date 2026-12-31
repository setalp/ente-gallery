import 'dart:async';
import 'dart:io';

import 'package:computer/computer.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/cache/image_cache.dart';
import 'package:photos/core/cache/thumbnail_in_memory_cache.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/memories_db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/ente_theme_data.dart';
import 'package:photos/events/details_sheet_event.dart';
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/memories_changed_event.dart';
import 'package:photos/events/pause_video_event.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/memories/memory.dart';
import 'package:photos/models/memories/people_memory.dart';
import 'package:photos/models/memories/time_memory.dart';
import 'package:photos/models/memory_lane/memory_lane_models.dart';
import 'package:photos/models/ml/face/person.dart';
import 'package:photos/module/download/thumbnail.dart' show cachedFaceCropPath;
import 'package:photos/service_locator.dart';
import 'package:photos/ui/home/memories/all_memories_page.dart';
import 'package:photos/ui/home/memories/full_screen_memory.dart';
import 'package:photos/ui/viewer/file/file_widget.dart';
import 'package:photos/ui/viewer/gallery/jump_to_date_gallery.dart';
import 'package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart';
import 'package:photos/ui/viewer/people/memory_lane_page_v2.dart';

import '../../../services/memories/memories_fixture.dart';
import '../../../services/memories/memory_lane_fixture.dart';

void main() {
  setUpMemories();
  late PersonEntity person;
  late MemoryLanePersonTimeline timeline;
  late EnteFile photo;
  late EnteFile neighbor;
  late EnteFile third;
  late EnteFile fourth;
  late EnteFile outside;
  late MemoryLaneSchedule seenLane;
  final image = File('assets/memories.jpg');
  final bytes = image.readAsBytesSync();
  void cachePhoto(EnteFile file) {
    FileLruCache.put(file.cacheKey(), image);
    ThumbnailInMemoryLruCache.put(file, bytes, thumbnailSmallSize);
    ThumbnailInMemoryLruCache.put(file, bytes, thumbnailLargeSize);
  }

  setUpAll(() async {
    await Computer.shared().turnOn(workersCount: 1);
    addTearDown(Computer.shared().turnOff);
    final data = PersonData(name: 'Alex', assigned: [laneGroup]);
    final row = await entityService.addOrUpdate(
      EntityType.cgroup,
      data.toJson(),
    );
    person = PersonEntity(row.id, data);
    await seedTimeline(personId: row.id);
    // Open the lazy SQLite readers outside the per-test fake clocks. A reader
    // created during overlapping gallery and player loads outlives that test.
    for (final db in [
      await FilesDB.instance.sqliteAsyncDB,
      await OfflineFilesDB.instance.asyncDB,
    ]) {
      await Future.wait(
        List.generate(db.maxReaders, (_) => db.get('SELECT 1')),
      );
    }
    timeline = (await lane.getTimeline(row.id, forMemories: true))!;
    seenLane = MemoryLaneSchedule(
      personID: row.id,
      isCluster: false,
      beginShowingAt: timeline.updatedAtMicros,
      lastCompletelySeenAt: timeline.updatedAtMicros,
    );
    final files = await lane.getTimelineFiles(
      timeline.entries.map((e) => e.fileId),
    );
    for (final entry in timeline.entries) {
      await cachedFaceCropPath(entry.faceId, false).writeAsBytes(bytes);
      cachePhoto(files[entry.fileId]!);
    }
    photo = files.values.first;
    neighbor = files.values.last;
    third = files.values.elementAt(1);
    fourth = files.values.elementAt(2);
    // Removing this destination must not invalidate the lane itself.
    outside = neighbor.copyWith(localID: 'outside', generatedID: 9999);
    cachePhoto(outside);
    createCache(useSingleton: true);
  });

  // Background sync clears the ID cache. Warm it before each fake clock so
  // finishWrites can wait for the seen writes without racing an ID lookup.
  setUp(() async {
    for (final file in [photo, neighbor, third, fourth, outside]) {
      await memoriesCacheService.markMemoryAsSeen(Memory(file, -1), false);
    }
  });

  // Drain SQLite writes started by the viewer before its fake clock expires.
  Future<void> finishWrites(WidgetTester tester) async {
    await tester.runAsync(() async {
      await (await OfflineFilesDB.instance.asyncDB).writeLock((_) async {});
    });
    await tester.idle();
    await tester.runAsync(() async {
      await (await MemoriesDB.localGalleryInstance.database).writeLock(
        (_) async {},
      );
    });
    await tester.idle();
  }

  Future<NavigatorState> open(WidgetTester tester, Widget viewer) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: const Scaffold(body: Text('Gallery')),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => viewer),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await finishWrites(tester);
    return navigator.currentState!;
  }

  void hide() => Bus.instance.fire(
    PeopleChangedEvent(
      type: PeopleEventType.saveOrEditPerson,
      person: PersonEntity(
        person.remoteID,
        person.data.copyWith(hideFromMemories: true),
      ),
    ),
  );

  Future<void> back(WidgetTester tester, NavigatorState navigator) async {
    await tester.runAsync(() => pumpEventQueue());
    await tester.idle();
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('Gallery'), findsOneWidget);
  }

  PeopleMemory spotlight() => PeopleMemory(
    [Memory(photo, -1)],
    0,
    0,
    PeopleMemoryType.spotlight,
    person.remoteID,
    person.data.name,
    title: 'Spotlight',
  );

  final activeTime = find.byWidgetPredicate(
    (w) => w is FullScreenMemory && w.isActive && w.memoryID == 'time',
  );
  TimeMemory timeCard() => TimeMemory([Memory(photo, -1)], 0, 0, id: 'time');

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() done, {
    Duration step = const Duration(milliseconds: 16),
  }) async {
    await tester.pump();
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(() => pumpEventQueue(times: 3));
      await tester.pump(step);
    }
  }

  void details(bool opened, {bool moved = false}) => Bus.instance.fire(
    DetailsSheetEvent(
      localID: photo.localID,
      uploadedFileID: photo.uploadedFileID,
      opened: opened,
      moved: moved,
    ),
  );

  testWidgets('moving a photo within its volume keeps its memory', (
    tester,
  ) async {
    final card = timeCard();
    await open(
      tester,
      AllMemoriesPage(initialPageIndex: 0, allMemories: [card]),
    );
    details(true);
    await tester.pump();
    Bus.instance.fire(
      LocalPhotosUpdatedEvent([photo], source: 'syncAllChange'),
    );
    await tester.pump();
    details(false, moved: true);
    await tester.pump();
    expect(card.memories.single.file, photo);
    expect(activeTime, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('hiding a Spotlight from details closes only the viewer', (
    tester,
  ) async {
    final navigator = await open(
      tester,
      AllMemoriesPage(initialPageIndex: 0, allMemories: [spotlight()]),
    );
    final viewer = find.byType(FullScreenMemory);
    details(true);
    unawaited(
      showModalBottomSheet<void>(
        context: tester.element(viewer),
        builder: (_) => const SizedBox(height: 150, child: Text('Details')),
      ).then((_) => details(false)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue());
    Bus.instance.fire(
      PeopleChangedEvent(
        type: PeopleEventType.saveOrEditPerson,
        person: PersonEntity(
          person.remoteID,
          person.data.copyWith(isPinned: true),
        ),
      ),
    );
    await tester.pump();
    expect(viewer, findsOneWidget);
    hide();
    await tester.pump();
    expect(find.text('Details'), findsOneWidget);
    await back(tester, navigator);
    expect(viewer, findsNothing);
  });

  testWidgets('an unrelated join leaves the active time card open', (
    tester,
  ) async {
    await open(
      tester,
      AllMemoriesPage(
        initialPageIndex: 2,
        memoryLane: timeline,
        memoryLanePerson: person,
        isFromMemoriesStrip: true,
        memoryLaneSchedule: seenLane,
        allMemories: [
          PeopleMemory(
            [Memory(photo, -1)],
            0,
            0,
            PeopleMemoryType.spotlight,
            'cluster:other',
            null,
            isUnnamedCluster: true,
          ),
          timeCard(),
        ],
      ),
    );
    final active = tester.state(activeTime);
    var pauses = 0;
    final subscription = Bus.instance.on<PauseVideoEvent>().listen(
      (_) => pauses++,
    );
    addTearDown(subscription.cancel);
    expect(tester.widget<FullScreenMemory>(activeTime).onNextMemory, isNotNull);
    hide();
    await tester.pump();
    expect(tester.widget<FullScreenMemory>(activeTime).onNextMemory, isNull);
    Bus.instance.fire(PeopleChangedEvent(mayHavePersonJoins: true));
    await pumpUntil(
      tester,
      () =>
          tester.widget<FullScreenMemory>(activeTime).onPreviousMemory == null,
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(pauses, 0);
    expect(
      tester.widget<FullScreenMemory>(activeTime).onPreviousMemory,
      isNull,
    );
    expect(tester.state(activeTime), same(active));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  void remove(EnteFile file, [EnteFile? other]) => Bus.instance.fire(
    LocalPhotosUpdatedEvent(
      [file, ?other],
      type: EventType.deletedFromDevice,
      source: 'deleteFilesOnDeviceOnly',
    ),
  );

  Future<void> resumeAfterSync(WidgetTester tester) async {
    await tester.runAsync(
      () => memoriesCacheService.clearMemoriesCache(fromDisk: false),
    );
    Bus.instance.fire(LocalPhotosUpdatedEvent.backgroundSync());
    Bus.instance.fire(PeopleChangedEvent());
    Bus.instance.fire(MemoriesChangedEvent());
  }

  testWidgets('viewer deletion also clears resident cards on a disk miss', (
    tester,
  ) async {
    // Its persistent event listeners must outlive the widget's fake clock.
    final service = (await tester.runAsync(() async => createCache()))!;
    final cards = await tester.runAsync(() async {
      await seedSpotlights();
      final cards = await service.getMemories();
      await service.markMemoryAsSeen(cards.first.memories.first, false);
      await spotlightsFile.delete();
      return cards;
    });
    expect(cards, hasLength(4));
    final file = cards!.first.memories.single.file;
    cachePhoto(file);
    await open(
      tester,
      AllMemoriesPage(initialPageIndex: 0, allMemories: cards),
    );
    var changed = false;
    final events = Bus.instance.on<MemoriesChangedEvent>().listen(
      (_) => changed = true,
    );
    addTearDown(events.cancel);
    remove(file);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await finishWrites(tester);
    await pumpUntil(tester, () => changed);
    expect(find.text('Gallery'), findsOneWidget);
    expect(changed, isTrue);
    expect(service.currentMemoriesSync ?? [], isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final background in [false, true]) {
    testWidgets(
      'deletion retires an unbuilt empty neighbor (background: $background)',
      (tester) async {
        if (background) {
          await tester.runAsync(
            () => FilesDB.instance.insertMultiple([outside]),
          );
        }
        await open(
          tester,
          AllMemoriesPage(
            initialPageIndex: 0,
            allMemories: [
              timeCard(),
              TimeMemory([Memory(outside, -1)], 0, 0, id: 'next'),
            ],
          ),
        );
        bool hasNext() =>
            tester.widget<FullScreenMemory>(activeTime).onNextMemory != null;
        expect(hasNext(), isTrue);
        if (background) {
          await tester.runAsync(() async {
            expect(await FilesDB.instance.deleteLocalFile(outside), isTrue);
          });
          await resumeAfterSync(tester);
        } else {
          remove(outside);
        }
        await pumpUntil(tester, () => !hasNext());
        await finishWrites(tester);
        expect(hasNext(), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final cacheFirst in [true, false]) {
    testWidgets(
      'deleting once keeps the next frame (cache first: $cacheFirst)',
      (tester) async {
        final card = timeCard()..memories.add(Memory(neighbor, -1));
        await open(
          tester,
          AllMemoriesPage(initialPageIndex: 0, allMemories: [card]),
        );
        final data = tester.widget<FullScreenMemoryData>(
          find.byType(FullScreenMemoryData),
        );
        final selected = data.memories[data.indexNotifier.value].file;
        expect(selected, same(photo));
        // The cache and the viewer both receive the same removal.
        void prune() => card.memories.removeWhere(
          (m) => m.file.localID == selected.localID,
        );
        if (cacheFirst) prune();
        remove(selected);
        await tester.idle();
        if (!cacheFirst) prune();
        remove(selected);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await finishWrites(tester);
        expect(card.memories.map((m) => m.file), [neighbor]);
        final displayed = tester.widget<FileWidget>(find.byType(FileWidget));
        expect(displayed.file.localID, neighbor.localID);
        expect(activeTime, findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final batch in [false, true]) {
    testWidgets(
      'deletion keeps the first surviving frame at or after the current one (batch: $batch)',
      (tester) async {
        final card = timeCard()
          ..memories.insert(0, Memory(neighbor, -1))
          ..memories.add(Memory(third, -1));
        if (batch) card.memories.add(Memory(fourth, -1));
        await open(
          tester,
          AllMemoriesPage(
            initialPageIndex: 0,
            initialFileIndex: 1,
            isFromWidgetOrNotifications: true,
            allMemories: [card],
          ),
        );
        final data = tester.widget<FullScreenMemoryData>(
          find.byType(FullScreenMemoryData),
        );
        expect(data.indexNotifier.value, 1);
        remove(neighbor, batch ? photo : null);
        await tester.pump();
        expect(data.indexNotifier.value, 0);
        await tester.pump(const Duration(milliseconds: 500));
        final current = batch ? third : photo;
        expect(
          tester.widget<FileWidget>(find.byType(FileWidget)).file,
          current,
        );
        remove(batch ? fourth : third);
        await tester.pump();
        card.memories.clear();
        remove(current);
        await tester.pump();
        await finishWrites(tester);
        expect(find.text('Gallery'), findsOneWidget);
      },
    );
  }

  testWidgets('deleting a later frame before paint keeps the Next tap', (
    tester,
  ) async {
    final card = timeCard()
      ..memories.addAll([Memory(neighbor, -1), Memory(third, -1)]);
    await open(
      tester,
      AllMemoriesPage(initialPageIndex: 0, allMemories: [card]),
    );
    final frame = find.byType(FileWidget);
    await tester.tap(frame);
    remove(third);
    await tester.pump();
    await finishWrites(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.widget<FileWidget>(frame).file, neighbor);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (fromLane, crossed) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      'automatic playback keeps its surviving destination (lane: $fromLane, crossed: $crossed)',
      (tester) async {
        await open(
          tester,
          AllMemoriesPage(
            initialPageIndex: 0,
            memoryLane: fromLane ? timeline : null,
            memoryLanePerson: fromLane ? person : null,
            isFromMemoriesStrip: fromLane,
            allMemories: [
              if (!fromLane) timeCard(),
              TimeMemory([Memory(outside, -1)], 0, 0, id: 'next'),
              TimeMemory([Memory(third, -1)], 0, 0, id: 'last'),
            ],
          ),
        );
        final controller = tester
            .widget<PageView>(find.byType(PageView).first)
            .controller!;
        if (!fromLane) {
          tester.widget<FileWidget>(find.byType(FileWidget)).onFinalFileLoad!(
            memoryDuration: 1,
          );
        }
        const step = Duration(milliseconds: 500);
        await pumpUntil(
          tester,
          () => controller.position.isScrollingNotifier.value,
          step: step,
        );
        await tester.pump();
        await tester.pump(Duration(milliseconds: crossed ? 180 : 60));
        await finishWrites(tester);
        expect(
          controller.page,
          crossed ? inExclusiveRange(0.5, 1.0) : inExclusiveRange(0.0, 0.5),
        );
        // Once the destination is active, losing its predecessor cannot skip it.
        remove(crossed ? photo : outside);
        await tester.idle();
        final target = crossed ? 0 : 1;
        await pumpUntil(tester, () => controller.page == target, step: step);
        await finishWrites(tester);
        await tester.pump();
        expect(controller.page, target);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is FullScreenMemory &&
                w.isActive &&
                w.memoryID == (crossed ? 'next' : 'last'),
          ),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final (swipe, crossed) in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    testWidgets(
      'hide a Spotlight during ${swipe ? 'swipe' : 'Next'} (crossed halfway: $crossed)',
      (tester) async {
        await open(
          tester,
          AllMemoriesPage(
            initialPageIndex: 0,
            allMemories: [
              timeCard(),
              spotlight(),
              if (swipe) TimeMemory([Memory(third, -1)], 0, 0, id: 'last'),
            ],
          ),
        );
        final state = tester.state(activeTime);
        final view = find.byType(PageView).first;
        TestGesture? gesture;
        if (swipe) {
          final width = tester.getSize(view).width;
          gesture = await tester.startGesture(tester.getCenter(view));
          await gesture.moveBy(const Offset(-30, 0));
          await gesture.moveBy(Offset(-width * (crossed ? 0.6 : 0.3), 0));
          await tester.pump();
        } else {
          tester.widget<FullScreenMemory>(activeTime).onNextMemory!();
          await tester.pump();
          await tester.pump(Duration(milliseconds: crossed ? 180 : 60));
        }
        await finishWrites(tester);
        final position = tester.widget<PageView>(view).controller!.page;
        expect(
          position,
          crossed ? inExclusiveRange(0.5, 1.0) : inExclusiveRange(0.0, 0.5),
        );
        hide();
        await tester.idle();
        await gesture?.up();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 700));
        try {
          expect(tester.takeException(), isNull);
          if (crossed) {
            expect(find.text('Gallery'), findsOneWidget);
          } else {
            expect(tester.state(activeTime), same(state));
            expect(
              tester.widget<FullScreenMemory>(activeTime).onNextMemory,
              swipe ? isNotNull : isNull,
            );
          }
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );
  }

  Future<void> correctDate(WidgetTester tester) async {
    final files = FilesDB.instance;
    final corrected = await tester.runAsync(() async {
      final db = await files.sqliteAsyncDB;
      final original = (await files.getLocalFiles(['lane4'])).single;
      Future<void> setTime(int time) => db.execute(
        "UPDATE files SET creation_time = ?, local_datetime = ? WHERE local_id = 'lane4'",
        [time, time],
      );
      addTearDown(() => setTime(original.creationTime!));
      await setTime(DateTime.utc(2020, 5, 17).microsecondsSinceEpoch);
      return files.getLocalFiles(['lane4']);
    });
    Bus.instance.fire(
      LocalPhotosUpdatedEvent.metadata(corrected!, changedDateIDs: {'lane4'}),
    );
  }

  for (final dateEdit in [true, false]) {
    testWidgets(
      '${dateEdit ? "date edit" : "regroup"} retires an unbuilt lane without interrupting the active card',
      (tester) async {
        await open(
          tester,
          AllMemoriesPage(
            initialPageIndex: 1,
            memoryLane: timeline,
            memoryLanePerson: person,
            isFromMemoriesStrip: true,
            memoryLaneSchedule: seenLane,
            allMemories: [timeCard()],
          ),
        );
        final active = tester.state(activeTime);
        expect(
          find.byType(MemoryLanePageV2, skipOffstage: false),
          findsNothing,
        );
        bool hasNext() =>
            tester.widget<FullScreenMemory>(activeTime).onNextMemory != null;
        expect(hasNext(), isTrue);
        if (dateEdit) {
          await correctDate(tester);
        } else {
          final faces = api.store.faces[laneGroup]!;
          final face = timeline.entries.last.faceId;
          expect(faces.remove(face), isTrue);
          addTearDown(() => faces.add(face));
          Bus.instance.fire(
            PeopleChangedEvent(type: PeopleEventType.regroupedFaces),
          );
        }
        await pumpUntil(tester, () => !hasNext());
        expect(tester.state(activeTime), same(active));
        expect(hasNext(), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('an unrelated regroup keeps a rebuilt lane reachable', (
    tester,
  ) async {
    await open(
      tester,
      AllMemoriesPage(
        initialPageIndex: 1,
        memoryLane: timeline,
        memoryLanePerson: person,
        isFromMemoriesStrip: true,
        memoryLaneSchedule: seenLane,
        allMemories: [timeCard()],
      ),
    );
    final id = timeline.personId;
    await tester.runAsync(() async {
      final log = (await cache.getComputeLogEntry(id))!;
      await cache.upsertTimelineAndLog(timeline.copyWith(), log, () => true);
      addTearDown(() => cache.upsertTimelineAndLog(timeline, log, () => true));
    });
    Bus.instance.fire(PeopleChangedEvent(type: PeopleEventType.regroupedFaces));
    await tester.pump();
    tester.widget<FullScreenMemory>(activeTime).onNextMemory!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    final date = find.byIcon(Icons.chevron_right);
    await pumpUntil(tester, () => date.evaluate().isNotEmpty);
    expect(date, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<NavigatorState> openLane(
    WidgetTester tester, {
    required bool fromStrip,
    bool showDate = true,
  }) async {
    final navigator = await open(
      tester,
      fromStrip
          ? AllMemoriesPage(
              initialPageIndex: 0,
              allMemories: const [],
              memoryLane: timeline,
              memoryLanePerson: person,
              isFromMemoriesStrip: true,
            )
          : MemoryLanePageV2(
              personId: person.remoteID,
              isCluster: false,
              person: person,
            ),
    );
    final date = find.byIcon(Icons.chevron_right);
    await pumpUntil(tester, () => date.evaluate().isNotEmpty);
    expect(date, findsOneWidget);
    if (!showDate) return navigator;
    await tester.tap(date);
    await tester.pump();
    final gallery = find.byType(GalleryFilesState);
    await pumpUntil(
      tester,
      () =>
          gallery.evaluate().isNotEmpty &&
          tester.widget<GalleryFilesState>(gallery).galleryFilesOrNull != null,
    );
    await tester.pump(const Duration(milliseconds: 500));
    return navigator;
  }

  for (final (fromLane, background) in [
    (true, false),
    (false, false),
    (false, true),
  ]) {
    testWidgets(
      'editing a photo retires its ${fromLane ? "lane" : "Spotlight"} (background: $background)',
      (tester) async {
        if (fromLane) {
          await openLane(tester, fromStrip: true, showDate: false);
        } else {
          await open(
            tester,
            AllMemoriesPage(initialPageIndex: 0, allMemories: [spotlight()]),
          );
        }
        final player = find.byType(
          fromLane ? MemoryLanePageV2 : FullScreenMemory,
          skipOffstage: false,
        );
        expect(player, findsOneWidget);
        if (background) {
          // The worker finished reindexing before the viewer resumed.
          await tester.runAsync(() async {
            final db = await FilesDB.instance.sqliteAsyncDB;
            Future<void> setTime(int? value) => db.execute(
              'UPDATE files SET modification_time = ? WHERE local_id = ?',
              [value, photo.localID],
            );
            addTearDown(() => setTime(photo.modificationTime));
            await setTime(photo.modificationTime! + 1);
          });
          await resumeAfterSync(tester);
        } else {
          await tester.runAsync(() async {
            final id = await OfflineFilesDB.instance.getOrCreateLocalIntId(
              photo.localID!,
            );
            await FilesDB.instance.queueMlEdits([id]);
            addTearDown(
              () => FilesDB.instance.invalidatePendingEdits((_) async {}),
            );
          });
          Bus.instance.fire(
            LocalPhotosUpdatedEvent([photo], source: 'syncAllChange'),
          );
        }
        await pumpUntil(tester, () => player.evaluate().isEmpty);
        expect(player, findsNothing);
      },
    );
  }

  for (final showDate in [false, true]) {
    testWidgets(
      'a date correction retires a disqualified lane (date open: $showDate)',
      (tester) async {
        final navigator = await openLane(
          tester,
          fromStrip: true,
          showDate: showDate,
        );
        final player = find.byType(MemoryLanePageV2, skipOffstage: false);
        Bus.instance.fire(
          LocalPhotosUpdatedEvent.metadata(
            [photo.copyWith(localID: 'other', generatedID: 99999)],
            changedDateIDs: {'other'},
          ),
        );
        await tester.pump();
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump(const Duration(milliseconds: 500));
        expect(player, findsOneWidget);
        await correctDate(tester);
        await pumpUntil(tester, () => player.evaluate().isEmpty);
        expect(player, findsNothing);
        if (showDate) {
          expect(find.byType(JumpToDateGallery), findsOneWidget);
          await back(tester, navigator);
        }
        expect(find.text('Gallery'), findsOneWidget);
      },
    );
  }

  for (final fromStrip in [true, false]) {
    testWidgets(
      'Memory Lane respects person edits on date return (strip: $fromStrip)',
      (tester) async {
        final navigator = await openLane(tester, fromStrip: fromStrip);
        hide();
        await tester.pump();
        if (!fromStrip) {
          expect(
            find.byType(MemoryLanePageV2, skipOffstage: false),
            findsOneWidget,
          );
          Bus.instance.fire(PeopleChangedEvent(source: person.remoteID));
          await tester.pump();
        }
        final player = find.byType(MemoryLanePageV2, skipOffstage: false);
        await pumpUntil(tester, () => player.evaluate().isEmpty);
        expect(player, findsNothing);
        expect(find.byType(JumpToDateGallery), findsOneWidget);
        await back(tester, navigator);
      },
    );
  }

  testWidgets('deleting a photo in the date gallery closes only Memory Lane', (
    tester,
  ) async {
    final navigator = await openLane(tester, fromStrip: false);
    final date = find.byType(JumpToDateGallery);
    final target = tester.widget<JumpToDateGallery>(date).fileToJumpTo;
    remove(target);
    await tester.pump();
    await tester.runAsync(() => pumpEventQueue());
    final player = find.byType(MemoryLanePageV2, skipOffstage: false);
    await pumpUntil(tester, () => player.evaluate().isEmpty);
    expect(player, findsNothing);
    expect(ModalRoute.of(tester.element(date))!.isCurrent, isTrue);
    await back(tester, navigator);
    expect(find.byType(MemoryLanePageV2), findsNothing);
  });
}
