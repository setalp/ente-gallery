import 'dart:io';

import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/services/gallery_lock_screen_host.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('photos_token_');
    messenger.setMockMethodCallHandler(paths, (_) async => root.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      await root.delete(recursive: true);
    });
  });

  const pinHash = 'qDYlvbzm0XuhPsae4hj0yk+l66xy6Hc5Mek9bUMMc6A=';
  const salt = 'BwcHBwcHBwcHBwcHBwcHBw==';
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';
  group(
    'lock persistence',
    () {
      setUpAll(
        () =>
            EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library)),
      );
      for (final method in [LockMethod.device, LockMethod.pin]) {
        test(
          'local gallery keeps its migrated ${method.name} lock across two launches',
          () async {
            final values = <String, String>{
              if (method == LockMethod.pin) ...{
                'ls_pin': pinHash,
                'ls_salt': salt,
              },
            };
            FlutterSecureStorage.setMockInitialValues(values);
            SharedPreferences.setMockInitialValues({
              'should_show_lock_screen': true,
            });
            final preferences = await SharedPreferences.getInstance();
            final lock = LockScreenSettings.instance;
            final config = Configuration.instance;
            for (var launch = 0; launch < 2; launch++) {
              await config.init(preferences);
              await lock.init(const GalleryLockScreenHost());
              expect(await lock.shouldShowLockScreen(), isTrue);
              expect(lock.lockMethod, method);
              expect(
                preferences.containsKey('should_show_lock_screen'),
                isFalse,
              );
            }
          },
        );
      }
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
