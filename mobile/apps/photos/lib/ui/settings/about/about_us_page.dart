import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/core/constants.dart";
import "package:url_launcher/url_launcher_string.dart";

class AboutUsPage extends StatelessWidget {
  const AboutUsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final colors = context.componentColors;
    return SettingsPageScaffold(
      title: strings.about,
      children: [
        Text(
          strings.galleryAppName,
          style: TextStyles.h2.copyWith(color: colors.textBase),
        ),
        const SizedBox(height: Spacing.xs),
        Text(
          strings.galleryAttribution,
          style: TextStyles.mini.copyWith(color: colors.textLight),
        ),
        const SizedBox(height: Spacing.xl),
        SettingsItem(
          title: strings.weAreOpenSource,
          icon: HugeIcons.strokeRoundedGithub,
          onTap: () => launchUrlString(
            galleryProjectUrl,
            mode: LaunchMode.externalApplication,
          ),
        ),
        const SizedBox(height: Spacing.sm),
        SettingsItem(
          title: strings.entePhotos,
          icon: HugeIcons.strokeRoundedGithub,
          onTap: () => launchUrlString(
            "https://github.com/ente/ente",
            mode: LaunchMode.externalApplication,
          ),
        ),
        const SizedBox(height: Spacing.sm),
        SettingsItem(
          title: MaterialLocalizations.of(context).licensesPageTitle,
          icon: HugeIcons.strokeRoundedFile01,
          onTap: () => showLicensePage(
            context: context,
            applicationName: strings.galleryAppName,
            applicationLegalese: strings.galleryLegalese,
          ),
        ),
      ],
    );
  }
}
