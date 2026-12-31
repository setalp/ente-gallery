import 'dart:typed_data';

import 'package:photos/core/cache/lru_map.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/models/file/file.dart';

class ThumbnailInMemoryLruCache {
  static final LRUMap<String, Uint8List?> _map = LRUMap(1000);

  // Unindexed covers do not yet have a database row to distinguish reused IDs.
  static int _generation = 0;
  static int get generation => _generation;

  static String key(EnteFile file, int? size) =>
      '${file.cacheKey()}_${size ?? thumbnailLargeSize}';

  static Uint8List? get(EnteFile file, [int? size]) =>
      _map.get(key(file, size));

  static void put(EnteFile file, Uint8List? imageData, [int? size]) {
    _map.put(key(file, size), imageData);
  }

  static void clearCache(EnteFile file) {
    _map.remove(key(file, thumbnailLargeSize));
    _map.remove(key(file, thumbnailSmallSize));
  }

  static void clearAll() {
    _generation++;
    _map.clear();
  }
}
