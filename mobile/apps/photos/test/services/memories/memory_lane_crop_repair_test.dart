import 'package:flutter_test/flutter_test.dart';
import 'package:photos/module/download/thumbnail.dart' show cachedFaceCropPath;

import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test(
    'a restored crop makes the timeline eligible for a strip slot',
    () async {
      await seedTimeline();
      await cache.updateMemoriesStripSchedule({laneGroup}, null);
      final timeline = (await cache.getTimeline(laneGroup))!;
      final crop = cachedFaceCropPath(timeline.entries.last.faceId, false);
      final bytes = await crop.readAsBytes();
      await crop.delete();
      await lane.init();
      expect(lane.readyPersonIds.value, isEmpty);

      await crop.writeAsBytes(bytes);
      await lane.ensureTimelineReachability(laneGroup, isCluster: true);
      expect(lane.hasReadyTimelineSync(laneGroup, isCluster: true), isTrue);
      expect(await visibleGroupLengths(), [8, 8]);
    },
  );
}
