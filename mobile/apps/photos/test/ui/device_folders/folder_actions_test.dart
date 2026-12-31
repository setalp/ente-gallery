import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/ente_theme_data.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/services/device_folders/device_folder_service.dart';
import 'package:photos/ui/components/thumbnail_list_item.dart';
import 'package:photos/ui/device_folders/folder_actions.dart';
import 'package:photos/ui/viewer/file/no_thumbnail_widget.dart';
import 'package:photos/ui/viewer/file_details/albums_item_widget.dart';
import 'package:photos/utils/device_info.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('folder-ui-tests');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const folder = MediaFolder(
    volume: 'external_primary',
    path: 'Pictures/Trips/',
  );
  late List<MethodCall> calls;
  late DeviceFolderService service;
  Map<String, Object> preview(String action) => {
    'token': 'checked-tree',
    'count': 12,
    'nestedFolders': 2,
    'action': action,
    if (action == 'rename')
      'destination': {'volume': folder.volume, 'path': 'Pictures/Holiday/'},
  };
  Map<String, Object> result({bool cancelled = false, bool complete = true}) =>
      {
        'cancelled': cancelled,
        'completed': !cancelled && complete,
        'affectedIDs': cancelled ? [] : ['11'],
        'failed': {},
        'directoryRemoved': !cancelled && complete,
        'message': 'Contents remain',
        'destination': {'volume': folder.volume, 'path': 'Pictures/Holiday/'},
      };
  setUp(() {
    calls = [];
    service = DeviceFolderService(
      client: DeviceFoldersClient(channel: channel),
      onChanged: () async {},
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'localMedia.folderPrepareMutation') {
        return preview(call.arguments['action'] as String);
      }
      if (call.method == 'localMedia.folderMutate') return result();
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Future<void> host(
    WidgetTester tester,
    void Function(BuildContext) open,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => open(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'delete preview includes nested contents and Cancel never mutates',
    (tester) async {
      await host(tester, (context) {
        showDeleteFolder(context, folder, service: service);
      });
      expect(find.byType(BottomSheetComponent), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('12 photos and videos'), findsOneWidget);
      expect(
        find.textContaining('this folder and its subfolders'),
        findsOneWidget,
      );
      expect(find.textContaining('restore'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(calls.map((c) => c.method), ['localMedia.folderPrepareMutation']);
    },
  );
  testWidgets('confirmed deletion uses the exact audited token', (
    tester,
  ) async {
    FolderMutationResult? completed;
    await host(tester, (context) {
      showDeleteFolder(
        context,
        folder,
        service: service,
      ).then((r) => completed = r);
    });
    await tester.tap(find.text('Move to trash'));
    await tester.pumpAndSettle();
    expect(calls.last.arguments, {'token': 'checked-tree'});
    expect(completed!.completed, isTrue);
  });
  testWidgets('Android cancellation returns no completed deletion', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method.endsWith('folderPrepareMutation')
          ? preview('trash')
          : result(cancelled: true),
    );
    FolderMutationResult? completed;
    await host(tester, (context) {
      showDeleteFolder(
        context,
        folder,
        service: service,
      ).then((r) => completed = r);
    });
    await tester.tap(find.text('Move to trash'));
    await tester.pumpAndSettle();
    expect(completed!.cancelled, isTrue);
    expect(completed!.completed, isFalse);
    expect(completed!.affectedIDs, isEmpty);
  });
  testWidgets('rename sends the new name and keeps partial outcomes explicit', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method.endsWith('folderPrepareMutation')
          ? preview('rename')
          : result(complete: false);
    });
    FolderMutationResult? completed;
    await host(tester, (context) {
      showRenameFolder(
        context,
        folder,
        service: service,
      ).then((r) => completed = r);
    });
    expect(find.byType(TextInputComponent), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Holiday');
    await tester.pump();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    expect(calls.first.arguments['name'], 'Holiday');
    expect(calls.first.arguments['path'], folder.path);
    expect(completed!.completed, isFalse);
    expect(completed!.destination!.path, 'Pictures/Holiday/');
  });
  testWidgets('retrying a rename requires confirmation before merging', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method.endsWith('folderPrepareMutation')
          ? {...preview('rename'), 'merge': true}
          : result();
    });
    await host(tester, (context) {
      showRenameFolder(context, folder, service: service);
    });
    await tester.enterText(find.byType(TextField), 'Holiday');
    await tester.pump();
    for (final choice in ['Cancel', 'Merge']) {
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      expect(find.text('Merge with existing'), findsOneWidget);
      expect(calls.last.method, 'localMedia.folderPrepareMutation');
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
    }
    expect(calls.where((c) => c.method.endsWith('folderMutate')), hasLength(1));
  });
  testWidgets('preflight rejection remains visible without any mutation', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      throw PlatformException(
        code: 'unsafe',
        message: 'Folder contains non-media files',
      );
    });
    await host(tester, (context) {
      showRenameFolder(context, folder, service: service);
    });
    expect(find.byType(TextInputComponent), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Holiday');
    await tester.pump();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    expect(find.text('Folder contains non-media files'), findsOneWidget);
    expect(calls, hasLength(1));
    await tester.enterText(find.byType(TextField), 'Holiday 2');
    await tester.pumpAndSettle();
    expect(find.text('Folder contains non-media files'), findsNothing);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
  });
  testWidgets('create hides single storage and requires a name', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return [
        {'id': 'external_primary', 'name': 'Internal storage'},
      ];
    });
    await host(tester, (context) {
      showCreateFolder(context, service: service);
    });
    expect(find.text('Internal storage'), findsNothing);
    final input = tester.widget<TextInputComponent>(
      find.byType(TextInputComponent),
    );
    expect(input.messageType, TextInputComponentMessageType.helper);
    expect(input.isClearable, isTrue);
    await tester.enterText(find.byType(TextField), '  ');
    await tester.pump();
    expect(
      tester.widget<ButtonComponent>(find.byType(ButtonComponent)).isDisabled,
      isTrue,
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(calls.single.method, 'localMedia.folderVolumes');
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
  });
  testWidgets('create folder honors the selected storage volume', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method.endsWith('folderVolumes')) {
        return [
          {'id': 'external_primary', 'name': 'Internal storage'},
          {'id': 'sdcard', 'name': 'SD card'},
        ];
      }
      return {
        'volume': call.arguments['volume'],
        'path': 'Pictures/EnteGallery/Trip/',
      };
    });
    await host(tester, (context) {
      showCreateFolder(context, service: service);
    });
    await tester.tap(find.text('Internal storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SD card').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Trip');
    await tester.pump();
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(calls.last.arguments, {'name': 'Trip', 'volume': 'sdcard'});
  });

  testWidgets('legacy devices never offer folder transfers', (tester) async {
    await host(tester, (context) {
      showModalBottomSheet<void>(
        context: context,
        builder: (_) => AlbumsItemWidget(EnteFile()..localID = '11'),
      );
    });
    expect(find.byTooltip('Move or copy to folder'), findsNothing);
  });

  for (final outcome in ['Move', 'Copy', 'cancelled', 'skipped', 'retained']) {
    testWidgets('viewer removes only moved originals ($outcome)', (
      tester,
    ) async {
      supportsDeviceFolders = true;
      addTearDown(() => supportsDeviceFolders = false);
      final file = EnteFile()..localID = '11';
      EnteFile? moved;
      final copy = outcome == 'Copy';
      var revision = 22;
      const media = MethodChannel('io.ente.photos.platform/local_media');
      addTearDown(() => messenger.setMockMethodCallHandler(media, null));
      messenger.setMockMethodCallHandler(media, (call) async {
        if (call.method == 'localMedia.assetIdentities') {
          expect(call.arguments['revisions'], isTrue);
          return [
            {'11': 'original'},
            {'11': revision},
          ];
        }
        if (call.method == 'localMedia.folderForAsset') {
          return {'volume': folder.volume, 'path': 'DCIM/Camera/'};
        }
        if (call.method == 'localMedia.folderCompletedMoves') return [];
        if (call.method == 'localMedia.folderDestinations') {
          return [
            {'volume': 'sdcard', 'path': folder.path},
          ];
        }
        expect(call.method, 'localMedia.folderTransfer');
        expect(call.arguments['copy'], copy);
        expect(call.arguments['identities'], {'11': 'original:22'});
        return {
          'cancelled': outcome == 'cancelled',
          'transferred': {if (outcome == 'Move' || copy) '11': '22'},
          'skipped': [if (outcome == 'skipped') '11'],
          'failed': {if (outcome == 'retained') '11': 'Original kept'},
          'retainedCopies': {if (outcome == 'retained') '11': '22'},
        };
      });
      await host(tester, (context) async {
        moved = await showModalBottomSheet<EnteFile>(
          context: context,
          builder: (_) => AlbumsItemWidget(file),
        );
      });
      expect(
        find.widgetWithText(FilterChipComponent, 'Camera'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Move or copy to folder'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(copy ? 'Copy' : 'Move'));
      await tester.pumpAndSettle();
      // An edit while picking a destination must not refresh the transfer token.
      revision++;
      await tester.tap(find.text('Trips'));
      if (outcome == 'retained') {
        // The picker keeps its progress indicator running behind the notice.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.textContaining('Original kept'), findsOneWidget);
        await tester.tap(find.text('OK'));
      }
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheetComponent), findsNothing);
      expect(moved, outcome == 'Move' ? same(file) : isNull);
      expect(
        find.byType(AlbumsItemWidget),
        outcome == 'Move' ? findsNothing : findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  }

  testWidgets(
    'unsupported destination is explained and cannot start a transfer',
    (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'localMedia.folderDestinations') {
          expect(call.arguments['localIDs'], ['11']);
          return [
            {
              'volume': 'external_primary',
              'path': 'Movies/',
              'transferProblem': 'Movies supports videos only.',
            },
            {'volume': 'external_primary', 'path': 'Download/'},
          ];
        }
        if (call.method == 'localMedia.folderTransfer') {
          expect(call.arguments['path'], 'Download/');
          expect(call.arguments['identities'], {'11': 'original'});
          return {
            'cancelled': true,
            'transferred': {},
            'failed': {},
            'skipped': [],
          };
        }
        fail('Unexpected ${call.method}');
      });
      final files = [EnteFile()..localID = '11'];
      final identities = SelectionIdentities(
        read: (_) async => {'11': 'original'},
      )..add(files);
      await host(tester, (context) {
        showFolderPicker(
          context,
          files,
          copy: true,
          service: service,
          identities: identities,
        );
      });
      expect(
        find.textContaining('Movies supports videos only.'),
        findsOneWidget,
      );
      expect(find.byType(NoThumbnailWidget), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), 'mOvI');
      await tester.pumpAndSettle();
      expect(find.text('Download'), findsNothing);
      final disabled = tester.widget<ThumbnailListItem>(
        find.widgetWithText(ThumbnailListItem, 'Movies'),
      );
      expect(disabled.onTap, isNull);
      await tester.tap(find.text('Movies'));
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));
      await tester.enterText(find.byType(TextField), 'Down');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(calls.map((c) => c.method), [
        'localMedia.folderDestinations',
        'localMedia.folderTransfer',
      ]);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'denied original access stays visible without retrying a redacted copy',
    (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'localMedia.folderDestinations') {
          return [
            {'volume': folder.volume, 'path': folder.path},
          ];
        }
        throw PlatformException(
          code: 'local_media_original_access',
          message: 'Allow photo location access. No files were changed.',
        );
      });
      await host(tester, (context) {
        showFolderPicker(
          context,
          [EnteFile()..localID = '11'],
          copy: true,
          service: service,
        );
      });
      await tester.tap(find.text('Trips'));
      await tester.pumpAndSettle();
      expect(
        find.text('Allow photo location access. No files were changed.'),
        findsOneWidget,
      );
      expect(
        calls.where((c) => c.method == 'localMedia.folderTransfer'),
        hasLength(1),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
