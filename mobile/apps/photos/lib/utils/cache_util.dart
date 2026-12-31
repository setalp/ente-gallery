import "dart:convert" show utf8;
import "dart:developer" show log;
import "dart:io";

import "package:computer/computer.dart";
import "package:logging/logging.dart";
import "package:uuid/uuid.dart";

final _computer = Computer.shared();

final _logger = Logger("CacheUtil");

Future<void> writeToJsonFile<P>(
  String filePath,
  P data,
  String Function(P) toJsonString,
) async {
  final args = {
    "filePath": filePath,
    "data": data,
    "toJsonString": toJsonString,
  };
  await _computer.compute<Map<String, dynamic>, void>(
    _writeToJsonFile<P>,
    param: args,
    taskName: "writeToJsonFile",
  );
}

Future<void> _writeToJsonFile<P>(Map<String, dynamic> args) async {
  final file = File(args["filePath"] as String);
  final toJsonString = args["toJsonString"] as String Function(P);
  await writeJsonAtomically(file, toJsonString(args["data"] as P));
}

Future<void> writeJsonAtomically(
  File file,
  String json, {
  bool flush = false,
}) async {
  // Engines can read and write the same cache concurrently.
  final temp = File("${file.path}.${const Uuid().v4()}.tmp");
  await file.parent.create(recursive: true);
  try {
    await temp.writeAsString(json, flush: flush);
    await temp.rename(file.path);
  } catch (_) {
    if (temp.existsSync()) await temp.delete();
    rethrow;
  }
}

Future<P?> decodeJsonFile<P>(
  String filePath,
  P Function(String) jsonDecodeMethod,
) async {
  final args = {"filePath": filePath, "jsonDecode": jsonDecodeMethod};
  final cache = await _computer.compute<Map<String, dynamic>, P?>(
    _decodeJsonFile<P>,
    param: args,
    taskName: "decodeJsonFile",
  );
  if (cache == null) {
    _logger.warning("Failed to decode JSON file at $filePath");
  } else {
    _logger.info("Successfully decoded JSON file at $filePath");
  }
  return cache;
}

Future<P?> _decodeJsonFile<P>(Map<String, dynamic> args) async {
  final file = File(args["filePath"] as String);
  final List<int> bytes;
  try {
    bytes = await file.readAsBytes();
  } on PathNotFoundException {
    return null;
  }
  final decode = args["jsonDecode"] as P Function(String);
  try {
    return decode(utf8.decode(bytes));
  } catch (_) {
    // Legacy caches used character codes directly.
    try {
      return decode(String.fromCharCodes(bytes));
    } catch (e, s) {
      // Another engine may have already replaced the invalid file.
      log("Error decoding JSON cache $e, \n $s");
      return null;
    }
  }
}
