import 'package:flutter_test/flutter_test.dart';

import 'memories_fixture.dart';
import 'memory_lane_fixture.dart';

void main() {
  setUpMemoryLane();

  test(
    'a retained cluster ID cannot expose old faces during refresh',
    () async {
      await seedTimeline();
      final faces = api.store.faces[laneGroup]!;
      faces.remove(faces.first);
      api.store.counts[laneGroup] = faces.length;
      await prefs.setInt(
        'graph_face_clustering.regrouped_at',
        DateTime.now().microsecondsSinceEpoch,
      );
      final lookup = api.store.pauseFaces = LookupGate();
      await lane.init();
      await lookup.entered;
      final visible = await visibleGroupLengths();
      await waitForLaneRefresh(lookup.resume);
      expect(visible, [0, 0]);
    },
  );
}
