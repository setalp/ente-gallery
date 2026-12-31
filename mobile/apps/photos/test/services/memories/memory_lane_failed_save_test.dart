import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/people_changed_event.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test('a failed timeline save cannot restore a split face', () async {
    await seedTimeline();
    await lane.init();
    expect(await visibleGroupLengths(), [8, 8]);

    final file = File('${directory.path}/faces_timeline/cache.json');
    await file.delete();
    await Directory(file.path).create();
    final failure = Logger.root.onRecord.firstWhere(
      (record) =>
          record.loggerName == 'MemoryLaneCacheService' &&
          record.error is FileSystemException,
    );
    final faces = api.store.faces[laneGroup]!;
    faces.remove(faces.first);
    api.store.counts[laneGroup] = faces.length;
    Bus.instance.fire(
      PeopleChangedEvent(
        type: PeopleEventType.removedFaceFromCluster,
        source: laneGroup,
      ),
    );
    await failure.timeout(const Duration(seconds: 3));
    expect(await visibleGroupLengths(), [0, 0]);
  });
}
