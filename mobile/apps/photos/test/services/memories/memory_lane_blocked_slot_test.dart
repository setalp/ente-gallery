import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/memory_lane/memory_lane_models.dart';
import 'package:photos/module/download/thumbnail.dart' show cachedFaceCropPath;

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test('a missing crop cannot block another group from the strip', () async {
    await seedTimeline();
    await cache.updateMemoriesStripSchedule(
      {},
      MemoryLaneSchedule(
        personID: laneGroup,
        isCluster: true,
        beginShowingAt: DateTime.now()
            .add(const Duration(days: 1))
            .microsecondsSinceEpoch,
      ),
    );
    final missing = cachedFaceCropPath(api.store.faces[laneGroup]!.last, false);
    await missing.delete();
    const other = 'other';
    await seedTimeline(group: other, cached: false);
    await waitForLaneRefresh(() => unawaited(lane.init()), untilReady: other);

    expect(await visibleGroupLengths(waitFor: other), [8, 8]);
    expect(await missing.exists(), isFalse);
    expect(lane.readyPersonIds.value, {other});
    final slots = (await cache.getCache()).memoriesStripSchedule;
    expect(
      slots[laneGroup]!.beginShowingAt - slots[other]!.beginShowingAt,
      MemoryLaneSchedule.displayDuration.inMicroseconds,
    );
  });
}
