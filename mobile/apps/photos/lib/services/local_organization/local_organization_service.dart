import 'dart:async';

import 'package:ente_photos_platform/ente_photos_platform.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/local_organization_db.dart';
import 'package:photos/db/offline_files_db.dart';
import 'package:photos/events/local_organization_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/people_changed_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/utils/device_info.dart';

typedef LocalIdentityResolver =
    Future<Map<String, String>> Function(List<String> ids);

class LocalOrganizationService extends ChangeNotifier
    with WidgetsBindingObserver {
  LocalOrganizationService({
    required this.db,
    required this.resolveIdentities,
    this.resolveAvailability,
  });

  static final instance = LocalOrganizationService(
    db: LocalOrganizationDB.instance,
    resolveIdentities: LocalMediaClient.instance.assetIdentities,
    resolveAvailability: LocalMediaClient.instance.accessibleAssetIDs,
  );
  final LocalOrganizationDB db;
  final LocalIdentityResolver resolveIdentities;
  final Future<Set<String>> Function(List<String> ids)? resolveAvailability;
  final _logger = Logger('LocalOrganization');
  Map<String, String> _favorites = {};
  final _accessible = <String>{};
  Future<void> _pending = Future.value();
  Future<void>? _initialization;
  Future<void> Function()? _recoverMoves;
  StreamSubscription<LocalPhotosUpdatedEvent>? _subscription;
  final _debouncer = Debouncer(const Duration(milliseconds: 250));
  Future<void>? _queuedRefresh;

  Set<String> get favoriteIDs => Set.unmodifiable(_accessible);
  bool isFavorite(EnteFile file) => _accessible.contains(file.localID);

  Future<Set<String>> accessibleIDs(List<String> ids) async {
    if (ids.isEmpty) return {};
    return resolveAvailability != null
        ? await resolveAvailability!(ids)
        : (await resolveIdentities(ids)).keys.toSet();
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final result = _pending.then((_) async {
      final previous = Set.of(_accessible);
      try {
        return await action();
      } finally {
        if (!setEquals(previous, _accessible)) {
          notifyListeners();
          Bus.instance.fire(LocalOrganizationUpdatedEvent());
        }
      }
    });
    // A failed write must not prevent subsequent operations or poison the cache.
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> init({
    bool observeMedia = true,
    Future<void> Function()? recoverMoves,
  }) => _initialization ??= _serialize(() async {
    _favorites = await db.read();
    _recoverMoves = recoverMoves;
    if (observeMedia) {
      WidgetsBinding.instance.addObserver(this);
      _subscription = Bus.instance.on<LocalPhotosUpdatedEvent>().listen((
        event,
      ) {
        if (event.isMetadataUpdate) return;
        // A fresh import can bring back a missing favorite or a pending move.
        if (event is LocalPhotosAddedEvent &&
            _accessible.length == _favorites.length &&
            !event.updatedFiles.any((f) => _favorites.containsKey(f.localID))) {
          return;
        }
        _debouncer.run(_refreshSafely);
      });
    }
  }).then((_) => _refreshSafely());

  Future<void> _refreshSafely() async {
    try {
      await refresh();
    } catch (error, stack) {
      _logger.warning('Could not verify local organization', error, stack);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _debouncer.run(_refreshSafely);
  }

  Future<void> refresh() => _queuedRefresh ??= _pending.then((_) async {
    // A previously disconnected volume may now be available. Recovery calls
    // applyCompletedMoves, which itself queues a serialized write.
    try {
      await _recoverMoves?.call();
    } catch (error, stack) {
      _logger.warning('Move metadata recovery deferred', error, stack);
    }
    await _serialize(_refresh);
  });

  Future<void> _refresh() async {
    // Coalesce requests while queued, but allow a follow-up during verification.
    _queuedRefresh = null;
    if (_favorites.isEmpty) return;
    try {
      final verified = await resolveIdentities(_favorites.keys.toList());
      // Remove replacements, keeping missing IDs for when access returns.
      await _removeFavorites(
        verified.keys.where((id) => _favorites[id] != verified[id]),
      );
      _accessible
        ..clear()
        ..addAll(verified.keys.where(_favorites.containsKey));
    } catch (_) {
      _accessible.clear();
      rethrow;
    }
  }

  Future<Map<String, String>> _identitiesFor(List<EnteFile> files) async {
    final ids = files.map((f) => f.localID).toSet();
    if (ids.contains(null) || ids.contains('')) {
      throw StateError(
        'Only photos and videos stored on this device can be organized.',
      );
    }
    final verified = await resolveIdentities(ids.cast<String>().toList());
    if (verified.length != ids.length ||
        !verified.keys.toSet().containsAll(ids)) {
      throw StateError(
        'Some items are unavailable. Check photo access and try again.',
      );
    }
    return verified;
  }

  Future<void> _removeFavorites(Iterable<String> ids) async {
    final old = {for (final id in ids) id: _favorites[id]!};
    await db.setFavorites(old, false);
    _accessible.removeAll(old.keys);
    for (final id in old.keys) {
      _favorites.remove(id);
    }
  }

  Future<void> setFavorites(
    List<EnteFile> files,
    bool value, {
    SelectionIdentities? selection,
  }) => _serialize(() async {
    final selected = value
        ? files
        : files.where((f) => _favorites.containsKey(f.localID)).toList();
    if (selected.isEmpty) return;
    // Older Android versions persist a content hash, separate from selection.
    final identities = supportsDeviceFolders && selection != null
        ? await selection.verify(selected)
        : await _identitiesFor(selected);
    if (!supportsDeviceFolders) await selection?.verify(selected);
    if (value) {
      await db.setFavorites(identities, true);
      _favorites.addAll(identities);
      _accessible.addAll(identities.keys);
    } else {
      await _removeFavorites(identities.keys);
    }
  });

  Future<List<String>> applyCompletedMoves(
    List<CompletedFolderMove> moves, {
    OfflineFilesDB? keys,
  }) => _serialize(() async {
    if (moves.isEmpty) return <String>[];
    // A failed native ACK must not replay edits after an ID is reused.
    final applied = await db.appliedMoves(moves);
    final pending = moves.where((m) => !applied.contains(m.key));
    if (pending.isEmpty) return applied.toList();
    final identities = await resolveIdentities([
      for (final move in pending) ...[move.sourceID, move.destinationID],
    ]);
    final available = pending
        .where((m) => identities[m.destinationID] == m.destinationIdentity)
        .toList();
    if (available.isEmpty) return applied.toList();
    if (keys != null &&
        await keys.moveKeys(
          available.where((move) => !identities.containsKey(move.sourceID)),
        )) {
      await memoriesCacheService.clearMemoriesCache(fromDisk: false);
      Bus.instance.fire(PeopleChangedEvent());
    }
    await db.applyCompletedMoves(available);
    _favorites = await db.read();
    _accessible.retainAll(_favorites.keys);
    for (final move in available) {
      if (_favorites[move.destinationID] == move.destinationIdentity) {
        _accessible.add(move.destinationID);
      }
    }
    return [...applied, for (final move in available) move.key];
  });

  @override
  void dispose() {
    _debouncer.cancelDebounce();
    unawaited(_subscription?.cancel());
    if (_subscription != null) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
