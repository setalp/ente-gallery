import 'package:photos/models/file/file.dart';

class FileLoadResult {
  final List<EnteFile> files;
  final bool hasMore;

  FileLoadResult(this.files, this.hasMore);
}

/// Search results keep a complete, already ordered snapshot.
extension ResultFileLoader on List<EnteFile> {
  Future<FileLoadResult> loadInRange(
    int start,
    int end, {
    int? limit,
    bool? asc,
  }) async {
    final files = where(
      (file) => file.creationTime! >= start && file.creationTime! <= end,
    ).toList();
    return FileLoadResult(files, files.length < length);
  }
}
