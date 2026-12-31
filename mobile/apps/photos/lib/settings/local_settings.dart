import 'package:home_widget/home_widget.dart' as hw;
import 'package:photos/app_mode.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/ui/viewer/gallery/component/group/type.dart';
import "package:photos/utils/ram_check_util.dart";
import 'package:shared_preferences/shared_preferences.dart';

enum AlbumSortKey { albumName, newestPhoto, lastUpdated }

enum AlbumSortDirection { ascending, descending }

enum AlbumViewType { grid, list }

enum GalleryLayoutType { grid, justified }

enum PeopleSortKey { mostPhotos, name, lastUpdated }

// Stored as bit positions. Append only; never reorder or remove values.
enum WidgetHideTextFlag { memory, album, people }

// Stored as bit positions. Append only; never reorder or remove values.
enum LocalGalleryFlag {
  mlConsent,
  reservedMapEnabled,
  // Reserved: previously getStartedBannerDismissed. Kept to preserve bit
  // positions of subsequent flags in the stored bitmap.
  reservedGetStartedBannerDismissed,
  facesBannerDismissed,
  nameFaceBannerDismissed,
  seenMLEnablingBanner,
  mlProgressBannerDismissed,
  localGallerySettingsBannerDismissed,
}

enum ShareMode {
  withoutMetadata("without_metadata"),
  original("original");

  const ShareMode(this._serializedValue);

  final String _serializedValue;

  static ShareMode? _fromSerializedValue(String? value) {
    return switch (value) {
      "without_metadata" => withoutMetadata,
      "original" => original,
      _ => null,
    };
  }
}

class LocalSettings {
  static const _kShareModeDefault = "share_mode_default_v2";
  static const kCollectionSortPref = "collection_sort_pref";
  static const kGalleryGroupType = "gallery_group_type";
  static const kGalleryLayoutType = "gallery_layout_type";
  static const kPhotoGridSize = "photo_grid_size";

  static const _kLocalGalleryMLLocalIndexingEnabled =
      "ls.offline_ml_local_indexing";
  static const kCuratedMemoriesEnabled = "ls.curated_memories_enabled";
  static const kOnThisDayNotificationsEnabled =
      "ls.on_this_day_notifications_enabled";
  static const shouldLoopVideoKey = "video.should_loop";
  static const isMutedKey = "video.is_muted";
  static const _memoriesMusicMutedKey = "memories.audio_muted";
  static const _memoriesVideoMutedKey = "memories.video_muted";
  static const _albumSlideshowDurationSecondsKey =
      "album_slideshow.duration_seconds";
  static const _albumSlideshowBlurredBackgroundKey =
      "album_slideshow.blurred_background";
  static const _albumSlideshowRandomOrderKey = "album_slideshow.random_order";
  static const onGuestViewKey = "on_guest_view";
  static const kCollectionViewType = "collection_view_type";
  static const kCollectionSortDirection = "collection_sort_direction";
  static const kPeopleSortKey = "people_sort_key";
  static const kPeopleSortNameAscending = "people_sort_name_ascending";
  static const kPeopleSortUpdatedAscending = "people_sort_updated_ascending";
  static const kPeopleSortPhotosAscending = "people_sort_photos_ascending";
  static const kPeopleSortSimilaritySelected =
      "people_sort_similarity_selected";
  static const kShowLocalIDOverThumbnails = "show_local_id_over_thumbnails";
  static const _memoryLaneSeenKey = "faces_timeline_seen_person_ids";
  static const _kRunMLDuringInteractionOverride =
      "ml_debug.run_ml_during_interaction";
  static const _kAppMode = "ls.app_mode";
  static const _kMediaManagementHintDeleteAttempts =
      "media_management_hint_delete_attempts";
  static const _kMediaManagementHintDismissedAt =
      "media_management_hint_dismissed_at";

  static const _kWidgetHideTextFlags = "ls.widget_hide_text_flags";

  // Must match the key read by the native widget providers.
  static const _kWidgetHideTextFlagsNativeKey = "widgetHideTitleFlags";

  static const _kLocalGalleryFlags = "ls.offline_flags";
  static const _kCraftingMemoriesBannerDismissed =
      'is_crafting_memories_banner_dismissed';
  static const _kInitialMemoriesNotificationScheduledAt =
      "memories.initial_notification_scheduled_at";
  static const _kForcedInitialMemoriesRefresh =
      "memories.forced_initial_memories_refresh";

  final SharedPreferences _prefs;

  LocalSettings(this._prefs);

  ShareMode? getShareModeDefault() =>
      ShareMode._fromSerializedValue(_prefs.getString(_kShareModeDefault));

  Future<void> setShareModeDefault(ShareMode? mode) async {
    if (mode == null) {
      await _prefs.remove(_kShareModeDefault);
    } else {
      await _prefs.setString(_kShareModeDefault, mode._serializedValue);
    }
  }

  bool _getFlag(LocalGalleryFlag flag) {
    final bitmap = _prefs.getInt(_kLocalGalleryFlags) ?? 0;
    return (bitmap & (1 << flag.index)) != 0;
  }

  Future<void> _setFlag(LocalGalleryFlag flag, bool value) {
    var bitmap = _prefs.getInt(_kLocalGalleryFlags) ?? 0;
    if (value) {
      bitmap |= 1 << flag.index;
    } else {
      bitmap &= ~(1 << flag.index);
    }
    return _prefs.setInt(_kLocalGalleryFlags, bitmap);
  }

  bool isWidgetTextHidden(WidgetHideTextFlag flag) {
    final bitmap = _prefs.getInt(_kWidgetHideTextFlags) ?? 0;
    return (bitmap & (1 << flag.index)) != 0;
  }

  Future<void> setWidgetTextHidden(WidgetHideTextFlag flag, bool value) async {
    var bitmap = _prefs.getInt(_kWidgetHideTextFlags) ?? 0;
    if (value) {
      bitmap |= 1 << flag.index;
    } else {
      bitmap &= ~(1 << flag.index);
    }
    await _prefs.setInt(_kWidgetHideTextFlags, bitmap);
    // Mirror into the home_widget data store so the native Android/iOS
    // widget providers can read the flag directly from their sandboxed
    // storage (widget SharedPreferences file / app-group UserDefaults).
    await hw.HomeWidget.saveWidgetData<int>(
      _kWidgetHideTextFlagsNativeKey,
      bitmap,
    );
  }

  AlbumSortKey albumSortKey() {
    return AlbumSortKey.values[_prefs.getInt(kCollectionSortPref) ?? 0];
  }

  Future<bool> setAlbumSortKey(AlbumSortKey key) {
    return _prefs.setInt(kCollectionSortPref, key.index);
  }

  Future<void> setAlbumViewType(AlbumViewType viewType) async {
    await _prefs.setInt(kCollectionViewType, viewType.index);
  }

  AlbumViewType albumViewType() {
    final index = _prefs.getInt(kCollectionViewType) ?? 0;
    return AlbumViewType.values[index];
  }

  AlbumSortDirection albumSortDirection() {
    return AlbumSortDirection.values[_prefs.getInt(kCollectionSortDirection) ??
        1];
  }

  Future<bool> setAlbumSortDirection(AlbumSortDirection direction) {
    return _prefs.setInt(kCollectionSortDirection, direction.index);
  }

  PeopleSortKey peopleSortKey() {
    final index = _prefs.getInt(kPeopleSortKey);
    if (index == null || index < 0 || index >= PeopleSortKey.values.length) {
      return PeopleSortKey.mostPhotos;
    }
    return PeopleSortKey.values[index];
  }

  Future<bool> setPeopleSortKey(PeopleSortKey key) {
    return _prefs.setInt(kPeopleSortKey, key.index);
  }

  bool get peopleNameSortAscending =>
      _prefs.getBool(kPeopleSortNameAscending) ?? true;

  Future<void> setPeopleNameSortAscending(bool value) async {
    await _prefs.setBool(kPeopleSortNameAscending, value);
  }

  bool get peopleUpdatedSortAscending =>
      _prefs.getBool(kPeopleSortUpdatedAscending) ?? false;

  Future<void> setPeopleUpdatedSortAscending(bool value) async {
    await _prefs.setBool(kPeopleSortUpdatedAscending, value);
  }

  bool get peoplePhotosSortAscending =>
      _prefs.getBool(kPeopleSortPhotosAscending) ?? false;

  Future<void> setPeoplePhotosSortAscending(bool value) async {
    await _prefs.setBool(kPeopleSortPhotosAscending, value);
  }

  bool get peopleSimilaritySortSelected =>
      _prefs.getBool(kPeopleSortSimilaritySelected) ?? true;

  Future<void> setPeopleSimilaritySortSelected(bool value) async {
    await _prefs.setBool(kPeopleSortSimilaritySelected, value);
  }

  GroupType getGalleryGroupType() {
    final groupTypeString = _prefs.getString(kGalleryGroupType);
    if (groupTypeString != null) {
      return GroupType.values.firstWhere(
        (type) => type.toString() == groupTypeString,
        orElse: () => GroupType.values[0],
      );
    }
    return GroupType.values[0];
  }

  Future<void> setGalleryGroupType(GroupType groupType) async {
    await _prefs.setString(kGalleryGroupType, groupType.toString());
  }

  GalleryLayoutType getGalleryLayoutType() {
    return switch (_prefs.getString(kGalleryLayoutType)) {
      "justified" => GalleryLayoutType.justified,
      _ => GalleryLayoutType.grid,
    };
  }

  Future<void> setGalleryLayoutType(GalleryLayoutType layoutType) async {
    await migrateGalleryLayoutPreferences();
    await _prefs.setString(kGalleryLayoutType, layoutType.name);
  }

  Future<void> migrateGalleryLayoutPreferences() async {
    const migrationKey = "gallery_layout_controls_migrated";
    if (_prefs.getBool(migrationKey) == true) return;
    if (_prefs.getInt(kPhotoGridSize) == 2) {
      await _prefs.setString(
        kGalleryLayoutType,
        GalleryLayoutType.justified.name,
      );
      await _prefs.remove(kPhotoGridSize);
    } else if (!_prefs.containsKey(kPhotoGridSize) &&
        (isAppModeSet ||
            _prefs.containsKey(Configuration.userIDKey) ||
            _prefs.containsKey(kGalleryGroupType))) {
      await _prefs.setInt(kPhotoGridSize, 4);
    }
    await _prefs.setBool(migrationKey, true);
  }

  int getPhotoGridSize() {
    final storedSize = _prefs.getInt(kPhotoGridSize);
    if (storedSize == null || storedSize == 2) return photoGridSizeDefault;
    return storedSize.clamp(photoGridSizeMin, photoGridSizeMax);
  }

  Future<void> setPhotoGridSize(int value) async {
    if (value < photoGridSizeMin || value > photoGridSizeMax) {
      throw ArgumentError.value(
        value,
        "value",
        "Grid supports 3–6 photos per row",
      );
    }
    await migrateGalleryLayoutPreferences();
    await _prefs.setInt(kPhotoGridSize, value);
  }

  // The legacy name is retained for callers; this now represents the ML switch.
  // An explicit choice wins. Preserve a declined prompt on upgrades, while
  // untouched installations start automatically.
  bool get localGalleryMLConsent =>
      _prefs.getBool('ls.local_ml_enabled') ??
      (_getFlag(LocalGalleryFlag.mlConsent) || !hasSeenMLEnablingBanner);

  bool get downloadModelsOverMobileData =>
      _prefs.getBool('ls.ml_downloads_mobile') ?? false;

  Future<void> setDownloadModelsOverMobileData(bool value) async {
    await _prefs.setBool('ls.ml_downloads_mobile', value);
  }

  Future<void> setLocalGalleryMLConsent(bool value) async {
    await _prefs.setBool('ls.local_ml_enabled', value);
    await _setFlag(LocalGalleryFlag.mlConsent, value);
  }

  bool get isLocalGalleryMode => appMode == AppMode.localGallery;

  String get _mlLocalIndexingKey => _kLocalGalleryMLLocalIndexingEnabled;

  bool get _defaultMLLocalIndexingEnabled =>
      enoughRamForLocalGalleryLocalIndexing;

  bool get isMLLocalIndexingEnabled {
    return _prefs.getBool(_mlLocalIndexingKey) ??
        _defaultMLLocalIndexingEnabled;
  }

  bool get isSmartMemoriesEnabled =>
      _prefs.getBool(kCuratedMemoriesEnabled) ?? true;

  bool get runMLDuringInteractionOverride =>
      _prefs.getBool(_kRunMLDuringInteractionOverride) ?? isLocalGalleryMode;

  Future<void> setRunMLDuringInteractionOverride(bool value) async {
    await _prefs.setBool(_kRunMLDuringInteractionOverride, value);
  }

  Future<bool> setSmartMemories(bool value) async {
    await _prefs.setBool(kCuratedMemoriesEnabled, value);
    return value;
  }

  bool get isOnThisDayNotificationsEnabled =>
      _prefs.getBool(kOnThisDayNotificationsEnabled) ?? true;

  Future<bool> setOnThisDayNotificationsEnabled(bool value) async {
    await _prefs.setBool(kOnThisDayNotificationsEnabled, value);
    return value;
  }

  Future<bool> toggleLocalMLIndexing() async {
    final nextValue =
        !(_prefs.getBool(_mlLocalIndexingKey) ??
            _defaultMLLocalIndexingEnabled);
    await _prefs.setBool(_mlLocalIndexingKey, nextValue);
    return nextValue;
  }

  bool get hasSeenMLEnablingBanner =>
      _getFlag(LocalGalleryFlag.seenMLEnablingBanner);
  Future<void> setHasSeenMLEnablingBanner() =>
      _setFlag(LocalGalleryFlag.seenMLEnablingBanner, true);

  bool hasSeenMemoryLane(String personId) {
    final seenIds = _prefs.getStringList(_memoryLaneSeenKey);
    if (seenIds == null || seenIds.isEmpty) {
      return false;
    }
    return seenIds.contains(personId);
  }

  Future<void> markMemoryLaneSeen(String personId) async {
    final List<String> seenIds = List<String>.from(
      _prefs.getStringList(_memoryLaneSeenKey) ?? [],
    );
    if (seenIds.contains(personId)) {
      return;
    }
    seenIds.add(personId);
    await _prefs.setStringList(_memoryLaneSeenKey, seenIds);
  }

  Future<void> setShouldLoopVideo(bool value) async {
    await _prefs.setBool(shouldLoopVideoKey, value);
  }

  bool shouldLoopVideo() {
    return _prefs.getBool(shouldLoopVideoKey) ?? true;
  }

  Future<void> setIsMuted(bool value) async {
    await _prefs.setBool(isMutedKey, value);
  }

  bool isMuted() {
    return _prefs.getBool(isMutedKey) ?? false;
  }

  Future<void> setMemoriesMusicMuted(bool value) async {
    await _prefs.setBool(_memoriesMusicMutedKey, value);
  }

  bool isMemoriesMusicMuted() {
    return _prefs.getBool(_memoriesMusicMutedKey) ?? false;
  }

  Future<void> setMemoriesVideoMuted(bool value) async {
    await _prefs.setBool(_memoriesVideoMutedKey, value);
  }

  bool isMemoriesVideoMuted() {
    return _prefs.getBool(_memoriesVideoMutedKey) ?? false;
  }

  int get albumSlideshowDurationSeconds =>
      _prefs.getInt(_albumSlideshowDurationSecondsKey) ?? 5;

  Future<void> setAlbumSlideshowDurationSeconds(int value) async {
    await _prefs.setInt(_albumSlideshowDurationSecondsKey, value);
  }

  bool get albumSlideshowBlurredBackground =>
      _prefs.getBool(_albumSlideshowBlurredBackgroundKey) ?? true;

  Future<void> setAlbumSlideshowBlurredBackground(bool value) async {
    await _prefs.setBool(_albumSlideshowBlurredBackgroundKey, value);
  }

  bool get albumSlideshowRandomOrder =>
      _prefs.getBool(_albumSlideshowRandomOrderKey) ?? false;

  Future<void> setAlbumSlideshowRandomOrder(bool value) async {
    await _prefs.setBool(_albumSlideshowRandomOrderKey, value);
  }

  Future<void> setOnGuestView(bool value) {
    return _prefs.setBool(onGuestViewKey, value);
  }

  bool isOnGuestView() {
    return _prefs.getBool(onGuestViewKey) ?? false;
  }

  bool get showLocalIDOverThumbnails =>
      _prefs.getBool(kShowLocalIDOverThumbnails) ?? false;

  // The gallery never enters account mode, including with preferences left
  // behind by an earlier development build.
  AppMode get appMode => AppMode.localGallery;

  bool get isAppModeSet => _prefs.containsKey(_kAppMode);

  Future<void> setAppMode(AppMode mode) async {
    await _prefs.setInt(_kAppMode, AppMode.localGallery.index);
  }

  bool get isMLProgressBannerDismissed =>
      _getFlag(LocalGalleryFlag.mlProgressBannerDismissed);

  Future<void> setMLProgressBannerDismissed(bool value) =>
      _setFlag(LocalGalleryFlag.mlProgressBannerDismissed, value);

  int get _mediaManagementHintDeleteAttempts =>
      _prefs.getInt(_kMediaManagementHintDeleteAttempts) ?? 0;

  bool hasMediaManagementHintDeleteAttemptsReached() {
    return _mediaManagementHintDeleteAttempts >=
        mediaManagementHintDeleteAttemptThreshold;
  }

  bool get isMediaManagementHintDismissed {
    final dismissedAtMs = _prefs.getInt(_kMediaManagementHintDismissedAt) ?? 0;
    if (dismissedAtMs == 0) return false;
    final elapsed = DateTime.now().millisecondsSinceEpoch - dismissedAtMs;
    return elapsed >= 0 &&
        elapsed < mediaManagementHintDismissDuration.inMilliseconds;
  }

  Future<void> incrementMediaManagementHintDeleteAttempts() async {
    await _prefs.setInt(
      _kMediaManagementHintDeleteAttempts,
      _mediaManagementHintDeleteAttempts + 1,
    );
  }

  Future<void> resetMediaManagementHintDeleteAttempts() async {
    await _prefs.setInt(_kMediaManagementHintDeleteAttempts, 0);
  }

  Future<void> setMediaManagementHintDismissed() async {
    await _prefs.setInt(
      _kMediaManagementHintDismissedAt,
      DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<void> setCraftingMemoriesBannerDismissed() async {
    await _prefs.setBool(_kCraftingMemoriesBannerDismissed, true);
  }

  int? initialMemoriesNotificationScheduledAt() {
    return _prefs.getInt(_kInitialMemoriesNotificationScheduledAt);
  }

  Future<void> markInitialMemoriesNotificationScheduled() async {
    await _prefs.setInt(
      _kInitialMemoriesNotificationScheduledAt,
      DateTime.now().microsecondsSinceEpoch,
    );
  }

  bool hasForcedInitialMemoriesRefresh() {
    return _prefs.getBool(_kForcedInitialMemoriesRefresh) ?? false;
  }

  Future<void> markForcedInitialMemoriesRefresh() async {
    await _prefs.setBool(_kForcedInitialMemoriesRefresh, true);
  }

  Future<bool> getCraftingMemoriesBannerDismissed() async {
    return _prefs.getBool(_kCraftingMemoriesBannerDismissed) ?? false;
  }
}
