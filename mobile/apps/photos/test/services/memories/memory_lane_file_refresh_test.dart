import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/memory_lane/memory_lane_models.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test('a late file check cannot restore a pending edit to People', () async {
    await seedTimeline();
    void refresh() =>
        Bus.instance.fire(LocalPhotosUpdatedEvent.backgroundSync());
    // A file pass that supersedes startup must still replace an expired slot.
    await cache.updateMemoriesStripSchedule(
      {laneGroup},
      MemoryLaneSchedule(
        personID: laneGroup,
        isCluster: true,
        beginShowingAt: DateTime.now()
            .subtract(const Duration(days: 31))
            .microsecondsSinceEpoch,
      ),
    );
    expect(await cache.getCurrentMemoriesStripSchedule(), isNull);
    final held = api.store.pauseNextMembership = LookupGate();
    final startup = lane.init();
    await held.entered;
    try {
      await waitForLaneRefresh(refresh);
    } finally {
      held.resume();
    }
    await startup;
    expect(lane.readyPersonIds.value, contains(laneGroup));
    expect(await visibleGroupLengths(waitFor: laneGroup), [8, 8]);
    final timeline = (await cache.getTimeline(laneGroup))!;

    final lookup = api.store.pauseNextMembership = LookupGate();
    refresh();
    await lookup.entered;
    try {
      // The held check already read the file before its pixels changed.
      await FilesDB.instance.queueMlEdits([timeline.entries.first.fileId]);
      await waitForLaneRefresh(refresh);
      expect(lane.readyPersonIds.value, isEmpty);
    } finally {
      lookup.resume();
    }
    await pumpEventQueue();
    expect(lane.readyPersonIds.value, isEmpty);
  });
}
