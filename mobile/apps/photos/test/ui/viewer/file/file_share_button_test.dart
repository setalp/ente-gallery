import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/service_locator.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/sharing/share_options_sheet.dart";
import "package:photos/ui/viewer/file/file_share_button.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  testWidgets("ignores repeated taps while sharing", (tester) async {
    final pending = Completer<void>();
    var filesSent = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: Scaffold(
          body: FileShareButton(
            onSendFile: ({required forceOptions}) {
              filesSent++;
              return pending.future;
            },
          ),
        ),
      ),
    );
    final share = find.byType(FileShareButton);
    await tester.tap(share);
    await tester.tap(share);
    expect(filesSent, 1);
    pending.complete();
    await tester.pumpAndSettle();
    await tester.tap(share);
    expect(filesSent, 2);
  });

  testWidgets("choosing a default is optional and long press can clear it", (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.localSettings = LocalSettings(
      await SharedPreferences.getInstance(),
    );
    final choices = <ShareMode>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: ComponentTheme.darkTheme(),
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => FileShareButton(
              onSendFile: ({required forceOptions}) async {
                final mode = await chooseShareMode(
                  context,
                  itemCount: 2,
                  forceOptions: forceOptions,
                );
                if (mode != null) choices.add(mode);
              },
            ),
          ),
        ),
      ),
    );
    final share = find.byType(FileShareButton);
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(find.text("Share 2 items"), findsOneWidget);
    expect(
      tester.widget<CheckboxComponent>(find.byType(CheckboxComponent)).selected,
      isFalse,
    );
    await tester.tap(find.byTooltip("Close"));
    await tester.pumpAndSettle();
    expect(choices, isEmpty);
    await tester.tap(share);
    await tester.pumpAndSettle();
    await tester.tap(find.text("Use this every time"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Without metadata"));
    await tester.pumpAndSettle();
    expect(localSettings.getShareModeDefault(), ShareMode.withoutMetadata);
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(choices, [ShareMode.withoutMetadata, ShareMode.withoutMetadata]);
    await tester.longPress(share);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxComponent));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Original"));
    await tester.pumpAndSettle();
    expect(choices.last, ShareMode.original);
    expect(localSettings.getShareModeDefault(), isNull);
  });
}
