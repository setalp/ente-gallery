import 'package:flutter_driver/flutter_driver.dart' as driver;
import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver(
  responseDataCallback: (data) async {
    if (data == null) throw StateError('Missing Gallery benchmark results');
    final name = const [
      'app_init_summary',
      'home_gallery_scrolling_summary',
    ].singleWhere(data.containsKey);
    final timeline = driver.Timeline.fromJson(
      data[name] as Map<String, dynamic>,
    );
    if (timeline.events?.isEmpty ?? true) {
      throw StateError('No timeline events recorded for $name');
    }
    await driver.TimelineSummary.summarize(
      timeline,
    ).writeTimelineToFile(name, pretty: true);
    await writeResponseData(
      Map.of(data)..remove(name),
      testOutputFilename: '$name.metrics',
    );
  },
);
