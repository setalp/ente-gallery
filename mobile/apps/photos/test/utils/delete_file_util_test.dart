import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_easyloading/flutter_easyloading.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/ente_theme_data.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/utils/delete_file_util.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    ServiceLocator.instance.init(prefs);
  });

  group('local gallery deletion', () {
    testWidgets(
      'local gallery mode deletes device files using Android confirmation instead of a cloud sheet',
      (tester) async {
        final file = _file(generatedID: 10, localID: 'local-10');
        final selectedFiles = SelectedFiles()..selectAll({file});
        var deviceDeleteCalls = 0;
        List<EnteFile>? deviceDeleteFiles;

        await _pumpDeleteSheet(
          tester,
          selectedFiles: selectedFiles,
          deleteOnDeviceOnlyOverride: (context, files) async {
            deviceDeleteCalls++;
            deviceDeleteFiles = List.of(files);
            return files;
          },
        );

        expect(find.byType(BottomSheetComponent), findsNothing);
        expect(deviceDeleteCalls, 1);
        expect(deviceDeleteFiles, [file]);
        expect(selectedFiles.files, isEmpty);
      },
    );

    testWidgets('a recycled ID cancels deletion before the device prompt', (
      tester,
    ) async {
      var token = 'original';
      final selected = SelectedFiles(
        identities: SelectionIdentities(read: (_) async => {'1': token}),
      )..selectAll({_file(generatedID: 1, localID: '1')});
      token = 'replacement';
      var calls = 0;
      await _pumpDeleteSheet(
        tester,
        selectedFiles: selected,
        deleteOnDeviceOnlyOverride: (_, files) async {
          calls++;
          return files;
        },
      );
      expect(calls, 0);
      expect(selected.files, hasLength(1));
      await _settleToast(tester);
    });

    testWidgets('partial deletion keeps the remaining files selected', (
      tester,
    ) async {
      final removed = _file(generatedID: 1, localID: '1');
      final retained = _file(generatedID: 2, localID: '2');
      final selected = SelectedFiles()..selectAll({removed, retained});
      await _pumpDeleteSheet(
        tester,
        selectedFiles: selected,
        deleteOnDeviceOnlyOverride: (_, _) async => [removed],
      );
      expect(selected.files, {retained});
    });

    testWidgets(
      'local gallery mode with no device files keeps the legacy no-sheet behavior',
      (tester) async {
        final file = _file(generatedID: 11, uploadedID: 21);
        final selectedFiles = SelectedFiles()..selectAll({file});
        var deviceDeleteCalls = 0;

        await _pumpDeleteSheet(
          tester,
          selectedFiles: selectedFiles,
          deleteOnDeviceOnlyOverride: (context, files) async {
            deviceDeleteCalls++;
            return files;
          },
        );

        expect(find.byType(BottomSheetComponent), findsNothing);
        expect(deviceDeleteCalls, 0);
        expect(selectedFiles.files, contains(file));

        await _settleToast(tester);
      },
    );
  });
}

Future<void> _pumpDeleteSheet(
  WidgetTester tester, {
  required SelectedFiles selectedFiles,
  required Future<List<EnteFile>> Function(
    BuildContext context,
    List<EnteFile> files,
  )
  deleteOnDeviceOnlyOverride,
}) async {
  await tester.pumpWidget(
    _TestApp(
      onOpen: (context) async {
        await showDeleteSheet(
          context,
          selectedFiles.files,
          identities: selectedFiles.identities,
          onDeleted: selectedFiles.unSelectAll,
          deleteOnDeviceOnly: deleteOnDeviceOnlyOverride,
        );
      },
    ),
  );

  await tester.tap(find.text('Open delete sheet'));
  await tester.pumpAndSettle();
}

EnteFile _file({
  required int generatedID,
  int? uploadedID,
  int ownerID = 1,
  String? localID,
  FileType fileType = FileType.image,
}) {
  return EnteFile()
    ..generatedID = generatedID
    ..uploadedFileID = uploadedID
    ..ownerID = ownerID
    ..collectionID = uploadedID == null ? null : 100
    ..localID = localID
    ..fileType = fileType;
}

Future<void> _settleToast(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle();
}

class _TestApp extends StatelessWidget {
  const _TestApp({required this.onOpen});

  final Future<void> Function(BuildContext context) onOpen;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: darkThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      builder: EasyLoading.init(),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () async {
                await onOpen(context);
              },
              child: const Text('Open delete sheet'),
            );
          },
        ),
      ),
    );
  }
}
