import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/ml_consent_changed_event.dart';
import 'package:photos/main.dart' as app;
import 'package:photos/service_locator.dart';
import 'package:photos/services/machine_learning/ml_exceptions.dart';
import 'package:photos/services/machine_learning/ml_model_download_service.dart';
import 'package:photos/services/machine_learning/model_download_policy.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/src/rust/api/ml_indexing_api.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.fluttercommunity.plus/connectivity');
  const events = MethodChannel('dev.fluttercommunity.plus/connectivity_status');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final api = _Api();
  final service = MLModelDownloadService.instance;
  late SharedPreferences prefs;
  late PathProviderPlatform paths;
  var network = <String>['wifi'];
  Future<List<String>> Function()? readNetwork;
  final wasBackground = app.isProcessBg;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    ServiceLocator.instance.localSettings = LocalSettings(prefs);
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths();
    EntePhotosRust.initMock(api: api);
  });
  setUp(() async {
    await prefs.clear();
    api.handles.clear();
    api.textReady = true;
    api.checkIndex = null;
    readNetwork = null;
    network = ['wifi'];
    app.isProcessBg = false;
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => readNetwork == null ? network : await readNetwork!(),
    );
    messenger.setMockMethodCallHandler(events, (_) async => null);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(events, null);
    app.isProcessBg = wasBackground;
  });
  tearDownAll(() {
    PathProviderPlatform.instance = paths;
    EntePhotosRust.dispose();
  });
  Future<void> handoff(List<String> values) async {
    network = values;
    final delivered = Completer<void>();
    ServicesBinding.instance.channelBuffers.push(
      events.name,
      const StandardMethodCodec().encodeSuccessEnvelope(values),
      (_) => delivered.complete(),
    );
    await delivered.future;
    await Future<void>.delayed(Duration.zero);
  }

  test(
    'cached text search bypasses paused and busy offline indexing',
    () async {
      network = ['none'];
      await localSettings.toggleLocalMLIndexing();
      expect(localSettings.isMLLocalIndexingEnabled, isFalse);
      final indexing = Completer<bool>();
      api.checkIndex = () => indexing.future;
      final pending = service.ensureModelsDownloaded(onlyIndexingModels: true);
      try {
        await service.ensureClipTextDownloaded().timeout(
          const Duration(seconds: 2),
        );
        expect(api.handles, isEmpty);
      } finally {
        indexing.complete(true);
        await pending;
      }
      await localSettings.setLocalGalleryMLConsent(false);
      await expectLater(
        service.ensureClipTextDownloaded(),
        throwsA(isA<ModelDownloadNetworkException>()),
      );
    },
  );

  test('missing text requests only text over an allowed connection', () async {
    api.textReady = false;
    network = ['mobile'];
    await expectLater(
      service.ensureClipTextDownloaded(),
      throwsA(isA<ModelDownloadNetworkException>()),
    );
    expect(api.textReady, isFalse);
    network = ['wifi'];
    await service.ensureClipTextDownloaded();
    expect(api.textReady, isTrue);
  });

  test('cached indexing bypasses a pending text-only download', () async {
    api.textReady = false;
    final checking = Completer<void>();
    final response = Completer<List<String>>();
    readNetwork = () {
      if (!checking.isCompleted) checking.complete();
      return response.future;
    };
    await service.syncDownloadStateFromDisk();
    expect(service.areIndexingModelsDownloaded, isTrue);
    expect(service.areModelsDownloaded(onlyIndexingModels: false), isFalse);
    expect(checking.isCompleted, isFalse);

    final pending = service.ensureModelsDownloaded(onlyIndexingModels: false);
    await checking.future;
    try {
      await service
          .ensureModelsDownloaded(onlyIndexingModels: true)
          .timeout(const Duration(seconds: 2));
      expect(api.handles, isEmpty);
    } finally {
      response.complete(['wifi']);
      await pending;
    }
    expect(service.areModelsDownloaded(onlyIndexingModels: false), isTrue);
  });

  test('denied downloads still allow the native cached-model path', () async {
    for (final connection in ['mobile', 'none']) {
      network = [connection];
      final result = await service.withDownloadPolicy((handle) async {
        expect((handle as _Cancellation).cancelled, isTrue);
        return 'cached';
      });
      expect(result, 'cached');
      expect(api.handles.last.disposed, isTrue);
    }
    network = ['wifi'];
    app.isProcessBg = true;
    await service.withDownloadPolicy((handle) async {
      expect((handle as _Cancellation).cancelled, isTrue);
    });
  });

  for (final change in ['mobile', 'consent', 'settings']) {
    test('active native download is cancelled on $change change', () async {
      if (change == 'settings') {
        network = ['mobile'];
        await localSettings.setDownloadModelsOverMobileData(true);
      }
      await service.withDownloadPolicy((handle) async {
        final token = handle as _Cancellation;
        expect(token.cancelled, isFalse);
        if (change == 'mobile') {
          await handoff(['mobile']);
        } else if (change == 'consent') {
          Bus.instance.fire(MLConsentChangedEvent(false));
          await Future<void>.delayed(Duration.zero);
        } else {
          await localSettings.setDownloadModelsOverMobileData(false);
          readNetwork = () =>
              Future.error(StateError('Connectivity unavailable'));
          await service.onDownloadPolicyChanged();
          // Wait for the normal retry's cached-model check too.
          await service.ensureModelsDownloaded(onlyIndexingModels: false);
        }
        expect(token.cancelled, isTrue);
      });
      expect(api.handles.first.disposed, isTrue);
    });
  }

  test(
    'handoff while checking connectivity cannot authorize stale Wi-Fi',
    () async {
      final checking = Completer<void>();
      final response = Completer<List<String>>();
      readNetwork = () {
        checking.complete();
        return response.future;
      };
      final pending = service.withDownloadPolicy((handle) async {
        expect((handle as _Cancellation).cancelled, isTrue);
      });
      await checking.future;
      await handoff(['mobile']);
      response.complete(['wifi']);
      await pending;
    },
  );

  test(
    'downloads wait for Wi-Fi or Ethernet unless mobile data is enabled',
    () {
      for (final connection in ConnectivityResult.values) {
        expect(
          permitsModelDownload([connection], allowMobileData: false),
          connection == ConnectivityResult.wifi ||
              connection == ConnectivityResult.ethernet,
        );
        expect(
          permitsModelDownload([connection], allowMobileData: true),
          [
            ConnectivityResult.wifi,
            ConnectivityResult.ethernet,
            ConnectivityResult.mobile,
          ].contains(connection),
        );
      }
      expect(permitsModelDownload([], allowMobileData: true), isFalse);
      expect(
        permitsModelDownload([
          ConnectivityResult.vpn,
          ConnectivityResult.mobile,
        ], allowMobileData: false),
        isFalse,
      );
    },
  );
}

class _Cancellation extends Fake implements ModelDownloadCancellation {
  _Cancellation(bool allowed) : cancelled = !allowed;
  bool cancelled;
  bool disposed = false;
  @override
  void cancel() => cancelled = true;
  @override
  void dispose() => disposed = true;
}

class _Api extends Fake implements EntePhotosRustApi {
  final handles = <_Cancellation>[];
  bool textReady = true;
  Future<bool> Function()? checkIndex;
  @override
  ModelDownloadCancellation crateApiMlIndexingApiModelDownloadCancellationNew({
    required bool allowDownloads,
  }) {
    final handle = _Cancellation(allowDownloads);
    handles.add(handle);
    return handle;
  }

  @override
  Future<bool> crateApiMlIndexingApiAreMlModelsDownloaded({
    required String assetsDir,
    required bool runFaces,
    required bool runClip,
    required bool includeClipText,
  }) async => includeClipText ? textReady : await checkIndex?.call() ?? true;

  @override
  Stream<ModelDownloadEvent> crateApiMlIndexingApiPreloadMlModels({
    required String assetsDir,
    required bool runFaces,
    required bool runClip,
    required bool includeClipText,
    required ModelDownloadCancellation cancellation,
  }) async* {
    expect(includeClipText, isTrue);
    expect(runFaces || runClip, isFalse);
    if ((cancellation as _Cancellation).cancelled) {
      yield const ModelDownloadEvent.failed(
        error: RustMlError.modelDownloadNetwork(message: 'Download denied'),
      );
    } else {
      textReady = true;
    }
  }
}

class _Paths extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async => '/unused';
}
