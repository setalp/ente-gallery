import "package:photos/core/event_bus.dart";
import "package:photos/core/network/network.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/events/ml_consent_changed_event.dart";
import "package:photos/services/entity_service.dart";
import "package:photos/services/location_service.dart";
import "package:photos/services/machine_learning/compute_controller.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/services/magic_cache_service.dart";
import "package:photos/services/memories/memories_computer.dart";
import "package:photos/services/memories/rust_memories_computer.dart";
import "package:photos/services/memories/smart_memories_service.dart";
import "package:photos/services/memories_cache_service.dart";
import "package:photos/services/permission/service.dart";
import "package:photos/services/rituals/rituals_service.dart";
import "package:photos/services/wake_lock_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:shared_preferences/shared_preferences.dart";

class ServiceLocator {
  late final SharedPreferences prefs;
  late final LocalSettings localSettings;
  late final EnteWakeLockService wakeLockService;

  ServiceLocator._privateConstructor();

  static final ServiceLocator instance = ServiceLocator._privateConstructor();

  void init(SharedPreferences prefs) {
    this.prefs = prefs;
    NetworkClient.instance.init(prefs);
    localSettings = LocalSettings(prefs);
    wakeLockService = EnteWakeLockService();
    PersonService.init(entityService, MLDataDB.localGalleryInstance);
  }
}

LocalSettings get localSettings => ServiceLocator.instance.localSettings;

EnteWakeLockService get wakeLockService =>
    ServiceLocator.instance.wakeLockService;

bool get hasGrantedMLConsent => localSettings.localGalleryMLConsent;

Future<void> setMLConsent(bool enabled) async {
  await localSettings.setLocalGalleryMLConsent(enabled);
  Bus.instance.fire(MLConsentChangedEvent(enabled));
}

EntityService? _entityService;
EntityService get entityService => _entityService ??= EntityService();

LocationService? _locationService;
LocationService get locationService {
  _locationService ??= LocationService();
  return _locationService!;
}

MagicCacheService? _magicCacheService;
MagicCacheService get magicCacheService {
  _magicCacheService ??= MagicCacheService(ServiceLocator.instance.prefs);
  return _magicCacheService!;
}

MemoriesCacheService? _memoriesCacheService;
MemoriesCacheService get memoriesCacheService {
  _memoriesCacheService ??= MemoriesCacheService(ServiceLocator.instance.prefs);
  return _memoriesCacheService!;
}

SmartMemoriesService? _smartMemoriesService;
SmartMemoriesService get smartMemoriesService {
  _smartMemoriesService ??= SmartMemoriesService();
  return _smartMemoriesService!;
}

RustMemoriesComputer? _rustMemoriesComputer;
RustMemoriesComputer get rustMemoriesComputer =>
    _rustMemoriesComputer ??= RustMemoriesComputer();
MemoriesComputer get memoriesComputer => rustMemoriesComputer;

ComputeController? _computeController;
ComputeController get computeController {
  _computeController ??= ComputeController(localSettings);
  return _computeController!;
}

PermissionService? _permissionService;
PermissionService get permissionService {
  _permissionService ??= PermissionService(ServiceLocator.instance.prefs);
  return _permissionService!;
}

RitualsService? _ritualsService;
RitualsService get ritualsService {
  _ritualsService ??= RitualsService.instance;
  return _ritualsService!;
}
