import 'package:flutter_test/flutter_test.dart';
import 'package:photos/module/download/thumbnail.dart' show cachedFaceCropPath;

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test('a crop restored after first computation fills the strip', () async {
    await seedTimeline(cached: false);
    final crop = cachedFaceCropPath(api.store.faces[laneGroup]!.last, false);
    final bytes = await crop.readAsBytes();
    await crop.delete();
    final lookup = api.store.pauseFaces = LookupGate();
    await lane.init();
    await lookup.entered;
    await waitForLaneRefresh(lookup.resume, until: laneGroup);
    expect((await cache.getTimeline(laneGroup))?.entries, hasLength(8));
    expect(lane.readyPersonIds.value, isEmpty);

    await crop.writeAsBytes(bytes);
    await lane.ensureTimelineReachability(laneGroup, isCluster: true);
    expect(await visibleGroupLengths(waitFor: laneGroup), [8, 8]);
    expect(lane.readyPersonIds.value, contains(laneGroup));
  });
}
