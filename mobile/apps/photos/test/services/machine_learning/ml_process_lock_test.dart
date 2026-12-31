import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/services/app_lifecycle_service.dart';
import 'package:photos/services/machine_learning/ml_process_lock.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'pause and failed refresh preserve the last successful cache check',
    () async {
      SharedPreferences.setMockInitialValues({});
      final app = AppLifecycleService.instance
        ..init(await SharedPreferences.getInstance())
        ..onAppInForeground('resume');
      await app.refreshBackgroundCaches((_) async {});
      final workerUpdate = DateTime.now().microsecondsSinceEpoch;
      app.onAppInBackground('pause before the worker releases the lock');
      app.onAppInForeground('resume');
      late int previous;
      await expectLater(
        app.refreshBackgroundCaches((since) async {
          previous = since;
          throw StateError('read failed');
        }),
        throwsStateError,
      );
      await app.refreshBackgroundCaches((since) async {
        expect(since, previous);
        expect(since, lessThanOrEqualTo(workerUpdate));
      });
    },
  );

  const channel = MethodChannel('io.ente.photos.platform/process_lock');

  testWidgets('only the current resume catches up after the worker drains', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    AppLifecycleService.instance.init(await SharedPreferences.getInstance());
    var active = true;
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return active
          ? {'origin': 'bg', 'operation': 'scan', 'heldForMillis': 1}
          : null;
    });
    final reads = <int>[];
    var scans = 0;
    final handoff = BackgroundCacheHandoff((since) async {
      reads.add(since);
    });
    Future<void> resume() =>
        handoff.resume(observeWorker: true, onInitialRefresh: () => scans++);

    final first = resume();
    await tester.pump();
    expect([reads.length, scans], [1, 1]);
    handoff.cancel();
    final beforePause = calls.length;
    await tester.pump(const Duration(seconds: 1));
    await first;
    expect(calls, hasLength(beforePause));

    final second = resume();
    await tester.pump();
    final current = resume();
    await tester.pump();
    expect([reads.length, scans], [3, 3]);
    active = false;
    await tester.pump(const Duration(seconds: 1));
    await Future.wait([second, current]);
    expect([reads.length, scans], [4, 3]);
    // A marker dated before the first read can be published during the drain.
    expect(reads.toSet(), hasLength(1));

    // The worker was already gone before this read.
    await resume();
    expect([reads.length, scans], [5, 4]);
    expect(calls.map((call) => call.method), everyElement('processLock.state'));
    expect(
      calls.map((call) => call.arguments['name']),
      everyElement('background_process'),
    );
  });

  testWidgets('an unavailable worker channel preserves the checkpoint', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    AppLifecycleService.instance.init(await SharedPreferences.getInstance());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      throw PlatformException(code: 'unavailable');
    });
    final reads = <int>[];
    final handoff = BackgroundCacheHandoff((since) async => reads.add(since));
    await handoff.resume(observeWorker: true);
    expect(reads, hasLength(1));
    await handoff.resume(observeWorker: false);
    expect(reads, [reads.first, reads.first]);
  });

  testWidgets('a queued reload preserves the checkpoint during a newer probe', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    AppLifecycleService.instance.init(await SharedPreferences.getInstance());
    final probe = Completer<void>();
    var probes = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (++probes != 3) return null;
      await probe.future;
      return {'origin': 'bg', 'operation': 'scan', 'heldForMillis': 1};
    });
    final held = Completer<void>();
    final checks = <int>[];
    final handoff = BackgroundCacheHandoff((since) async {
      checks.add(since);
      if (checks.length == 1) await held.future;
    });
    final old = handoff.resume(observeWorker: true);
    await tester.pump();
    handoff.cancel();
    final queued = handoff.resume(observeWorker: true);
    await tester.pump();
    expect(checks, hasLength(1));
    handoff.cancel();
    final current = handoff.resume(observeWorker: true);
    await tester.pump();
    held.complete();
    await Future.wait([old, queued]);
    expect(checks, [checks.first, checks.first]);
    probe.complete();
    await current;
    expect(checks, hasLength(4));
    expect(checks.toSet(), hasLength(1));
  });

  testWidgets('background observation does not grant ML exclusivity', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.arguments['name'], 'ml');
      if (call.method == 'processLock.tryAcquire') return false;
      expect(call.method, 'processLock.state');
      return {'origin': 'bg', 'operation': 'fullRun', 'heldForMillis': 1};
    });
    final attempt = await MlProcessLock.instance.tryRunExclusive(
      MlOperation.fullRun,
      () async => fail('The worker still owns ML'),
      background: false,
    );
    expect(attempt, MlLockAttempt.deniedByOtherEngine);
    await tester.pump();
  });
}
