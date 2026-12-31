import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:exif_reader/exif_reader.dart' as exif;
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as img;
// ignore: implementation_imports
import 'package:image/src/util/rational.dart' as img_util;
import 'package:logging/logging.dart';

final _logger = Logger("ImageUtil");

const Set<String> _rawImageExtensions = {
  'arw', // Sony
  'cr2', 'cr3', // Canon
  'nef', 'nrw', // Nikon
  'dng', // Adobe/generic
  'orf', // Olympus
  'raf', // Fuji
  'rw2', // Panasonic
  'pef', // Pentax
  'srw', // Samsung
  '3fr', 'fff', // Hasselblad
  'rwl', // Leica
  'x3f', // Sigma
  'iiq', // Phase One
  'kdc', 'dcr', // Kodak
  'mrw', // Minolta
  'erf', // Epson
  'mef', // Mamiya
  'raw', // Generic
};

bool isRawImageExtension(String extension) =>
    _rawImageExtensions.contains(extension.toLowerCase());

Future<Size> getImageSize(ImageProvider imageProvider) {
  final completer = Completer<Size>();
  final imageStream = imageProvider.resolve(const ImageConfiguration());
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (imageInfo, _) {
      imageStream.removeListener(listener);
      try {
        if (!completer.isCompleted) {
          completer.complete(
            Size(
              imageInfo.image.width.toDouble(),
              imageInfo.image.height.toDouble(),
            ),
          );
        }
      } finally {
        imageInfo.dispose();
      }
    },
    onError: (error, stackTrace) {
      if (completer.isCompleted) return;
      imageStream.removeListener(listener);
      completer.completeError(error, stackTrace ?? StackTrace.current);
    },
  );
  imageStream.addListener(listener);
  return completer.future;
}

// dart format off
const _copiedExifFields = [
  (ifd: "Image", src: "Make",                    dst: "Make"),
  (ifd: "Image", src: "Model",                   dst: "Model"),
  (ifd: "Image", src: "Artist",                  dst: "Artist"),
  (ifd: "Image", src: "Copyright",               dst: "Copyright"),
  (ifd: "EXIF",  src: "DateTimeOriginal",        dst: "DateTimeOriginal"),
  (ifd: "EXIF",  src: "DateTimeDigitized",       dst: "DateTimeDigitized"),
  (ifd: "EXIF",  src: "OffsetTimeOriginal",      dst: "OffsetTimeOriginal"),
  (ifd: "EXIF",  src: "LensModel",               dst: "LensModel"),
  (ifd: "EXIF",  src: "ExposureTime",            dst: "ExposureTime"),
  (ifd: "EXIF",  src: "FNumber",                 dst: "FNumber"),
  (ifd: "EXIF",  src: "ISOSpeedRatings",         dst: "ISOSpeed"),
  (ifd: "EXIF",  src: "FocalLength",             dst: "FocalLength"),
  (ifd: "EXIF",  src: "FocalLengthIn35mmFilm",   dst: "FocalLengthIn35mmFilm"),
  (ifd: "GPS",   src: "GPSLatitudeRef",          dst: "GPSLatitudeRef"),
  (ifd: "GPS",   src: "GPSLatitude",             dst: "GPSLatitude"),
  (ifd: "GPS",   src: "GPSLongitudeRef",         dst: "GPSLongitudeRef"),
  (ifd: "GPS",   src: "GPSLongitude",            dst: "GPSLongitude"),
  (ifd: "GPS",   src: "GPSAltitudeRef",          dst: "GPSAltitudeRef"),
  (ifd: "GPS",   src: "GPSAltitude",             dst: "GPSAltitude"),
  (ifd: "GPS",   src: "GPSMapDatum",             dst: "GPSMapDatum"),
];
// dart format on

img.IfdValue? _convertExifReaderValueToImageValue(exif.IfdTag? tag) {
  final values = tag?.values;
  if (tag == null || values == null || values is exif.IfdNone) return null;

  List<int> ints() => values.toList().cast<int>();
  List<double> doubles() =>
      values.toList().map((value) => (value as num).toDouble()).toList();
  List<img_util.Rational> ratios() => values
      .toList()
      .cast<exif.Ratio>()
      .map((value) => img_util.Rational(value.numerator, value.denominator))
      .toList();

  return switch (tag.tagType) {
    "Byte" => img.IfdByteValue.list(Uint8List.fromList(ints())),
    "ASCII" => img.IfdValueAscii(
      String.fromCharCodes(ints().takeWhile((byte) => byte != 0)),
    ),
    "Short" => img.IfdValueShort.list(ints()),
    "Long" || "IFD" => img.IfdValueLong.list(ints()),
    "Signed Byte" => img.IfdValueSByte.list(ints()),
    "Undefined" => img.IfdValueUndefined.list(ints()),
    "Signed Short" => img.IfdValueSShort.list(ints()),
    "Signed Long" => img.IfdValueSLong.list(ints()),
    "Ratio" => img.IfdValueRational.list(ratios()),
    "Signed Ratio" => img.IfdValueSRational.list(ratios()),
    "Single-Precision Floating Point (32-bit)" => img.IfdValueSingle.list(
      doubles(),
    ),
    "Double-Precision Floating Point (64-bit)" => img.IfdValueDouble.list(
      doubles(),
    ),
    _ => null,
  };
}

// TODO: Move EXIF writes off the Dart image library to a Rust implementation.
Uint8List copyEXIF(Map<String, exif.IfdTag> srcExif, Uint8List jpeg) {
  if (srcExif.isEmpty) return jpeg;
  final dest = img.ExifData();
  for (final field in _copiedExifFields) {
    final destIfd = switch (field.ifd) {
      "Image" => dest.imageIfd,
      "EXIF" => dest.exifIfd,
      "GPS" => dest.gpsIfd,
      _ => throw UnsupportedError("Unknown EXIF IFD: ${field.ifd}"),
    };
    final value = _convertExifReaderValueToImageValue(
      srcExif["${field.ifd} ${field.src}"],
    );
    if (value != null) destIfd[field.dst] = value;
  }
  return img.injectJpgExif(jpeg, dest) ?? jpeg;
}

Future<({int width, int height})?> getImageDimensions({
  String? imagePath,
  Uint8List? imageBytes,
}) async {
  if (imagePath == null && imageBytes == null) {
    throw ArgumentError("imagePath and imageBytes cannot be null");
  }
  try {
    late Uint8List bytes;
    if (imagePath != null) {
      bytes = await File(imagePath).readAsBytes();
    } else {
      bytes = imageBytes!;
    }
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final frameInfo = await codec.getNextFrame();
      try {
        if (frameInfo.image.width == 0 || frameInfo.image.height == 0) {
          return null;
        }
        return (width: frameInfo.image.width, height: frameInfo.image.height);
      } finally {
        frameInfo.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  } catch (e) {
    _logger.severe("Failed to get image size", e);
    return null;
  }
}
