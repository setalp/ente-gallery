import "package:ente_components/ente_components.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/ui/settings/widgets/memories_widget_settings.dart";

class WidgetSettingsScreen extends StatelessWidget {
  const WidgetSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsPageScaffold(
      title: context.strings.widgets,
      children: [
        SettingsItem(
          title: context.strings.memories,
          svgIconPath: "assets/icons/memories-widget-icon.svg",
          showOnlyLoadingState: true,
          onTap: () => routeToPage(context, const MemoriesWidgetSettings()),
        ),
      ],
    );
  }
}
