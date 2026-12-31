import "dart:io";
import "dart:typed_data";

import "package:dio/dio.dart";
import "package:dio/io.dart";

/// Default Dart HTTP access is disabled in foreground and background engines.
/// Optional assets use a separate adapter, with no account or library headers.
class GalleryHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException(
      "Network access is disabled for the local gallery",
    );
  }

  HttpClient _assetClient() => super.createHttpClient(null);

  static void install() => HttpOverrides.global = GalleryHttpOverrides();
}

/// Only public, allowlisted memory assets may use Dart HTTP. Models use the
/// native pinned asset catalog and its cancellable downloader.
class GalleryAssetAdapter implements HttpClientAdapter {
  GalleryAssetAdapter({
    required this.allowMemoryDownloads,
    HttpClientAdapter? transport,
  }) : _transport =
           transport ??
           IOHttpClientAdapter(
             createHttpClient: () => GalleryHttpOverrides()._assetClient(),
           );

  final bool Function() allowMemoryDownloads;
  final HttpClientAdapter _transport;

  static bool isMemoryAsset(Uri uri) {
    if (uri.scheme != "https" ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.path.contains("%") ||
        uri.pathSegments.contains("..")) {
      return false;
    }
    if (uri.host == "music.ente.com") {
      return uri.path == "/tracks.json" ||
          RegExp(r'^/[A-Za-z0-9_./-]+\.mp3$').hasMatch(uri.path);
    }
    return false;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final authorized = allowMemoryDownloads() && isMemoryAsset(options.uri);
    if (!authorized ||
        !const {"GET", "HEAD"}.contains(options.method) ||
        options.data != null ||
        requestStream != null) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
        error: "Asset download is not authorized",
      );
    }
    // Never follow a redirect to an unreviewed endpoint, or forward cookies,
    // authorization, account IDs, client fingerprints, or arbitrary headers.
    options.followRedirects = false;
    options.maxRedirects = 0;
    final range = options.headers[HttpHeaders.rangeHeader];
    final ifRange = options.headers[HttpHeaders.ifRangeHeader];
    options.headers.clear();
    if (range is String && RegExp(r'^bytes=\d+-\d*$').hasMatch(range)) {
      options.headers[HttpHeaders.rangeHeader] = range;
    }
    if (ifRange is String && !ifRange.contains(RegExp(r'[\r\n]'))) {
      options.headers[HttpHeaders.ifRangeHeader] = ifRange;
    }
    return _transport.fetch(options, null, cancelFuture);
  }

  @override
  void close({bool force = false}) => _transport.close(force: force);
}
