import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:logging/logging.dart';
import 'package:native_video_editor/native_video_editor.dart';
import 'package:path/path.dart' as path_helper;
import 'package:photos/core/configuration.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/ui/tools/editor/native_video_export_service.dart';
import 'package:photos/ui/tools/editor/video_crop_util.dart';
import 'package:photos/ui/tools/editor/video_editor/crop_value.dart';
import 'package:photos/ui/tools/editor/video_editor/video_editor_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

class TrimConfig {
  final String label;
  final Duration? duration;
  final Duration startOffset;

  const TrimConfig({
    required this.label,
    this.duration,
    this.startOffset = Duration.zero,
  });

  bool get shouldTrim => duration != null;

  @override
  String toString() => label;
}

class TrimConfigs {
  static const noTrim = TrimConfig(label: "no-trim", duration: null);

  static TrimConfig fromSeconds(int seconds) {
    return TrimConfig(
      label: "trim-${seconds}s",
      duration: Duration(seconds: seconds),
    );
  }

  static TrimConfig fromDuration(Duration duration) {
    final totalSeconds = duration.inSeconds;
    return TrimConfig(label: "trim-${totalSeconds}s", duration: duration);
  }

  static TrimConfig fromRange({
    required int startSeconds,
    required int lengthSeconds,
  }) {
    return TrimConfig(
      label: "trim-${startSeconds}s-${startSeconds + lengthSeconds}s",
      duration: Duration(seconds: lengthSeconds),
      startOffset: Duration(seconds: startSeconds),
    );
  }
}

class ValidationFailure {
  final String fileId;
  final String description;
  final String failureType;
  final String expected;
  final String actual;
  final String? stackTrace;

  ValidationFailure({
    required this.fileId,
    required this.description,
    required this.failureType,
    required this.expected,
    required this.actual,
    this.stackTrace,
  });
}

class IterationResult {
  final List<ValidationFailure> validationFailures;

  IterationResult({required this.validationFailures});
}

class TestFileConfig {
  final List<int> fileIds;
  final List<TrimConfig> trimOptions;
  final List<String> cropOptions;
  final List<int> rotateOptions;

  TestFileConfig({
    required this.fileIds,
    required this.trimOptions,
    required this.cropOptions,
    required this.rotateOptions,
  });

  int get totalIterationsPerFile =>
      trimOptions.length * cropOptions.length * rotateOptions.length;

  int get totalIterations => totalIterationsPerFile * fileIds.length;
}

// Use the generated ID of an imported video at least six seconds long.
//   flutter drive --keep-app-running --driver=test_driver/integration_test.dart \
//     --target=integration_test/video_editor_test.dart --flavor gallery \
//     --dart-define=GALLERY_VIDEO_FILE_ID=<id>
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final logger = Logger("VideoEditorIntegrationTest");
  Logger.root.level = Level.INFO;
  Logger.root.onRecord.listen((record) {
    // ignore: avoid_print
    print('[${record.level.name}] ${record.time}: ${record.message}');
  });

  final testFiles = [
    TestFileConfig(
      fileIds: const [int.fromEnvironment('GALLERY_VIDEO_FILE_ID')],
      trimOptions: [
        TrimConfigs.fromSeconds(3),
        TrimConfigs.fromRange(startSeconds: 1, lengthSeconds: 5),
      ],
      cropOptions: ["1:1", "9:16", "16:9", "3:4", "4:3"],
      rotateOptions: [0, 90, 180, 270],
    ),
  ];

  group('Video Editor Integration Test', () {
    testWidgets('Process videos with all trim/crop/rotate combinations', (
      WidgetTester tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();

      ServiceLocator.instance.init(prefs);
      await Configuration.instance.init(prefs);

      expect(
        testFiles,
        isNotEmpty,
        reason: 'Please configure at least one test configuration',
      );
      for (final config in testFiles) {
        expect(config.totalIterationsPerFile, greaterThan(0));
        expect(
          config.fileIds,
          isNotEmpty,
          reason: 'Please set at least one fileId in each configuration',
        );
        for (final fileId in config.fileIds) {
          expect(
            fileId,
            greaterThan(0),
            reason: 'Pass --dart-define=GALLERY_VIDEO_FILE_ID=<generated ID>',
          );
        }
      }

      final totalFiles = testFiles.fold(
        0,
        (sum, config) => sum + config.fileIds.length,
      );
      final totalIterations = testFiles.fold(
        0,
        (sum, config) => sum + config.totalIterations,
      );
      logger.info('═══════════════════════════════════════════════════════');
      logger.info(
        'Starting test with $totalFiles file(s), ${testFiles.length} configuration(s)',
      );
      logger.info('Total iterations: $totalIterations');
      logger.info('═══════════════════════════════════════════════════════\n');

      int globalIterationCount = 0;
      final successfulExports = <String>[];
      final failedExports = <String, String>{};
      final validationFailures = <ValidationFailure>[];

      for (int configIndex = 0; configIndex < testFiles.length; configIndex++) {
        final config = testFiles[configIndex];

        logger.info(
          '\n╔═══════════════════════════════════════════════════════╗',
        );
        logger.info('║ CONFIG ${configIndex + 1}/${testFiles.length}');
        logger.info('║ Files: ${config.fileIds}');
        logger.info('║ Iterations per file: ${config.totalIterationsPerFile}');
        logger.info('║ Trim: ${config.trimOptions}');
        logger.info('║ Crop: ${config.cropOptions}');
        logger.info('║ Rotate: ${config.rotateOptions}');
        logger.info(
          '╚═══════════════════════════════════════════════════════╝\n',
        );

        for (
          int fileIndex = 0;
          fileIndex < config.fileIds.length;
          fileIndex++
        ) {
          final fileId = config.fileIds[fileIndex];

          logger.info('─────────────────────────────────────────────────────');
          logger.info(
            'File ${fileIndex + 1}/${config.fileIds.length} in config ${configIndex + 1}: ID $fileId',
          );
          logger.info('─────────────────────────────────────────────────────');

          logger.info('Loading source file with ID: $fileId');
          final sourceFile = await FilesDB.instance.getFile(fileId);
          expect(
            sourceFile,
            isNotNull,
            reason: 'Local file with ID $fileId not found',
          );

          expect(sourceFile!.fileType, FileType.video);
          final sourceIoFile = await (await sourceFile.getAsset)?.file;
          expect(
            sourceIoFile,
            isNotNull,
            reason: 'Source video file not available for file $fileId',
          );
          expect(
            sourceIoFile!.existsSync(),
            isTrue,
            reason: 'Source video file missing on disk for $fileId',
          );
          expect(await sourceIoFile.length(), greaterThan(0));
          final source = await NativeVideoEditor.inspectVideo(
            sourceIoFile.path,
          );
          for (final trim in config.trimOptions) {
            if (trim.shouldTrim) {
              expect(
                source.duration,
                greaterThanOrEqualTo(trim.startOffset + trim.duration!),
                reason: 'Video $fileId is too short for $trim',
              );
            }
          }

          logger.info('Source file loaded: ${sourceFile.title}');
          logger.info('Video path: ${sourceIoFile.path}\n');

          int fileIterationCount = 0;
          for (final trimOption in config.trimOptions) {
            for (final cropOption in config.cropOptions) {
              for (final rotateOption in config.rotateOptions) {
                globalIterationCount++;
                fileIterationCount++;
                final description =
                    't: $trimOption, c: $cropOption, r: $rotateOption';

                logger.info(
                  '═══════════════════════════════════════════════════════',
                );
                logger.info(
                  'File $fileId, Iteration $fileIterationCount/${config.totalIterationsPerFile} (Global: $globalIterationCount/$totalIterations)',
                );
                logger.info('Settings: $description');
                logger.info(
                  '═══════════════════════════════════════════════════════',
                );

                try {
                  final result = await _processVideoIteration(
                    fileId: fileId,
                    sourceIoFile: sourceIoFile,
                    trimOption: trimOption,
                    cropOption: cropOption,
                    rotateOption: rotateOption,
                    description: description,
                    logger: logger,
                  );

                  final totalFailures = result.validationFailures.length;
                  if (totalFailures == 0) {
                    successfulExports.add('File $fileId: $description');
                    logger.info('✓ Iteration completed successfully\n');
                  } else {
                    validationFailures.addAll(result.validationFailures);
                    final msg =
                        '⚠ Iteration completed with $totalFailures validation failure(s)\n';
                    logger.warning(msg);
                  }
                } catch (e, s) {
                  failedExports['File $fileId: $description'] = e.toString();
                  logger.severe('✗ Iteration FAILED', e, s);
                  logger.severe('Error: $e\n');
                  // Continue with next iteration instead of failing entire test
                }
              }
            }
          }

          logger.info(
            'File $fileId completed: $fileIterationCount/${config.totalIterationsPerFile} iterations\n',
          );
        }

        logger.info('═══════════════════════════════════════════════════════');
        logger.info('Config ${configIndex + 1}/${testFiles.length} completed');
        logger.info(
          '═══════════════════════════════════════════════════════\n',
        );
      }

      logger.info(
        '\n╔═══════════════════════════════════════════════════════╗',
      );
      logger.info('║ FINAL TEST SUMMARY');
      logger.info('╚═══════════════════════════════════════════════════════╝');
      logger.info('Total configurations: ${testFiles.length}');
      logger.info('Total files processed: $totalFiles');
      logger.info('Total iterations: $totalIterations');
      logger.info('Successful: ${successfulExports.length}');
      logger.info('Export failures: ${failedExports.length}');
      logger.info('Validation failures: ${validationFailures.length}');

      if (failedExports.isNotEmpty) {
        logger.severe(
          '\n╔═══════════════════════════════════════════════════════╗',
        );
        logger.severe('║ EXPORT FAILURES (${failedExports.length})');
        logger.severe(
          '╚═══════════════════════════════════════════════════════╝',
        );
        failedExports.forEach((desc, error) {
          logger.severe('  ✗ $desc');
          logger.severe('    Error: $error\n');
        });
      }

      if (validationFailures.isNotEmpty) {
        logger.warning(
          '\n╔═══════════════════════════════════════════════════════╗',
        );
        logger.warning('║ VALIDATION FAILURES (${validationFailures.length})');
        logger.warning(
          '╚═══════════════════════════════════════════════════════╝',
        );

        final groupedFailures = <String, List<ValidationFailure>>{};
        for (final failure in validationFailures) {
          groupedFailures
              .putIfAbsent(failure.failureType, () => [])
              .add(failure);
        }

        groupedFailures.forEach((type, failures) {
          logger.warning(
            '\n  ${type.toUpperCase()} (${failures.length} failures):',
          );
          for (final failure in failures) {
            logger.warning(
              '    ✗ File ${failure.fileId}: ${failure.description}',
            );
            logger.warning('      Expected: ${failure.expected}');
            logger.warning('      Actual:   ${failure.actual}');
          }
        });
        logger.warning('');
      }

      logger.info('═══════════════════════════════════════════════════════\n');

      final totalFailures = failedExports.length + validationFailures.length;
      expect(
        totalFailures,
        0,
        reason:
            '$totalFailures failure(s) detected (${failedExports.length} export, ${validationFailures.length} validation). See logs above.',
      );
      expect(successfulExports, hasLength(totalIterations));
    });
  });
}

Future<IterationResult> _processVideoIteration({
  required int fileId,
  required File sourceIoFile,
  required TrimConfig trimOption,
  required String cropOption,
  required int rotateOption,
  required String description,
  required Logger logger,
}) async {
  VideoEditorController? controller;
  final failures = <ValidationFailure>[];

  try {
    logger.info('  → Initializing video editor controller...');
    controller = VideoEditorController.file(
      sourceIoFile,
      minDuration: const Duration(
        milliseconds: 100,
      ), // Allow very short videos for testing
    );
    await controller.initialize();

    final originalDuration = controller.videoDuration;
    final originalSize = controller.sourceDisplaySize;
    logger.info('  → Controller initialized');
    logger.info(
      '     - Original duration: ${originalDuration.inMilliseconds}ms',
    );
    logger.info(
      '     - Original size: ${originalSize.width.toInt()}x${originalSize.height.toInt()}',
    );

    var expectedWidth = originalSize.width.toInt();
    var expectedHeight = originalSize.height.toInt();

    final expectedDuration = trimOption.duration ?? originalDuration;
    if (trimOption.shouldTrim) {
      final start = trimOption.startOffset;
      controller.updateTrim(start, start + expectedDuration);
    }

    if (cropOption != "None") {
      logger.info('  → Applying crop: $cropOption...');

      CropValue? cropValue;
      switch (cropOption) {
        case "1:1":
          cropValue = CropValue.ratio_1_1;
          break;
        case "16:9":
          cropValue = CropValue.ratio_16_9;
          break;
        case "9:16":
          cropValue = CropValue.ratio_9_16;
          break;
        case "3:4":
          cropValue = CropValue.ratio_3_4;
          break;
        case "4:3":
          cropValue = CropValue.ratio_4_3;
          break;
      }

      if (cropValue != null) {
        final aspectRatio = cropValue.getFraction()?.toDouble();
        if (aspectRatio != null) {
          controller.preferredCropAspectRatio = aspectRatio;
        }
      }

      final crop = VideoCropUtil.calculateFileSpaceCrop(controller: controller);
      expectedWidth = crop.width;
      expectedHeight = crop.height;
      logger.info(
        '  → Crop applied: $cropOption (${expectedWidth}x$expectedHeight)',
      );
    } else {
      logger.info('  → No crop applied');
    }

    if (rotateOption != 0) {
      logger.info('  → Applying rotation: $rotateOption°...');

      while (controller.rotation != 0) {
        controller.rotate90Degrees(VideoRotationDirection.left);
      }

      switch (rotateOption) {
        case 90:
          controller.rotate90Degrees(VideoRotationDirection.right);
          break;
        case 180:
          controller.rotate90Degrees(VideoRotationDirection.left);
          controller.rotate90Degrees(VideoRotationDirection.left);
          break;
        case 270:
          controller.rotate90Degrees(VideoRotationDirection.left);
          break;
      }

      logger.info('  → Rotation applied: ${controller.rotation}°');
    } else {
      logger.info('  → No rotation applied');
    }

    expect(controller.rotation, rotateOption);
    if (rotateOption % 180 != 0) {
      (expectedWidth, expectedHeight) = (expectedHeight, expectedWidth);
    }

    final tempDir = await Directory.systemTemp.createTemp('video_export_test');
    try {
      final exportedFile = await NativeVideoExportService.exportVideo(
        controller: controller,
        outputPath: path_helper.join(tempDir.path, 'export.mp4'),
      );
      final info = await NativeVideoEditor.inspectVideo(exportedFile.path);

      void validate(String field, int expected, int actual, int tolerance) {
        if ((actual - expected).abs() > tolerance) {
          failures.add(
            ValidationFailure(
              fileId: fileId.toString(),
              description: description,
              failureType: field,
              expected: expected.toString(),
              actual: actual.toString(),
            ),
          );
        }
      }

      // Allow 100 ms and two pixels of encoding variation.
      validate(
        'duration (ms)',
        expectedDuration.inMilliseconds,
        info.duration.inMilliseconds,
        100,
      );
      validate('width', expectedWidth, info.displayWidth, 2);
      validate('height', expectedHeight, info.displayHeight, 2);
    } finally {
      await tempDir.delete(recursive: true);
    }
  } finally {
    controller?.dispose();
  }

  return IterationResult(validationFailures: failures);
}
