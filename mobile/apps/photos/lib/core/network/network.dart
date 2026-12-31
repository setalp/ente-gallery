import "package:dio/dio.dart";
import "package:photos/core/network/gallery_network_policy.dart";
import "package:shared_preferences/shared_preferences.dart";

class NetworkClient {
  NetworkClient._privateConstructor();
  static final NetworkClient instance = NetworkClient._privateConstructor();
  static const kConnectTimeout = 15;
  static const memoryDownloadsKey = "gallery.memory_asset_downloads";
  static const locationDownloadsKey = "gallery.location_asset_downloads";

  late final Dio assetDio;

  void init(SharedPreferences preferences) {
    assetDio =
        Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: kConnectTimeout),
            ),
          )
          ..httpClientAdapter = GalleryAssetAdapter(
            allowMemoryDownloads: () =>
                preferences.getBool(memoryDownloadsKey) ?? false,
          );
  }
}
