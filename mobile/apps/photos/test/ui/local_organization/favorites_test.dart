import 'dart:async';
import 'dart:io';

import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/local_organization_db.dart';
import 'package:photos/ente_theme_data.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/models/gallery_type.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/local_organization/local_organization_service.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:photos/ui/components/bottom_action_bar/selection_action_sheet.dart';
import 'package:photos/ui/viewer/actions/file_selection_actions_widget.dart';
import 'package:photos/ui/viewer/file_details/favorite_widget.dart';
import 'package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> settleDatabase(
  WidgetTester tester,
  bool Function() complete,
) async {
  // Pump until the worker-isolate transaction and its UI update complete, rather
  // than assuming disk IO finishes within a fixed number of milliseconds.
  for (var i = 0; i < 250 && !complete(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  await tester.pumpAndSettle();
  expect(
    complete(),
    isTrue,
    reason: 'Timed out waiting for the favorite update',
  );
}

void main() {
  late Directory directory;
  late LocalOrganizationDB db;
  late LocalOrganizationService store;
  final a = EnteFile()
    ..localID = '1'
    ..fileType = FileType.image;
  final b = EnteFile()
    ..localID = '2'
    ..fileType = FileType.image;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.localSettings = LocalSettings(
      await SharedPreferences.getInstance(),
    );
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('local_album_ui_');
    db = LocalOrganizationDB(path: '${directory.path}/organization.db');
    store = LocalOrganizationService(
      db: db,
      resolveIdentities: (ids) async => {
        for (final id in ids) id: 'generation:$id',
      },
    );
    await store.init(observeMedia: false);
  });
  tearDown(() async {
    store.dispose();
    await db.close();
    await directory.delete(recursive: true);
  });

  Widget app(Widget child) => MaterialApp(
    theme: lightThemeData,
    localizationsDelegates: StringsLocalizations.localizationsDelegates,
    supportedLocales: StringsLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );

  testWidgets('star works with local IDs and resets when swiping between files', (
    tester,
  ) async {
    await tester.pumpWidget(app(FavoriteWidget(a, store: store)));
    await settleDatabase(
      tester,
      () => find.bySemanticsLabel('Favorite').evaluate().isNotEmpty,
    );
    await tester.tap(find.byType(FavoriteWidget));
    await settleDatabase(tester, () => store.isFavorite(a));
    await tester.pumpAndSettle();
    expect(store.isFavorite(a), isTrue);
    // Both uploaded IDs are null: a cloud-ID comparison would retain a's state.
    await tester.pumpWidget(app(FavoriteWidget(b, store: store)));
    await settleDatabase(
      tester,
      () => find.bySemanticsLabel('Favorite').evaluate().isNotEmpty,
    );
    expect(find.bySemanticsLabel('Favorite'), findsOneWidget);
    await tester.tap(find.byType(FavoriteWidget));
    await settleDatabase(tester, () => store.isFavorite(b));
    await tester.pumpAndSettle();
    expect(store.isFavorite(a), isTrue);
    expect(store.isFavorite(b), isTrue);
    await tester.pumpWidget(app(const SizedBox.shrink()));
  });

  Future<SelectionActionSheet> pumpSelection(
    WidgetTester tester,
    SelectedFiles selected,
  ) async {
    selected.selectAll({a, b});
    await tester.pumpWidget(
      app(
        GalleryBoundariesProvider(
          child: FileSelectionActionsWidget(
            GalleryType.homepage,
            selected,
            store: store,
            selectionControls: const SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.widget<SelectionActionSheet>(
      find.byType(SelectionActionSheet),
    );
  }

  testWidgets(
    'Guest View cancels if a photo is deselected during verification',
    (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/local_auth'),
        (_) async => true,
      );
      final gate = Completer<void>();
      var reads = 0;
      final selected = SelectedFiles(
        identities: SelectionIdentities(
          read: (ids) async {
            if (++reads == 2) await gate.future;
            return {for (final id in ids) id: id};
          },
        ),
      );
      final sheet = await pumpSelection(tester, selected);
      sheet.actions
          .singleWhere(
            (action) => action.hugeIcon == HugeIcons.strokeRoundedIncognito,
          )
          .onTap!();
      await tester.idle();
      expect(reads, 2);
      selected.toggleSelection(a);
      gate.complete();
      await tester.idle();
      expect(localSettings.isOnGuestView(), isFalse);
      expect(selected.files, {b});
      await tester.pumpWidget(const SizedBox.shrink());
      selected.dispose();
    },
  );

  testWidgets(
    'bulk favorite works before any account services are initialized',
    (tester) async {
      final selected = SelectedFiles();
      final sheet = await pumpSelection(tester, selected);
      expect(sheet.actions.first.hugeIcon, HugeIcons.strokeRoundedStar);
      expect(
        sheet.actions.map((action) => action.labelText),
        contains('Add person'),
      );
      await tester.tap(find.text('Favorite').first);
      await settleDatabase(
        tester,
        () => store.favoriteIDs.length == 2 && selected.files.isEmpty,
      );
      expect(store.favoriteIDs, {'1', '2'});
      expect(selected.files, isEmpty);
      await tester.pumpWidget(app(const SizedBox.shrink()));
      selected.dispose();
    },
  );
}
