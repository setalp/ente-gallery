import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/ente_theme_data.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/ui/viewer/people/person_face_widget.dart';

void main() {
  testWidgets('incremental updates retry pending and failed covers', (
    tester,
  ) async {
    final previous = PathProviderPlatform.instance;
    final paths = _UnavailableIndex();
    PathProviderPlatform.instance = paths;
    addTearDown(() => PathProviderPlatform.instance = previous);
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        home: const PersonFaceWidget(clusterID: 'group', useFullFile: false),
      ),
    );
    Bus.instance.fire(PeopleChangedEvent());
    await tester.pump();
    expect(paths.attempts, 1);
    paths.lookup.complete();
    await tester.pumpAndSettle();
    expect(paths.attempts, 2);
    expect(find.byIcon(Icons.person_outline), findsOneWidget);

    Bus.instance.fire(PeopleChangedEvent());
    await tester.pumpAndSettle();
    expect(paths.attempts, 3);
  });
}

class _UnavailableIndex extends PathProviderPlatform {
  final lookup = Completer<void>();
  int attempts = 0;

  @override
  Future<String?> getApplicationDocumentsPath() async {
    attempts++;
    await lookup.future;
    throw StateError('Index unavailable');
  }
}
