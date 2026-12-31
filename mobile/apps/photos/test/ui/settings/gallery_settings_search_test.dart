import "package:photos/ui/settings/gallery_downloads_screen.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/ui/settings/about/about_us_page.dart";
import "package:photos/ui/settings/appearance/appearance_settings_page.dart";
import "package:photos/ui/settings/gallery_settings_screen.dart";
import "package:photos/ui/settings/memories_settings_screen.dart";
import "package:photos/ui/settings/ml/machine_learning_settings_page.dart";
import "package:photos/ui/settings/notification_settings_screen.dart";
import "package:photos/ui/settings/search/settings_search_registry.dart";
import "package:photos/ui/settings/security/security_settings_page.dart";
import "package:photos/ui/settings/support/help_support_page.dart";
import "package:photos/ui/settings/widget_settings_screen.dart";

void main() {
  testWidgets(
    "settings search works before account services and only routes locally",
    (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Builder(
            builder: (value) {
              context = value;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final items = SettingsSearchRegistry.getSearchableItems(context);
      final suggestions = SettingsSearchRegistry.getSuggestions(context);
      final allowedPages = <Type>{
        GalleryDownloadsScreen,
        SecuritySettingsPage,
        AppearanceSettingsPage,
        GallerySettingsScreen,
        MachineLearningSettingsPage,
        MemoriesSettingsScreen,
        NotificationSettingsScreen,
        WidgetSettingsScreen,
        HelpSupportPage,
        AboutUsPage,
      };
      for (final item in items) {
        expect(
          allowedPages,
          contains(item.routeBuilder!(context).runtimeType),
          reason: item.title,
        );
      }
      for (final item in suggestions) {
        expect(
          allowedPages,
          contains(item.routeBuilder!(context).runtimeType),
          reason: item.title,
        );
      }
      expect(
        items.map((item) => item.title),
        containsAll([
          context.strings.appLock,
          context.strings.machineLearning,
          context.strings.onThisDayMemories,
        ]),
      );
    },
  );
}
