import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/ui/device_picker/device_media_library.dart';
import 'package:photos/utils/device_info.dart';

import '../ui/device_picker/device_picker_test_helpers.dart';

void main() {
  testWidgets('stale displayed revisions cannot authorize a new selection', (
    tester,
  ) async {
    supportsDeviceFolders = true;
    addTearDown(() => supportsDeviceFolders = false);
    var revision = 2;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('io.ente.photos.platform/local_media'),
      (call) async => [
        {'5': 'original'},
        {'5': revision},
      ],
    );
    final files = [
      EnteFile()
        ..localID = '5'
        ..mediaRevision = 1,
    ];
    final stale = SelectionIdentities()..add(files);
    expect(await stale.snapshot(['5']), {'5': null});
    final tile = devicePickerFileFromAsset('Camera', media('5'), files.single);
    final picked = SelectionIdentities()..add([tile]);
    expect(await picked.changed([tile]), contains(tile));
    revision = 1;
    final current = SelectionIdentities()..add(files);
    expect(await current.verify(files), {'5': 'original'});
    expect(await current.snapshot(['5']), {'5': 'original:1'});
    final pending = [EnteFile()..localID = '5'];
    final guest = SelectedFiles(identities: SelectionIdentities())
      ..selectAll(pending.toSet());
    addTearDown(guest.dispose);
    final copy = guest.identities!.copy();
    final refreshed = {
      EnteFile()
        ..localID = '5'
        ..generatedID = 1
        ..mediaRevision = 2,
    };
    // First import can finish before the native selection lookup does.
    guest.retainFiles(refreshed);
    expect(await copy.snapshot(['5']), {'5': 'original:1'});
    guest.retainFiles(refreshed);
    expect(guest.files.length, 0);
    // Reconcile without waiting for another import.
    guest.selectAll(pending.toSet());
    guest.retainFiles(refreshed);
    await tester.pump();
    expect(guest.files.length, 0);
    await copy.verify(pending);
    // A later selection of the same ID must survive the original read.
    guest.selectAll(pending.toSet());
    guest.retainFiles(refreshed);
    guest.clearAll(fireEvent: false);
    revision = 2;
    guest.selectAll(refreshed);
    await tester.pump();
    expect(guest.files, refreshed);
    await expectLater(copy.verify(pending), throwsStateError);
    await expectLater(current.verify(files), throwsStateError);

    // A missing native row invalidates the selection in either completion order.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('io.ente.photos.platform/local_media'),
      (call) async => [{}, {}],
    );
    for (final lookupFirst in [true, false]) {
      guest.clearAll(fireEvent: false);
      guest.selectAll(pending.toSet());
      if (lookupFirst) await tester.pump();
      guest.retainFiles(refreshed);
      await tester.pump();
      expect(guest.files, isEmpty);
    }
  });

  for (final isLocal in [false, true]) {
    test('${isLocal ? 'Local' : 'Album'} aliases share selection identity', () {
      final selection = SelectedFiles(dedupeByUploadID: true);
      addTearDown(selection.dispose);
      final first = EnteFile()
        ..generatedID = 1
        ..localID = 'photo'
        ..uploadedFileID = isLocal ? null : 10;
      final alias = EnteFile()
        ..generatedID = 2
        ..localID = isLocal ? 'photo' : 'other'
        ..uploadedFileID = 10;

      selection.selectAll({first, alias});
      expect(selection.files, {first});
      expect(selection.isFileSelected(alias), isTrue);
      selection.selectAll({alias});
      selection.retainFiles({alias});
      expect(selection.files, {first});
      selection.toggleSelection(alias);
      expect(selection.files, isEmpty);
      selection.replaceSelection({first, alias});
      expect(selection.files, {first});
      selection.toggleGroupSelection({alias});
      expect(selection.files, isEmpty);
      selection.selectAll({first});
      selection.unSelectAll({alias});
      expect(selection.files, isEmpty);
    });
  }

  test(
    'capture once per group and reject recycled IDs until reselected',
    () async {
      var first = 'old';
      final reads = <List<String>>[];
      final identities = SelectionIdentities(
        read: (ids) async {
          reads.add(ids);
          return {'1': first, '2': 'kept'};
        },
      );
      final selected = SelectedFiles(identities: identities);
      addTearDown(selected.dispose);
      final files = [EnteFile()..localID = '1', EnteFile()..localID = '2'];
      selected.selectAll(files.toSet());
      first = 'replacement';
      selected.replaceSelection(files.toSet());
      expect(reads, [
        ['1', '2'],
      ]);
      expect(await identities.changed(files), {files.first});
      selected.unSelectAll({files.first});
      selected.toggleSelection(files.first);
      expect(reads.last, ['1']);
      expect(await identities.changed(files), isEmpty);
    },
  );

  test('a pending batch cannot overwrite an ID selected again', () async {
    final batch = Completer<Map<String, String>>();
    final identities = SelectionIdentities(
      read: (ids) =>
          ids.length == 2 ? batch.future : Future.value({'1': 'new'}),
    );
    final selection = SelectedFiles(identities: identities);
    addTearDown(selection.dispose);
    final first = EnteFile()..localID = '1';
    selection.selectAll({first, EnteFile()..localID = '2'});
    final original = identities.snapshot(['1', '2']);
    selection.toggleSelection(first);
    selection.toggleSelection(first);
    expect(await identities.snapshot(['1']), {'1': 'new'});
    batch.complete({'1': 'old', '2': 'kept'});
    expect(await original, {'1': 'old', '2': 'kept'});
    expect(await identities.snapshot(['1', '2']), {'1': 'new', '2': 'kept'});
  });

  test(
    'missing identity at selection cannot be filled by a later lookup',
    () async {
      final files = [EnteFile()..localID = '8'];
      var available = false;
      final identities = SelectionIdentities(
        read: (ids) async => {if (available) '8': 'new'},
      )..add(files);
      available = true;
      expect(await identities.snapshot(['8']), {'8': null});
      expect(await identities.changed(files), files.toSet());
    },
  );

  for (final dedupe in [true, false]) {
    test(
      'reload drops edited revisions and their tokens (dedupe: $dedupe)',
      () async {
        final identities = SelectionIdentities(
          read: (ids) async => {for (final id in ids) id: id},
        );
        final selection = SelectedFiles(
          identities: identities,
          dedupeByUploadID: dedupe,
        );
        addTearDown(selection.dispose);
        EnteFile photo(String id, int revision, [int? row]) => EnteFile()
          ..localID = id
          ..generatedID = row
          ..mediaRevision = revision;
        final kept = photo('3', 1, 3);
        selection.selectAll({photo('1', 1, 1), photo('2', 1), kept});
        selection.retainFiles({photo('1', 2, 1), photo('2', 2, 2), kept});
        expect(selection.files, {kept});
        expect(await identities.snapshot(['1', '2', '3']), {
          '1': null,
          '2': null,
          '3': '3',
        });
      },
    );
  }

  test('first import retains the indexed model in selection order', () {
    final selection = SelectedFiles();
    addTearDown(selection.dispose);
    final pending = EnteFile()..localID = 'a';
    final indexed = EnteFile()
      ..localID = 'a'
      ..generatedID = 10;
    final other = EnteFile()..localID = 'b';
    selection.selectAll({pending, other, EnteFile()..localID = 'removed'});
    selection.retainFiles({other, indexed});
    expect(selection.files.toList(), [same(indexed), same(other)]);
    selection.toggleSelection(indexed);
    expect(selection.files, {other});
  });

  test('default selection keeps separate database rows', () {
    final selection = SelectedFiles();
    addTearDown(selection.dispose);
    final first = EnteFile()
      ..generatedID = 1
      ..uploadedFileID = 10;
    final other = EnteFile()
      ..generatedID = 2
      ..uploadedFileID = 10;

    selection.toggleSelection(first);
    selection.toggleSelection(other);
    expect(selection.files, {first, other});
  });

  test(
    'upload IDs take precedence while local and generated aliases match',
    () {
      final selection = SelectedFiles(dedupeByUploadID: true);
      addTearDown(selection.dispose);
      final first = EnteFile()
        ..generatedID = 1
        ..localID = 'photo'
        ..uploadedFileID = 10;
      final second = EnteFile()
        ..generatedID = 1
        ..localID = 'photo'
        ..uploadedFileID = 20;
      final localAlias = EnteFile()..localID = 'photo';
      final generatedAlias = EnteFile()..generatedID = 1;
      final differentUpload = EnteFile()
        ..generatedID = 1
        ..localID = 'photo'
        ..uploadedFileID = 30;

      selection.selectAll({first, second});
      expect(selection.files.toList(), [first, second]);
      expect(selection.isFileSelected(localAlias), isTrue);
      expect(selection.isFileSelected(generatedAlias), isTrue);
      expect(selection.isFileSelected(differentUpload), isFalse);
      selection.toggleSelection(localAlias);
      expect(selection.files, {second});
      expect(selection.isFileSelected(localAlias), isTrue);
      selection.unSelectAll({first});
      expect(selection.files, {second});
      selection.retainFiles({first});
      expect(selection.files, isEmpty);

      selection.selectAll({localAlias});
      expect(selection.isFileSelected(differentUpload), isTrue);
    },
  );

  test('public set edits keep membership current', () {
    final selection = SelectedFiles(dedupeByUploadID: true);
    addTearDown(selection.dispose);
    final first = EnteFile()
      ..generatedID = 1
      ..localID = 'photo'
      ..uploadedFileID = 10;
    final second = EnteFile()
      ..generatedID = 2
      ..uploadedFileID = 10;
    final alias = EnteFile()..uploadedFileID = 10;

    selection.files.addAll({first, second});
    selection.files.remove(first);
    expect(selection.isFileSelected(alias), isTrue);
    selection.files.retainAll({first});
    expect(selection.isFileSelected(alias), isFalse);
    selection.files.add(first);
    expect(selection.files.first, first);
    expect(selection.files.last, first);
    selection.files.removeWhere((file) => file.uploadedFileID == 10);
    expect(selection.isFileSelected(first), isFalse);
    selection.files.add(first);
    selection.files.clear();
    expect(selection.isFileSelected(first), isFalse);
  });
}
