import "dart:io";
import "dart:typed_data";

import "package:dio/dio.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/network/gallery_network_policy.dart";
import "package:photos/core/network/network.dart";
import "package:photos/services/memories/memory_music_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:shared_preferences/shared_preferences.dart";

class RecordingTransport implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  int status = 200;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      "{}",
      status,
      headers: {
        "location": ["https://api.ente.com/upload"],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test("asset client rejects API calls and uploads before transport", () async {
    SharedPreferences.setMockInitialValues({
      NetworkClient.memoryDownloadsKey: true,
    });
    NetworkClient.instance.init(await SharedPreferences.getInstance());
    final client = NetworkClient.instance.assetDio;
    await expectLater(
      client.post("https://api.ente.com/files", data: {"photo": "private"}),
      throwsA(isA<DioException>()),
    );
    await expectLater(
      client.get("https://files.ente.com/?fileID=123"),
      throwsA(isA<DioException>()),
    );
  });

  test("Dart clients outside the asset service cannot create sockets", () {
    final previous = HttpOverrides.current;
    try {
      GalleryHttpOverrides.install();
      expect(() => HttpClient(), throwsA(isA<SocketException>()));
    } finally {
      HttpOverrides.global = previous;
    }
  });

  test(
    "asset consent, request shape and destination are checked before transport",
    () async {
      var consent = false;
      final transport = RecordingTransport();
      final dio = Dio()
        ..httpClientAdapter = GalleryAssetAdapter(
          allowMemoryDownloads: () => consent,
          transport: transport,
        );
      const url = "https://music.ente.com/tracks.json";
      await expectLater(dio.get(url), throwsA(isA<DioException>()));
      expect(transport.requests, isEmpty);
      consent = true;
      for (final blocked in [
        "http://music.ente.com/tracks.json",
        "https://music.ente.com.evil.test/tracks.json",
        "https://music.ente.com:444/tracks.json",
        "https://user:secret@music.ente.com/tracks.json",
        "https://music.ente.com/tracks.json?latitude=12",
        "https://music.ente.com/tracks.json#private",
        "https://music.ente.com/private.jpg",
        "https://api.ente.com/files",
        "https://tile.openstreetmap.org/1/2/3.png",
      ]) {
        await expectLater(dio.get(blocked), throwsA(isA<DioException>()));
      }
      await expectLater(
        dio.post(url, data: "photo"),
        throwsA(isA<DioException>()),
      );
      await expectLater(
        dio.get(url, data: "EXIF"),
        throwsA(isA<DioException>()),
      );
      expect(transport.requests, isEmpty);
      await dio.get(
        url,
        options: Options(
          headers: {
            "Authorization": "secret",
            "Cookie": "private",
            "X-Client-Version": "1",
            "X-Photo-Name": "private.jpg",
          },
        ),
      );
      expect(transport.requests.single.headers, isEmpty);
      expect(transport.requests.single.followRedirects, isFalse);
      consent = false;
      await expectLater(dio.get(url), throwsA(isA<DioException>()));
      expect(transport.requests, hasLength(1));
    },
  );

  test("asset redirects fail without following the Location header", () async {
    final transport = RecordingTransport()..status = 302;
    final dio = Dio()
      ..httpClientAdapter = GalleryAssetAdapter(
        allowMemoryDownloads: () => true,
        transport: transport,
      );
    await expectLater(
      dio.get("https://music.ente.com/tracks.json"),
      throwsA(isA<DioException>()),
    );
    expect(transport.requests, hasLength(1));
    expect(transport.requests.single.maxRedirects, 0);
  });

  test(
    "cached server flags cannot enable cloud features or override disabled ML",
    () async {
      SharedPreferences.setMockInitialValues({
        "ls.local_ml_enabled": false,
        "remote_flags":
            '{"internalUser":true,"faceSearchEnabled":true,"mapEnabled":true}',
        "token": "old-account",
        "user_id": 1,
      });
      final prefs = await SharedPreferences.getInstance();
      expect(LocalSettings(prefs).localGalleryMLConsent, isFalse);
      expect(prefs.getBool(NetworkClient.memoryDownloadsKey) ?? false, isFalse);
      expect(
        prefs.getBool(NetworkClient.locationDownloadsKey) ?? false,
        isFalse,
      );
    },
  );

  test(
    "memory browsing uses cached music without fetching or downloading by default",
    () async {
      SharedPreferences.setMockInitialValues({
        "memory_music_manifest":
            '{"tracks":[{"id":"cached","url":"https://music.ente.com/cached.mp3"},{"id":"missing","url":"https://music.ente.com/missing.mp3"}]}',
      });
      var requests = 0;
      final service = MemoryMusicService(
        preferences: await SharedPreferences.getInstance(),
        fetchManifest: () async {
          requests++;
          return {};
        },
        hasAsset: (url) async => url.endsWith("cached.mp3"),
        cacheAsset: (_) async {
          requests++;
        },
        deleteAsset: (_) async {},
      );
      final tracks = await service.prepare();
      expect(tracks.map((track) => track.id), ["cached"]);
      expect(requests, 0);
    },
  );
}
