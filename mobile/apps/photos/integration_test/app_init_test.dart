import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'gallery_perf.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized()
    ..framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Gallery startup to first visible thumbnail', (tester) async {
    await prepareGallery(binding);
    await binding.traceAction(
      () => launchGallery(tester, binding),
      reportKey: 'app_init_summary',
    );
  }, semanticsEnabled: false);
}
