import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/models/settings_search_item.dart";
import "package:flutter/material.dart";
import "package:photos/ui/settings/about/about_us_page.dart";
import "package:photos/ui/settings/appearance/appearance_settings_page.dart";
import "package:photos/ui/settings/gallery_downloads_screen.dart";
import "package:photos/ui/settings/gallery_settings_screen.dart";
import "package:photos/ui/settings/memories_settings_screen.dart";
import "package:photos/ui/settings/ml/machine_learning_settings_page.dart";
import "package:photos/ui/settings/notification_settings_screen.dart";
import "package:photos/ui/settings/security/security_settings_page.dart";
import "package:photos/ui/settings/support/help_support_page.dart";
import "package:photos/ui/settings/widget_settings_screen.dart";

// The search registry is also a navigation surface. Keep it independent of
// account state so old credentials cannot reveal removed cloud settings.
class SettingsSearchRegistry {
  static List<SettingsSearchItem> getSearchableItems(BuildContext context) {
    final l10n = context.strings;
    return [
      SettingsSearchItem(
        title: l10n.galleryOptionalDownloads,
        sectionPath: l10n.galleryOptionalDownloads,
        icon: HugeIcons.strokeRoundedDownload01,
        routeBuilder: (_) => const GalleryDownloadsScreen(),
        keywords: ["offline", "downloads", "place names", "music"],
      ),
      SettingsSearchItem(
        title: l10n.security,
        sectionPath: l10n.security,
        icon: HugeIcons.strokeRoundedSecurityCheck,
        routeBuilder: (_) => const SecuritySettingsPage(),
        keywords: ["lock", "pin", "biometric", "fingerprint"],
      ),
      SettingsSearchItem(
        title: l10n.appLock,
        subtitle: l10n.security,
        sectionPath: l10n.security,
        icon: HugeIcons.strokeRoundedSquareLock02,
        routeBuilder: (_) => const SecuritySettingsPage(),
        isSubPage: true,
        keywords: ["lock", "password", "pin", "face id", "fingerprint"],
      ),
      SettingsSearchItem(
        title: l10n.appearance,
        sectionPath: l10n.appearance,
        icon: HugeIcons.strokeRoundedPaintBoard,
        routeBuilder: (_) => const AppearanceSettingsPage(),
        keywords: ["theme", "dark mode", "light mode", "app icon"],
      ),
      SettingsSearchItem(
        title: l10n.theme,
        subtitle: l10n.appearance,
        sectionPath: l10n.appearance,
        icon: HugeIcons.strokeRoundedMoon02,
        routeBuilder: (_) => const AppearanceSettingsPage(),
        isSubPage: true,
        keywords: ["theme", "dark mode", "light mode", "system"],
      ),
      SettingsSearchItem(
        title: l10n.appIcon,
        subtitle: l10n.appearance,
        sectionPath: l10n.appearance,
        icon: HugeIcons.strokeRoundedImage02,
        routeBuilder: (_) => const AppearanceSettingsPage(),
        isSubPage: true,
        keywords: ["icon", "app icon"],
      ),
      SettingsSearchItem(
        title: l10n.language,
        subtitle: l10n.appearance,
        sectionPath: l10n.appearance,
        icon: HugeIcons.strokeRoundedTranslation,
        routeBuilder: (_) => const AppearanceSettingsPage(),
        isSubPage: true,
        keywords: ["language", "locale", "translation"],
      ),
      SettingsSearchItem(
        title: l10n.gallery,
        subtitle: l10n.appearance,
        sectionPath: l10n.appearance,
        icon: HugeIcons.strokeRoundedDashboardSquare02,
        routeBuilder: (_) => const GallerySettingsScreen(),
        isSubPage: true,
        keywords: ["grid size", "group by", "layout", "justified"],
      ),
      SettingsSearchItem(
        title: l10n.layout,
        subtitle: l10n.gallery,
        sectionPath: l10n.gallery,
        icon: HugeIcons.strokeRoundedDashboardSquare02,
        routeBuilder: (_) => const GallerySettingsScreen(),
        isSubPage: true,
        keywords: ["layout", "grid", "justified"],
      ),
      SettingsSearchItem(
        title: l10n.photosPerRow,
        subtitle: l10n.gallery,
        sectionPath: l10n.gallery,
        icon: HugeIcons.strokeRoundedDashboardSquare02,
        routeBuilder: (_) => const GallerySettingsScreen(),
        isSubPage: true,
        keywords: ["grid", "size", "columns", "thumbnail"],
      ),
      SettingsSearchItem(
        title: l10n.groupBy,
        subtitle: l10n.gallery,
        sectionPath: l10n.gallery,
        icon: HugeIcons.strokeRoundedDashboardSquare02,
        routeBuilder: (_) => const GallerySettingsScreen(),
        isSubPage: true,
        keywords: ["group", "day", "month", "year"],
      ),
      SettingsSearchItem(
        title: l10n.machineLearning,
        sectionPath: l10n.machineLearning,
        icon: HugeIcons.strokeRoundedMagicWand01,
        routeBuilder: (_) => const MachineLearningSettingsPage(),
        keywords: [
          "ml",
          "ai",
          "faces",
          "people",
          "magic search",
          "similar images",
          "duplicates",
          "models",
        ],
      ),
      SettingsSearchItem(
        title: l10n.localIndexing,
        subtitle: l10n.machineLearning,
        sectionPath: l10n.machineLearning,
        icon: HugeIcons.strokeRoundedDatabase01,
        routeBuilder: (_) => const MachineLearningSettingsPage(),
        isSubPage: true,
        keywords: ["indexing", "local", "on-device"],
      ),
      SettingsSearchItem(
        title: l10n.memories,
        sectionPath: l10n.memories,
        icon: HugeIcons.strokeRoundedSparkles,
        routeBuilder: (_) => const MemoriesSettingsScreen(),
        keywords: ["flashback", "reminder", "highlights"],
      ),
      SettingsSearchItem(
        title: l10n.showMemories,
        subtitle: l10n.memories,
        sectionPath: l10n.memories,
        icon: HugeIcons.strokeRoundedSparkles,
        routeBuilder: (_) => const MemoriesSettingsScreen(),
        isSubPage: true,
        keywords: ["show", "memories", "highlights"],
      ),
      SettingsSearchItem(
        title: l10n.notifications,
        sectionPath: l10n.notifications,
        icon: HugeIcons.strokeRoundedNotification01,
        routeBuilder: (_) => const NotificationSettingsScreen(),
        keywords: ["alerts", "reminders"],
      ),
      SettingsSearchItem(
        title: l10n.onThisDayMemories,
        subtitle: l10n.notifications,
        sectionPath: l10n.notifications,
        icon: HugeIcons.strokeRoundedNotification01,
        routeBuilder: (_) => const NotificationSettingsScreen(),
        isSubPage: true,
        keywords: ["on this day", "memories", "reminders"],
      ),
      SettingsSearchItem(
        title: l10n.widgets,
        sectionPath: l10n.widgets,
        icon: HugeIcons.strokeRoundedAlignBoxBottomRight,
        routeBuilder: (_) => const WidgetSettingsScreen(),
        keywords: ["home screen", "homescreen", "memories"],
      ),
      SettingsSearchItem(
        title: l10n.helpAndSupport,
        sectionPath: l10n.helpAndSupport,
        icon: HugeIcons.strokeRoundedHelpCircle,
        routeBuilder: (_) => const HelpSupportPage(),
        keywords: ["help", "support", "logs"],
      ),
      SettingsSearchItem(
        title: l10n.reportAnIssue,
        subtitle: l10n.helpAndSupport,
        sectionPath: l10n.helpAndSupport,
        icon: HugeIcons.strokeRoundedBug01,
        routeBuilder: (_) => const HelpSupportPage(),
        isSubPage: true,
        keywords: ["bug", "issue", "crash"],
      ),
      SettingsSearchItem(
        title: l10n.viewLogs,
        subtitle: l10n.helpAndSupport,
        sectionPath: l10n.helpAndSupport,
        icon: HugeIcons.strokeRoundedNote01,
        routeBuilder: (_) => const HelpSupportPage(),
        isSubPage: true,
        keywords: ["logs", "diagnostics"],
      ),
      SettingsSearchItem(
        title: l10n.exportLogs,
        subtitle: l10n.helpAndSupport,
        sectionPath: l10n.helpAndSupport,
        icon: HugeIcons.strokeRoundedDownload04,
        routeBuilder: (_) => const HelpSupportPage(),
        isSubPage: true,
        keywords: ["logs", "export", "diagnostics"],
      ),
      SettingsSearchItem(
        title: l10n.about,
        sectionPath: l10n.about,
        icon: HugeIcons.strokeRoundedInformationCircle,
        routeBuilder: (_) => const AboutUsPage(),
        keywords: ["license", "attribution", "source"],
      ),
      SettingsSearchItem(
        title: l10n.weAreOpenSource,
        subtitle: l10n.about,
        sectionPath: l10n.about,
        icon: HugeIcons.strokeRoundedGithub,
        routeBuilder: (_) => const AboutUsPage(),
        isSubPage: true,
        keywords: ["open source", "github", "code"],
      ),
    ];
  }

  static List<SettingsSearchSuggestion> getSuggestions(BuildContext context) {
    final l10n = context.strings;
    return [
      SettingsSearchSuggestion(
        title: l10n.gallery,
        routeBuilder: (_) => const GallerySettingsScreen(),
      ),
      SettingsSearchSuggestion(
        title: l10n.appLock,
        routeBuilder: (_) => const SecuritySettingsPage(),
      ),
      SettingsSearchSuggestion(
        title: l10n.machineLearning,
        routeBuilder: (_) => const MachineLearningSettingsPage(),
      ),
    ];
  }
}
