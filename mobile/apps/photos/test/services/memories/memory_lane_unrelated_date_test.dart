import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/models/file/file.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test('an unrelated date edit cannot interrupt opening a timeline', () async {
    await seedTimeline();
    await lane.init();
    final lookup = api.store.pauseNextMembership = LookupGate();
    final opening = lane.getTimeline(laneGroup, isCluster: true);
    await lookup.entered;
    try {
      Bus.instance.fire(
        LocalPhotosUpdatedEvent.metadata(
          [EnteFile()..localID = 'unrelated'],
          changedDateIDs: {'unrelated'},
        ),
      );
      await pumpEventQueue();
    } finally {
      lookup.resume();
    }
    expect((await opening)?.entries, hasLength(8));
    expect(lane.readyPersonIds.value, contains(laneGroup));
    expect(await visibleGroupLengths(), [8, 8]);
  });
}
