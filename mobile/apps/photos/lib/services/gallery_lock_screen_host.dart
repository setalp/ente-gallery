import "package:ente_lock_screen/lock_screen_host.dart";
import "package:photos/src/rust/third_party/ente_frb_lib/lock.dart" as lock;

// Preserve local PIN/password/biometric locking without account recovery or
// logout actions. Treating this host as logged out also prevents failed local
// unlock attempts from escalating to the account data-deletion policy.
class GalleryLockScreenHost implements LockScreenHost {
  const GalleryLockScreenHost();

  static final _policy = lock.lockPolicy(legacyPhotos: true);

  @override
  LockPolicy get lockPolicy => _policy;

  @override
  LockScreenData get lockScreenData => const LockScreenData();

  @override
  bool isLoggedIn() => false;

  @override
  Future<void> logout() async {
    throw StateError("The local gallery has no account to log out of");
  }
}
