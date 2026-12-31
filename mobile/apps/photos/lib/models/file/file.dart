import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/models/file/file_type.dart';
import "package:photos/models/file/local_date_time.dart";
import 'package:photos/models/location/location.dart';
import "package:photos/models/metadata/file_magic.dart";

//Todo: files with no location data have lat and long set to 0.0. This should ideally be null.
class EnteFile {
  int? generatedID;
  int? uploadedFileID;
  int? ownerID;
  int? collectionID;
  String? localID;
  String? title;
  String? deviceFolder;
  int? creationTime;
  int? localDateTime;
  int? modificationTime;
  // Android generation_modified, or file size on pre-Android 11 devices.
  int? mediaRevision;
  // A verified move changes the MediaStore generation but preserves pixels.
  int? movedFromRevision;
  int? get contentRevision => movedFromRevision ?? mediaRevision;
  int? addedTime;
  Location? location;
  late FileType fileType;
  int? fileSubType;
  int? duration;
  String? exif;
  String? hash;
  int? metadataVersion;
  String? encryptedKey;
  String? keyDecryptionNonce;
  String? fileDecryptionHeader;
  String? thumbnailDecryptionHeader;
  String? metadataDecryptionHeader;
  int? fileSize;

  String? _mMdEncodedJson;
  String? get mMdEncodedJson => _mMdEncodedJson;

  set mMdEncodedJson(String? value) {
    if (_mMdEncodedJson == value) return;
    _mMdEncodedJson = value;
    _mmd = null;
  }

  int mMdVersion = 0;
  MagicMetadata? _mmd;

  MagicMetadata get magicMetadata =>
      _mmd ??= MagicMetadata.fromEncodedJson(mMdEncodedJson ?? '{}');

  set magicMetadata(MagicMetadata? val) => _mmd = val;

  String? _pubMmdEncodedJson;
  String? get pubMmdEncodedJson => _pubMmdEncodedJson;

  set pubMmdEncodedJson(String? value) {
    if (_pubMmdEncodedJson == value) return;
    _pubMmdEncodedJson = value;
    _pubMmd = null;
    _dimensionsDecoded = false;
  }

  int pubMmdVersion = 0;
  PubMagicMetadata? _pubMmd;
  int _width = 0;
  int _height = 0;
  bool _dimensionsDecoded = false;

  PubMagicMetadata? get pubMagicMetadata =>
      _pubMmd ??= PubMagicMetadata.fromEncodedJson(pubMmdEncodedJson ?? '{}');

  set pubMagicMetadata(PubMagicMetadata? val) {
    _pubMmd = val;
    if (val == null) {
      _dimensionsDecoded = false;
      return;
    }
    _width = val.w ?? 0;
    _height = val.h ?? 0;
    _dimensionsDecoded = true;
  }

  static final _logger = Logger('File');

  EnteFile();

  EnteFile.from(EnteFile file) {
    generatedID = file.generatedID;
    uploadedFileID = file.uploadedFileID;
    ownerID = file.ownerID;
    collectionID = file.collectionID;
    localID = file.localID;
    title = file.title;
    deviceFolder = file.deviceFolder;
    creationTime = file.creationTime;
    localDateTime = file.localDateTime;
    modificationTime = file.modificationTime;
    mediaRevision = file.mediaRevision;
    movedFromRevision = file.movedFromRevision;
    addedTime = file.addedTime;
    location = file.location;
    fileType = file.fileType;
    fileSubType = file.fileSubType;
    duration = file.duration;
    exif = file.exif;
    hash = file.hash;
    metadataVersion = file.metadataVersion;
    encryptedKey = file.encryptedKey;
    keyDecryptionNonce = file.keyDecryptionNonce;
    fileDecryptionHeader = file.fileDecryptionHeader;
    thumbnailDecryptionHeader = file.thumbnailDecryptionHeader;
    metadataDecryptionHeader = file.metadataDecryptionHeader;
    fileSize = file.fileSize;
    mMdEncodedJson = file.mMdEncodedJson;
    mMdVersion = file.mMdVersion;
    magicMetadata = file.magicMetadata;
    pubMmdEncodedJson = file.pubMmdEncodedJson;
    pubMmdVersion = file.pubMmdVersion;
    pubMagicMetadata = file.pubMagicMetadata;
    debugCaption = file.debugCaption;
  }

  int get galleryWallClock =>
      localDateTime ?? phoneWallClock(creationTime ?? 0);

  DateTime get galleryDateTime => wallClockDateTime(galleryWallClock);

  int get captureWallClock => localDateTime ?? metadataWallClock;

  int get metadataWallClock => localDateTimeOf(
    pubMagicMetadata?.editedTime ?? creationTime ?? 0,
    pubMagicMetadata?.dateTime,
  );

  DateTime get captureDateTime => wallClockDateTime(captureWallClock);

  Future<AssetEntity?> get getAsset {
    if (localID == null) {
      return Future.value(null);
    }
    return AssetEntity.fromId(localID!);
  }

  String? get caption {
    return pubMagicMetadata?.caption;
  }

  String? debugCaption;

  String get displayName {
    if (pubMagicMetadata != null && pubMagicMetadata!.editedName != null) {
      return pubMagicMetadata!.editedName!;
    }
    if (title == null && kDebugMode) _logger.severe('File title is null');
    return title ?? '';
  }

  int get height {
    _decodeDimensions();
    return _height;
  }

  int get width {
    _decodeDimensions();
    return _width;
  }

  void _decodeDimensions() {
    if (_dimensionsDecoded) return;
    if (_pubMmd != null) {
      _width = _pubMmd!.w ?? 0;
      _height = _pubMmd!.h ?? 0;
    } else {
      // Gallery layout only needs these two fields. Decode them without
      // materializing and retaining PubMagicMetadata for every gallery file.
      _width = 0;
      _height = 0;
      try {
        final metadata = jsonDecode(pubMmdEncodedJson ?? '{}');
        if (metadata is Map<String, dynamic>) {
          _width =
              PubMagicMetadata.safeParseInt(metadata[widthKey], widthKey) ?? 0;
          _height =
              PubMagicMetadata.safeParseInt(metadata[heightKey], heightKey) ??
              0;
        }
      } on FormatException catch (error, stackTrace) {
        _logger.severe(
          "Failed to decode public metadata dimensions for file $tag",
          error,
          stackTrace,
        );
      }
    }
    _dimensionsDecoded = true;
  }

  bool get hasDimensions {
    return height != 0 && width != 0;
  }

  bool get hasLocation {
    return location != null &&
        ((location!.longitude ?? 0) != 0 || (location!.latitude ?? 0) != 0);
  }

  @override
  String toString() {
    return '''File(generatedID: $generatedID, localID: $localID, title: $title, 
      type: $fileType, uploadedFileId: $uploadedFileID, modificationTime: $modificationTime, 
      ownerID: $ownerID, collectionID: $collectionID, mediaRevision: $mediaRevision)''';
  }

  @override
  bool operator ==(Object o) {
    if (identical(this, o)) return true;

    return o is EnteFile &&
        o.generatedID == generatedID &&
        o.uploadedFileID == uploadedFileID &&
        o.localID == localID;
  }

  @override
  int get hashCode {
    return generatedID.hashCode ^ uploadedFileID.hashCode ^ localID.hashCode;
  }

  String get tag {
    return "local_" +
        localID.toString() +
        ":remote_" +
        uploadedFileID.toString() +
        ":generated_" +
        generatedID.toString();
  }

  bool hasSameContentRevision(EnteFile other) =>
      contentRevision == other.contentRevision &&
      modificationTime == other.modificationTime;

  // MediaStore can reuse a local ID. Reimports get a fresh database row.
  String cacheKey() =>
      '${localID ?? uploadedFileID}-$generatedID-$modificationTime-$mediaRevision';

  EnteFile copyWith({
    int? generatedID,
    int? uploadedFileID,
    int? ownerID,
    int? collectionID,
    String? localID,
    String? title,
    String? deviceFolder,
    int? creationTime,
    int? modificationTime,
    int? mediaRevision,
    int? addedTime,
    Location? location,
    FileType? fileType,
    int? fileSubType,
    int? duration,
    String? exif,
    String? hash,
    int? metadataVersion,
    String? encryptedKey,
    String? keyDecryptionNonce,
    String? fileDecryptionHeader,
    String? thumbnailDecryptionHeader,
    String? metadataDecryptionHeader,
    int? fileSize,
    String? mMdEncodedJson,
    int? mMdVersion,
    MagicMetadata? magicMetadata,
    String? pubMmdEncodedJson,
    int? pubMmdVersion,
    PubMagicMetadata? pubMagicMetadata,
  }) {
    return EnteFile()
      ..generatedID = generatedID ?? this.generatedID
      ..uploadedFileID = uploadedFileID ?? this.uploadedFileID
      ..ownerID = ownerID ?? this.ownerID
      ..collectionID = collectionID ?? this.collectionID
      ..localID = localID ?? this.localID
      ..title = title ?? this.title
      ..deviceFolder = deviceFolder ?? this.deviceFolder
      ..creationTime = creationTime ?? this.creationTime
      ..localDateTime = creationTime == null ? localDateTime : null
      ..modificationTime = modificationTime ?? this.modificationTime
      ..mediaRevision = mediaRevision ?? this.mediaRevision
      ..movedFromRevision = mediaRevision == null ? movedFromRevision : null
      ..addedTime = addedTime ?? this.addedTime
      ..location = location ?? this.location
      ..fileType = fileType ?? this.fileType
      ..fileSubType = fileSubType ?? this.fileSubType
      ..duration = duration ?? this.duration
      ..exif = exif ?? this.exif
      ..hash = hash ?? this.hash
      ..metadataVersion = metadataVersion ?? this.metadataVersion
      ..encryptedKey = encryptedKey ?? this.encryptedKey
      ..keyDecryptionNonce = keyDecryptionNonce ?? this.keyDecryptionNonce
      ..fileDecryptionHeader = fileDecryptionHeader ?? this.fileDecryptionHeader
      ..thumbnailDecryptionHeader =
          thumbnailDecryptionHeader ?? this.thumbnailDecryptionHeader
      ..metadataDecryptionHeader =
          metadataDecryptionHeader ?? this.metadataDecryptionHeader
      ..fileSize = fileSize ?? this.fileSize
      ..mMdEncodedJson = mMdEncodedJson ?? this.mMdEncodedJson
      ..mMdVersion = mMdVersion ?? this.mMdVersion
      ..magicMetadata = magicMetadata ?? this.magicMetadata
      ..pubMmdEncodedJson = pubMmdEncodedJson ?? this.pubMmdEncodedJson
      ..pubMmdVersion = pubMmdVersion ?? this.pubMmdVersion
      ..pubMagicMetadata = pubMagicMetadata ?? this.pubMagicMetadata;
  }
}
