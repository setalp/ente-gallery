import 'package:photos/models/file/file.dart';

class TrashFile extends EnteFile {
  TrashFile.from(super.file, {required this.deleteBy}) : super.from();

  // Time when deletion frees the user's storage.
  final int deleteBy;
}
