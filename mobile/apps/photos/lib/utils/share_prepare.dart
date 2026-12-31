import "dart:async";
import "dart:convert";
import "dart:io";

import "package:ente_components/ente_components.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:path/path.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/download/file.dart";
import "package:photos/services/ffmpeg_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/api/share_api.dart" as share_api;
import "package:photos/ui/sharing/share_prepare_dialog.dart";

final _logger = Logger("SharePrepare");

Future<List<String>> videoMetadataViolationsForFile(String path) async {
  final probed = await FfmpegService.instance.probeRaw(path);
  return share_api.videoMetadataViolations(probeJson: jsonEncode(probed));
}

Future<List<String>> videoStripFfmpegCommand({
  required String inputPath,
  required String outputPath,
}) => share_api.videoStripFfmpegArgs(
  inputPath: inputPath,
  outputPath: outputPath,
);

Future<Map<EnteFile, String>?> prepareShareFiles(
  BuildContext context,
  List<EnteFile> files, {
  required ShareMode mode,
  required Directory? batchDir,
}) async {
  final navigator = Navigator.of(context);
  var cancelled = false;
  FfmpegJob? activeJob;
  DialogRoute<void>? route;
  final progress = ValueNotifier(
    SharePrepareProgress(removingMetadata: false, done: 0, total: files.length),
  );
  void cancel() {
    cancelled = true;
    activeJob?.cancel().ignore();
    if (navigator.mounted && (route?.isActive ?? false)) {
      navigator.removeRoute(route!);
    }
  }

  final timer = Timer(const Duration(milliseconds: 150), () {
    if (!context.mounted || !navigator.mounted) return;
    route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: context.componentColors.specialScrim,
      builder: (_) =>
          SharePrepareDialog(progressListenable: progress, onCancel: cancel),
    );
    unawaited(navigator.push(route!));
  });

  final paths = Map<EnteFile, String>.identity();
  final originalNames = <String>{};
  var photoIndex = 0;
  var videoIndex = 0;
  try {
    for (var i = 0; i < files.length; i++) {
      if (cancelled || !context.mounted) return null;
      final file = files[i];
      void update({bool removingMetadata = false, double? fraction}) {
        if (cancelled) return;
        progress.value = SharePrepareProgress(
          removingMetadata: removingMetadata,
          done: i,
          total: files.length,
          progress: files.length == 1
              ? fraction
              : (i + (fraction ?? 0)) / files.length,
        );
      }

      update();
      File? unverifiedVideo;
      try {
        if (file.localID?.isNotEmpty != true) continue;
        final original = await getFile(file, isOrigin: true);
        if (cancelled || !context.mounted) return null;
        if (original == null || !await original.exists()) continue;
        if (mode == ShareMode.original) {
          // Android's share_plus cache overwrites files with the same basename.
          var name = basename(original.path);
          if (batchDir != null && !originalNames.add(name)) {
            final stem = basenameWithoutExtension(name);
            final ext = extension(name);
            var suffix = 2;
            do {
              name = "$stem (${suffix++})$ext";
            } while (!originalNames.add(name));
            paths[file] = (await original.copy(join(batchDir.path, name))).path;
          } else {
            paths[file] = original.path;
          }
          continue;
        }

        update(removingMetadata: true);
        switch (file.fileType) {
          case FileType.image || FileType.livePhoto:
            final output = await share_api.preparePhotoWithoutMetadata(
              inputPath: original.path,
              outputDir: batchDir!.path,
              stem: "Photo ${++photoIndex}",
            );
            paths[file] = output;
          case FileType.video:
            final ext = await share_api.detectVideoContainerExtension(
              inputPath: original.path,
              title: file.title,
            );
            if (ext == null || cancelled) continue;
            final output = join(batchDir!.path, "Video ${++videoIndex}$ext");
            final command = await videoStripFfmpegCommand(
              inputPath: original.path,
              outputPath: output,
            );
            if (cancelled) return null;
            unverifiedVideo = File(output);
            final duration = file.duration ?? 0;
            final job = FfmpegService.instance.start(
              command,
              onProgress: duration <= 0
                  ? null
                  : (time) => update(
                      removingMetadata: true,
                      fraction:
                          (time.inMicroseconds /
                                  (duration * Duration.microsecondsPerSecond))
                              .clamp(0.0, 1.0),
                    ),
            );
            activeJob = job;
            final result = await job.completed;
            if (cancelled) return null;
            if (!result.isSuccess || await unverifiedVideo.length() == 0) {
              continue;
            }
            if ((await videoMetadataViolationsForFile(output)).isEmpty) {
              paths[file] = output;
              unverifiedVideo = null;
            }
          case FileType.other:
            continue;
        }
      } catch (error, stack) {
        if (!cancelled) {
          _logger.warning("Failed to prepare item $i", error, stack);
        }
      } finally {
        activeJob = null;
        unverifiedVideo?.delete().ignore();
      }
    }
  } finally {
    timer.cancel();
    if (navigator.mounted && (route?.isActive ?? false)) {
      navigator.removeRoute(route!);
    }
    await route?.completed;
    progress.dispose();
  }
  return cancelled ? null : paths;
}
