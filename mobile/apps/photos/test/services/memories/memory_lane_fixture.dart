import 'dart:async';

import 'package:computer/computer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/models/memory_lane/memory_lane_models.dart';
import 'package:photos/module/download/thumbnail.dart' show cachedFaceCropPath;
import 'package:photos/services/memory_lane/memory_lane_cache_service.dart';
import 'package:photos/services/memory_lane/memory_lane_service.dart';
import 'package:photos/services/sync/offline_import_metadata_service.dart';

import 'memories_fixture.dart';

final lane = MemoryLaneService.instance;
final cache = MemoryLaneCacheService.instance;
const laneGroup = 'lane';

// Each startup race runs in its own test isolate. MemoryLaneService.init
// registers permanent listeners and reads the initial roster only once.
void setUpMemoryLane() {
  setUpMemories();
  setUp(() async {
    await Computer.shared().turnOn(workersCount: 1);
    addTearDown(Computer.shared().turnOff);
  });
}

Future<void> seedTimeline({
  String? personId,
  String group = laneGroup,
  bool cached = true,
}) async {
  final db = await FilesDB.instance.sqliteAsyncDB;
  final local = List.generate(8, (i) => '$group$i');
  final keys = await OfflineFilesDB.instance.ensureLocalIntIds(local);
  final entries = <MemoryLaneEntry>[];
  // Four photos in each of two years are just enough to qualify.
  for (var i = 0; i < local.length; i++) {
    final date = DateTime.utc(2020 + i ~/ 4, 3, i + 1);
    final key = keys[local[i]]!;
    final face = '${key}_100_200_500_600';
    await cachedFaceCropPath(face, false).writeAsBytes([1]);
    entries.add(
      MemoryLaneEntry(
        faceId: face,
        fileId: key,
        creationTimeMicros: date.microsecondsSinceEpoch,
        year: date.year,
      ),
    );
  }
  await db.executeBatch(
    "INSERT INTO files (local_id, creation_time, local_datetime, title, modification_time, file_type) "
    "VALUES (?1, ?2, ?2, 'lane.jpg', 0, 0)",
    [
      for (var i = 0; i < local.length; i++)
        [local[i], entries[i].creationTimeMicros],
    ],
  );
  final id = personId ?? group;
  final isCluster = personId == null;
  api.store.faces[group] = entries.map((entry) => entry.faceId).toSet();
  api.store.counts[group] = entries.length;
  if (personId == null) {
    api.store.clusters.add(group);
  } else {
    api.store.owners[group] = personId;
  }
  if (!cached) return;
  final then = DateTime.now()
      .subtract(const Duration(seconds: 10))
      .microsecondsSinceEpoch;
  const version = 5;
  await cache.ensureComputeLogVersion(version);
  await cache.upsertTimelineAndLog(
    MemoryLanePersonTimeline(
      personId: id,
      isCluster: isCluster,
      isEligible: true,
      updatedAtMicros: then,
      entries: entries,
    ),
    MemoryLaneComputeLogEntry(
      personId: id,
      isCluster: isCluster,
      name: isCluster ? null : 'Alex',
      faceCount: entries.length,
      lastComputedMicros: then,
      logicVersion: version,
    ),
    () => true,
  );
  if (isCluster) {
    await cache.updateMemoriesStripSchedule(
      {},
      MemoryLaneSchedule(personID: id, isCluster: true, beginShowingAt: then),
    );
  }
}

Future<void> correctLaneDate(int micros, {String? sizeOnly}) async {
  final db = FilesDB.instance;
  final ids = ['lane4', ?sizeOnly];
  final event = await OfflineImportMetadataService.processBatch(
    await db.getLocalFiles(ids),
    (file) async {
      if (file.localID == 'lane4') file.creationTime = micros;
      final updated = await db.updateOfflineImportMetadata(
        file.generatedID!,
        modificationTime: file.modificationTime!,
        processingVersion: OfflineImportMetadataService.kProcessingVersion,
        creationTime: file.creationTime,
        dimensions: (width: 1024, height: 1024),
      );
      file.localDateTime = file.metadataWallClock;
      return updated;
    },
  );
  expect(event.updatedFiles.map((f) => f.localID), unorderedEquals(ids));
  expect(event.changedDateIDs, {'lane4'});
  expect((await db.getLocalFiles(['lane4'])).single.creationTime, micros);
  await waitForLaneRefresh(() => Bus.instance.fire(event));
}

Future<List<int>> visibleGroupLengths({String? waitFor}) async {
  final strip = await lane.getScheduledMemoriesStripTimeline();
  if (waitFor != null) expect(strip?.personId, waitFor);
  final direct = await lane.getTimeline(waitFor ?? laneGroup, isCluster: true);
  return [strip?.entries.length ?? 0, direct?.entries.length ?? 0];
}

Future<void> waitForLaneRefresh(
  void Function() trigger, {
  String? until,
  String? untilReady,
}) async {
  final ready = Completer<void>();
  void listener() {
    if (!ready.isCompleted &&
        (untilReady == null ||
            lane.readyPersonIds.value.contains(untilReady)) &&
        (until == null || api.store.processed.contains(until))) {
      ready.complete();
    }
  }

  lane.readyPersonIds.addListener(listener);
  try {
    trigger();
    await ready.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () => fail(
        'Waiting for ${untilReady ?? until ?? "timeline"} refresh, processed ${api.store.processed}',
      ),
    );
  } finally {
    lane.readyPersonIds.removeListener(listener);
  }
}
