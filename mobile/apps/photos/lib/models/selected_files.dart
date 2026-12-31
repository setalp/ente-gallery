import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:collection/collection.dart' show IterableExtension;
import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/clear_selections_event.dart';
import 'package:photos/models/file/dummy_file.dart';
import 'package:photos/models/file/extensions/file_props.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/utils/device_info.dart';

typedef _AssetVersion = ({String identity, int? revision});

class _SelectionToken {
  _AssetVersion? version;
  Future<void>? pending;

  bool get missing => pending == null && version == null;
}

/// Keep the original MediaStore identity until deselection, even across reloads.
/// Capture once per selection gesture, including whole-day and swipe selections.
class SelectionIdentities {
  SelectionIdentities({
    Future<Map<String, String>> Function(List<String>)? read,
  }) : _read = read;

  static SelectionIdentities? capture(Iterable<EnteFile> files) =>
      Platform.isAndroid ? (SelectionIdentities()..add(files)) : null;

  final Future<Map<String, String>> Function(List<String>)? _read;
  final _tokens = <String, _SelectionToken>{};

  // Keep pending reads alive when the originating selection is cleared.
  SelectionIdentities copy() =>
      SelectionIdentities(read: _read).._tokens.addAll(_tokens);

  Future<Map<String, _AssetVersion>> _lookup(Map<String, int?> expected) async {
    final ids = expected.keys.toList();
    final client = LocalMediaClient.instance;
    if (_read != null || !supportsDeviceFolders) {
      final tokens =
          await (_read?.call(ids) ??
              client.assetIdentities(ids, forSelection: true));
      return tokens.map(
        (id, token) => MapEntry(id, (identity: token, revision: null)),
      );
    }
    // The displayed row can already be stale before the first tap.
    final (tokens, revisions) = await client.assetVersions(ids);
    return {
      for (final id in ids)
        if (tokens[id] != null &&
            revisions[id] != null &&
            (expected[id] == null || expected[id] == revisions[id]))
          id: (identity: tokens[id]!, revision: revisions[id]),
    };
  }

  void add(Iterable<EnteFile> files) {
    final ids = {
      for (final file in files)
        if (!file.isTrash &&
            file.localID != null &&
            !_tokens.containsKey(file.localID))
          file.localID!: file.mediaRevision,
    };
    if (ids.isEmpty) return;
    // Resolve the original entries, even if an ID is reselected mid-query.
    final batch = {for (final id in ids.keys) id: _SelectionToken()};
    _tokens.addAll(batch);
    final pending = _lookup(ids)
        .catchError((Object error, StackTrace stack) {
          Logger(
            'SelectionIdentities',
          ).warning('Could not verify selection', error, stack);
          return <String, _AssetVersion>{};
        })
        .then((tokens) {
          for (final entry in batch.entries) {
            entry.value.version = tokens[entry.key];
            entry.value.pending = null;
          }
        });
    for (final token in batch.values) {
      token.pending = pending;
    }
  }

  void _retain(Iterable<EnteFile> files) {
    final keep = files.map((f) => f.localID).nonNulls.toSet();
    _tokens.removeWhere((id, _) => !keep.contains(id));
  }

  Future<Map<String, _AssetVersion?>> _versions(Iterable<String> ids) async {
    final selected = {for (final id in ids) id: _tokens[id]};
    final pending = selected.values
        .map((token) => token?.pending)
        .nonNulls
        .toSet();
    if (pending.isNotEmpty) await Future.wait(pending);
    return selected.map((id, token) => MapEntry(id, token?.version));
  }

  // FolderTransferPolicy checks this again when Android prepares the transfer.
  Future<Map<String, String?>> snapshot(Iterable<String> ids) async =>
      (await _versions(ids)).map(
        (id, version) => MapEntry(
          id,
          version?.revision == null
              ? version?.identity
              : '${version!.identity}:${version.revision}',
        ),
      );

  Future<Map<String, String>> _verified(List<EnteFile> files) async {
    final ids = {
      for (final file in files)
        if (file.localID != null) file.localID!: file.mediaRevision,
    };
    final expected = await _versions(ids.keys);
    final current = await _lookup(ids);
    return {
      for (final entry in current.entries)
        if (entry.value == expected[entry.key]) entry.key: entry.value.identity,
    };
  }

  Future<Set<EnteFile>> changed(List<EnteFile> files) async {
    final verified = await _verified(files);
    return files.where((file) => !verified.containsKey(file.localID)).toSet();
  }

  Future<bool> canView(EnteFile file) async {
    try {
      await verify([file]);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, String>> verify(List<EnteFile> files) async {
    final verified = await _verified(files);
    if (files.any((file) => !verified.containsKey(file.localID))) {
      throw StateError('Photo selection changed. Select the photos again.');
    }
    return verified;
  }
}

class SelectedFiles extends ChangeNotifier {
  SelectedFiles({
    this.dedupeByUploadID = false,
    SelectionIdentities? identities,
  }) : identities =
           identities ?? (Platform.isAndroid ? SelectionIdentities() : null),
       files = dedupeByUploadID ? _IndexedSelectionFiles() : <EnteFile>{};

  SelectedFiles.forPicker({this.identities})
    : dedupeByUploadID = false,
      files = <EnteFile>{};

  final SelectionIdentities? identities;
  final bool dedupeByUploadID;
  final Set<EnteFile> files;

  void toggleSelection(EnteFile fileToToggle) {
    if (fileToToggle is DummyFile) {
      return;
    }
    final EnteFile? alreadySelected = files.firstWhereOrNull(
      (element) => _isMatch(fileToToggle, element),
    );
    if (alreadySelected != null) {
      files.remove(alreadySelected);
      identities?._tokens.remove(alreadySelected.localID);
    } else {
      files.add(fileToToggle);
      identities?.add([fileToToggle]);
    }
    notifyListeners();
  }

  void toggleGroupSelection(Set<EnteFile> filesToToggle) {
    final nonDummyFiles = _selectableFiles(filesToToggle);
    if (nonDummyFiles.isEmpty) {
      return;
    }
    if (areAllSelected(nonDummyFiles)) {
      unSelectAll(nonDummyFiles);
    } else {
      selectAll(nonDummyFiles);
    }
  }

  bool areAllSelected(Iterable<EnteFile> candidates) => dedupeByUploadID
      ? candidates.every(isFileSelected)
      : files.containsAll(candidates);

  void selectAll(Set<EnteFile> filesToSelect) {
    final nonDummyFiles = _selectableFiles(filesToSelect);
    if (dedupeByUploadID) nonDummyFiles.removeWhere(isFileSelected);
    files.addAll(nonDummyFiles);
    identities?.add(nonDummyFiles);
    notifyListeners();
  }

  void unSelectAll(Set<EnteFile> filesToUnselect, {bool skipNotify = false}) {
    final aliases = dedupeByUploadID
        ? (_IndexedSelectionFiles()..addAll(filesToUnselect))
        : null;
    files.removeWhere(
      (file) => aliases != null
          ? aliases.matches(file)
          : filesToUnselect.contains(file),
    );
    identities?._retain(files);
    if (!skipNotify) {
      notifyListeners();
    }
  }

  bool isFileSelected(EnteFile file) {
    final selected = files;
    if (selected is _IndexedSelectionFiles) return selected.matches(file);
    final EnteFile? alreadySelected = files.firstWhereOrNull(
      (element) => _isMatch(file, element),
    );
    return alreadySelected != null;
  }

  bool _isMatch(EnteFile first, EnteFile second) {
    if (dedupeByUploadID) {
      if (first.uploadedFileID != null && second.uploadedFileID != null) {
        return first.uploadedFileID == second.uploadedFileID;
      }
      if (first.localID != null && first.localID == second.localID) {
        return true;
      }
    }
    if (first.generatedID != null && second.generatedID != null) {
      if (first.generatedID == second.generatedID) {
        return true;
      }
    } else if (first.uploadedFileID != null && second.uploadedFileID != null) {
      return first.uploadedFileID == second.uploadedFileID;
    } else if (first.localID != null && second.localID != null) {
      return first.localID == second.localID;
    }
    return false;
  }

  void clearAll({bool fireEvent = true}) {
    if (fireEvent) {
      Bus.instance.fire(ClearSelectionsEvent());
    }
    files.clear();
    identities?._tokens.clear();
    notifyListeners();
  }

  void retainFiles(Set<EnteFile> filesToRetain) {
    // A first-import selection may gain a database ID without changing media.
    final retained = <EnteFile>[];
    final aliases = dedupeByUploadID
        ? (_IndexedSelectionFiles()..addAll(filesToRetain))
        : null;
    Map<String, EnteFile>? indexed;
    Map<_SelectionToken, EnteFile>? pending;
    for (final file in files) {
      var current = filesToRetain.lookup(file);
      if (current == null &&
          (file.generatedID == null || dedupeByUploadID) &&
          file.localID != null) {
        indexed ??= {
          for (final item in filesToRetain)
            if (item.localID != null) item.localID!: item,
        };
        current = indexed[file.localID];
      }
      final token = identities?._tokens[file.localID];
      if (token?.missing ?? false) continue;
      final selected = token?.version?.revision ?? file.mediaRevision;
      if (selected != null &&
          current?.mediaRevision != null &&
          selected != current!.mediaRevision) {
        continue;
      }
      if (token?.pending != null && current != null) {
        (pending ??= {})[token!] = current;
      }
      if (aliases != null) {
        if (aliases.matches(file)) retained.add(file);
      } else if (current != null) {
        retained.add(current);
      }
    }
    files
      ..clear()
      ..addAll(retained);
    identities?._retain(files);
    if (pending != null) unawaited(_checkPending(pending));
    notifyListeners();
  }

  // First import can finish before the selection read. Only update the
  // original selection, even if the same ID was deselected and picked again.
  Future<void> _checkPending(Map<_SelectionToken, EnteFile> pending) async {
    await Future.wait(pending.keys.map((token) => token.pending!).toSet());
    final changed = {
      for (final MapEntry(key: token, value: file) in pending.entries)
        if (identities?._tokens[file.localID] == token &&
            (token.missing ||
                (token.version?.revision != null &&
                    file.mediaRevision != null &&
                    token.version!.revision != file.mediaRevision)))
          file,
    };
    if (changed.isNotEmpty) unSelectAll(changed, skipNotify: !hasListeners);
  }

  void replaceSelection(Set<EnteFile> filesToSelect) {
    final nonDummyFiles = _selectableFiles(filesToSelect);
    files
      ..clear()
      ..addAll(nonDummyFiles);
    identities?._retain(files);
    identities?.add(files);
    notifyListeners();
  }

  Set<EnteFile> _selectableFiles(Iterable<EnteFile> candidates) {
    if (!dedupeByUploadID) {
      return candidates.where((file) => file is! DummyFile).toSet();
    }
    final result = _IndexedSelectionFiles();
    for (final file in candidates) {
      if (file is! DummyFile && !result.matches(file)) {
        result.add(file);
      }
    }
    return result;
  }
}

class _IndexedSelectionFiles extends SetBase<EnteFile> {
  final _files = <EnteFile>{};
  final _uploaded = <int, int>{};
  final _local = <String, int>{};
  final _generated = <int, int>{};
  final _unuploadedLocal = <String, int>{};
  final _unuploadedGenerated = <int, int>{};

  bool matches(EnteFile file) {
    final uploadedID = file.uploadedFileID;
    if (uploadedID != null && _uploaded.containsKey(uploadedID)) return true;
    final local = uploadedID == null ? _local : _unuploadedLocal;
    final generated = uploadedID == null ? _generated : _unuploadedGenerated;
    return (file.localID != null && local.containsKey(file.localID)) ||
        (file.generatedID != null && generated.containsKey(file.generatedID));
  }

  @override
  bool add(EnteFile file) {
    if (!_files.add(file)) return false;
    _updateIdentities(file, 1);
    return true;
  }

  @override
  bool remove(Object? value) {
    if (value is! EnteFile || !_files.remove(value)) return false;
    _updateIdentities(value, -1);
    return true;
  }

  void _updateIdentities(EnteFile file, int change) {
    _updateCount(_uploaded, file.uploadedFileID, change);
    _updateCount(_local, file.localID, change);
    _updateCount(_generated, file.generatedID, change);
    if (file.uploadedFileID == null) {
      _updateCount(_unuploadedLocal, file.localID, change);
      _updateCount(_unuploadedGenerated, file.generatedID, change);
    }
  }

  void _updateCount<T>(Map<T, int> counts, T? identity, int change) {
    if (identity == null) return;
    final count = (counts[identity] ?? 0) + change;
    if (count == 0) {
      counts.remove(identity);
    } else {
      counts[identity] = count;
    }
  }

  @override
  void clear() {
    _files.clear();
    _uploaded.clear();
    _local.clear();
    _generated.clear();
    _unuploadedLocal.clear();
    _unuploadedGenerated.clear();
  }

  @override
  bool contains(Object? element) => _files.contains(element);

  @override
  EnteFile? lookup(Object? element) => _files.lookup(element);

  @override
  Iterator<EnteFile> get iterator => _files.iterator;

  @override
  int get length => _files.length;

  @override
  EnteFile get first => _files.first;

  @override
  EnteFile get last => _files.last;

  @override
  Set<EnteFile> toSet() => _files.toSet();
}
