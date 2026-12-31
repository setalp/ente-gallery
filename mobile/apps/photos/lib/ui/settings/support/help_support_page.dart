import "dart:io";

import "package:archive/archive_io.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/pages/log_file_viewer.dart";
import "package:file_saver/file_saver.dart";
import "package:flutter/material.dart";
import "package:intl/intl.dart";
import "package:logging/logging.dart";
import "package:path_provider/path_provider.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/error-reporting/super_logging.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/utils/dialog_util.dart" show createProgressDialog;
import "package:share_plus/share_plus.dart";
import "package:url_launcher/url_launcher_string.dart";

class HelpSupportPage extends StatelessWidget {
  static final _logger = Logger("HelpSupportPage");

  const HelpSupportPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    return SettingsPageScaffold(
      title: l10n.helpAndSupport,
      children: [
        SettingsItem(
          title: l10n.reportAnIssue,
          icon: HugeIcons.strokeRoundedBug01,
          onTap: () => launchUrlString(
            "$galleryProjectUrl/issues",
            mode: LaunchMode.externalApplication,
          ),
        ),
        const SizedBox(height: 8),
        SettingsItem(
          title: l10n.viewLogs,
          icon: HugeIcons.strokeRoundedNote01,
          onTap: () => _viewLogs(context),
        ),
        SettingsLink(label: l10n.exportLogs, onTap: () => _exportLogs(context)),
      ],
    );
  }

  Future<void> _viewLogs(BuildContext context) async {
    final logFile = SuperLogging.logFile;
    if (logFile == null) {
      showShortToast(context, context.strings.somethingWentWrong);
      return;
    }
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (context) => LogFileViewer(logFile)));
  }

  Future<void> _exportLogs(BuildContext context) async {
    try {
      final dialog = createProgressDialog(
        context,
        context.strings.preparingLogs,
      );
      await dialog.show();
      late final String zipFilePath;
      try {
        final logsPath = (await getApplicationSupportDirectory()).path;
        final temp = await getTemporaryDirectory();
        zipFilePath =
            "${temp.path}/logs-${DateTime.now().microsecondsSinceEpoch}.zip";
        await ZipFileEncoder().zipDirectory(
          Directory("$logsPath/logs"),
          filename: zipFilePath,
          followLinks: false,
        );
      } finally {
        await dialog.hide();
      }
      if (!context.mounted) return;

      final Size size = MediaQuery.of(context).size;
      if (Platform.isAndroid) {
        final DateTime now = DateTime.now().toUtc();
        final String shortMonthName = DateFormat('MMM').format(now);
        final String logFileName =
            'ente-logs-${now.year}-$shortMonthName-${now.day}-${now.hour}-${now.minute}';
        await FileSaver.instance.saveAs(
          name: logFileName,
          filePath: zipFilePath,
          mimeType: MimeType.zip,
          fileExtension: 'zip',
        );
      } else {
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(zipFilePath, mimeType: 'application/zip')],
            sharePositionOrigin: Rect.fromLTWH(
              0,
              0,
              size.width,
              size.height / 2,
            ),
          ),
        );
      }
    } catch (e, s) {
      _logger.severe("Failed to export logs", e, s);
      if (context.mounted) {
        showShortToast(context, context.strings.somethingWentWrong);
      }
    }
  }
}
