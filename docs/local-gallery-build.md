# Android gallery build

## Current status

The `gallery` Android flavor is implemented. It has a separate install identity:

| Build | Application ID | Launcher name |
| --- | --- | --- |
| Gallery debug | `com.ente.gallery.debug` | Ente Gallery |
| Gallery release | `com.ente.gallery` | Ente Gallery |

The Kotlin namespace remains `io.ente.photos`; that identifies compiled classes,
not the installed application. Existing activities, widget classes and platform
channels still use that namespace. Launcher aliases and file-provider
authorities use the application ID, so each installed app has its own names.

The gallery manifest excludes Ente account/public-album links, web associations
and incoming backup intents. Image/video viewing, picking, camera review and
explicit outgoing sharing remain available. The fork also opts out of the
upstream APK updater, including the debug-build fallback.

The source now also enters the local gallery directly and removes account
navigation from home, settings, search, notifications and widget configuration.
Phase 3 removes cloud startup/sync and telemetry, blocks legacy HTTP clients,
and isolates public asset downloads. ML now starts automatically with a Wi-Fi
policy; music and place-name downloads retain explicit opt-ins. See
[the implementation plan](local-gallery-plan.md) for the boundaries and pending
device verification. The obsolete phase 2 APK and its generated app build
outputs were removed to reclaim space during local-organization testing. There
is now a newer folders-only APK; see the review-fixes record below. The Pixel 10
installation record refers to the previous build.

The repository has also been pruned to the gallery and its required shared
packages. `gallery` is now the only Android application flavor. The reduced
workspace resolves offline with its lockfiles, and its gallery-only Rust/Dart
binding generator has run successfully.

## Toolchain

Use the versions already pinned by upstream:

- Flutter **3.47.8**, including its bundled Dart SDK. Archive checksums and the
  matching Flutter commit are in `../.github/actions/setup-flutter/action.yml`.
- Java **17**.
- Android SDK platform **36** and NDK **28.2.13676358**, configured in
  `../mobile/gradle/ente-android.gradle`.
- Rust with the `aarch64-linux-android` target; this machine has Rust 1.99.0.
- `cargo-expand` **1.0.129** for Flutter/Rust binding generation.
- Android SDK command-line tools (`sdkmanager`, `apkanalyzer`) and `adb`.
- Python 3 for checking the assembled manifest.

Plan for 40 GB of free working space for a fresh tool installation, caches,
Rust compilation and Android outputs; actual usage depends on existing caches.
The first build exhausted roughly 29 GB, so the earlier 20 GB estimate was too low.
The initial attempt was blocked with only about 4–5 GB free and no Flutter on
PATH. The user then freed space, and installation resumed. Flutter 3.47.8 is installed
in `/private/tmp/ente-gallery-toolchain/flutter`; existing user files were not deleted.

On this Mac, after installing Flutter, configure the shell (replace the Flutter
path with its actual installation directory):

```sh
export FLUTTER_ROOT="/path/to/flutter"
export PUB_CACHE="/private/tmp/ente-gallery-toolchain/pub-cache"
export CARGO_PROFILE_DEV_DEBUG=0
export ANDROID_HOME="$HOME/Library/Android/sdk"
export JAVA_HOME="$(/usr/libexec/java_home -v 17)"
export PATH="$FLUTTER_ROOT/bin:$HOME/.cargo/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"

sdkmanager "platforms;android-36" "ndk;28.2.13676358"
rustup target add aarch64-linux-android
flutter doctor -v
```

Use the repository-pinned Flutter archive and verify its SHA-256 before
extracting it. Avoid upgrading dependencies to work around a different local
Flutter version. SDK licenses must be accepted through the usual Android SDK
tools if they are not already present.

## Build

From the repository root:

```sh
# Fork with the new Android identity.
bash mobile/apps/photos/scripts/build_android_gallery.sh gallery
```

The helper checks Flutter, SDK and NDK versions, resolves the workspace with
`flutter pub get --enforce-lockfile`, generates localizations with
`flutter gen-l10n` in `mobile/packages/strings`, runs `cargo codegen frb photos`, and builds
an ARM64 debug APK. Photos code generation also emits shared value types. It no
longer builds or emits upstream iOS notification bindings or other app bindings.
No release keystore is needed for this debug build.

A pristine baseline requires a separate checkout of upstream commit
`4ffdf265fee174f74e9c9880a52bc988b46d454b`, with the same dependency and binding
generation steps, followed by `flutter build apk --debug --flavor independent`.
The helper no longer calls the current source an upstream baseline, since
phase 2 changes the Photos source shared by all flavors.

Gallery output:
`../mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk`.
The helper uses `apkanalyzer` to extract the built manifest and checks install
identity, launcher aliases, media entry points, provider authorities and absence
of upstream link/backup registrations. This includes dependency manifests.

After dependency resolution and code generation, run the Gallery checks from
the repository root. The script uses `jq` to find workspace members with tests.
The native tests use the host Photos bridge. On macOS, use
`libente_photos_frb.dylib` in place of the Linux library below.

```sh
(cd rust && cargo build --locked -p ente-photos-frb --features flutter)
export ENTE_PHOTOS_FRB_LIBRARY="$PWD/rust/target/debug/libente_photos_frb.so"
cd mobile/apps/photos
scripts/test_gallery.sh
scripts/test_gallery.sh --test-randomize-ordering-seed=31
cd android
./gradlew :ente_photos_platform:testDebugUnitTest :media_extension:testDebugUnitTest :native_video_editor:testDebugUnitTest
```

## Device verification

When switching modes, let Flutter regenerate the Android plugin list. Using
`--no-pub` after a debug build can leave test-only plugins in the release
registrant. Build one mode at a time from `mobile/apps/photos`. Release
requires the signing environment variables in `android/app/build.gradle`.

```sh
flutter build apk --profile --flavor gallery --target-platform android-arm64
flutter build apk --release --flavor gallery --target-platform android-arm64
```

Run the startup and scrolling benchmarks from `mobile/apps/photos` on a
disposable device with enough media to scroll. Grant media access to the
profile installation (`com.ente.gallery`) first. Use the same device, fixture
and indexing state for each comparison. Startup measures from Dart launch
until the first visible decoded thumbnail. The driver saves the timeline,
summary and fixture metrics in `build/`.

```sh
scripts/app_init_perf_test.sh -d DEVICE_ID
scripts/gallery_scroll_perf_test.sh -d DEVICE_ID
```

Use a test device or emulator containing sample photos and videos. Install the
gallery APK alongside Ente Photos and verify both application IDs are present:

```sh
adb install -r mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk
adb shell pm list packages com.ente.gallery
adb shell am start -n com.ente.gallery.debug/io.ente.photos.MainActivity
```

First launch should go directly to the photo-permission page. Test denied,
limited and full access, return from system settings, then check timeline, folders, photo/video viewing, picker, camera review,
outgoing sharing, app lock, icon switching, and relaunch. Confirm only one
gallery launcher icon is enabled and opening an Ente account link does not
launch the gallery fork. Back from onboarding must not reveal a login page.
On eligible devices, check that automatic ML downloads wait for Wi-Fi by
default, mobile data requires opt-in and disabling ML survives a restart.

## Verification record

- Shell syntax and initial missing-tool error path checked.
- Source XML parsed and gallery release/debug app manifests merged using cached
  Android manifest-merger 31.12.2. Checked one enabled launcher, scoped icon
  aliases, preserved activity/widget classes and absence of Ente link/backup
  registrations. Upstream independent-debug manifest also merged successfully.
- Merged the local media-extension provider too and verified its authority uses
  the gallery install ID. Negative checks rejected an upstream application ID,
  a provider collision, an Ente account link and a duplicate launcher.
- These app-only merges do not replace building with the repository's pinned
  Android Gradle plugin 8.12.1 and all Flutter dependency manifests.
- Repeated app-manifest merges after phase 2 and verified the memory widget is
  retained while cloud album/people receivers are absent.
- The ARM64 gallery debug APK built successfully on 2026-12-04. The manifest
  extracted from the actual APK passed the checker, including dependency
  manifests and absence of Firebase initialization/push components.
- APK ZIP integrity passed. All 20 packaged native libraries use `arm64-v8a`,
  including Flutter, the Photos Rust bridge and ONNX Runtime.
- `apksigner verify --verbose` passed with an APK Signature Scheme v2 signature.
- Device testing requires a connected Android device or emulator; neither was
  available during this pass.

Previously validated **phase 2** APK (subsequently removed): `mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk`
(291.4 MiB). SHA-256:
`1eb5e1641679f7fa5ea752a3456ea5cc35b23e5f7a7c978b3b70fc9f576f05ea`.

A new native library and APK are required for the current source. The old APK
was removed along with obsolete app intermediates, recovering about 3 GB.

Tool setup on 2026-12-04: Flutter archive SHA-256 verified against the repository
pin; NDK 28.2.13676358 installed; Rust binding generator compiled successfully
with debug symbols disabled to reduce disk usage. The Android Rust target is
already installed. No Android device was attached during the initial check.
The Flutter/Dart CLI has analytics disabled. Dependency resolution uses the
separate temporary cache shown above; no shell profile was changed.

Phase 2 validation:

- Dart 3.13.7 parsed/formatted all 33 changed Dart files. App analysis completed
  with no issues after removing obsolete imports.
- 37 distinct focused Flutter tests passed for app/update identity, fixed local mode and
  download defaults, settings search, app-lock host, local media/notification
  routes, header controls, local deletion and the device picker. Existing gallery
  layout and memories-audio preference tests also passed.
- The preference regression caught upstream's map default being enabled; it is
  now disabled until the user chooses to enable it.
- Account/cloud-picker and cloud-deletion UI tests were retired with those
  navigation paths; local picker/deletion regressions remain.

Android integration fixes found by the first build:

- Added `gallery` → `independent` matching fallback for `ente_install_source`.
- Made ABI selection follow Flutter's `target-platform` property for both device
  and emulator builds; direct Gradle builds default to ARM64.
- Removed upstream `google-services.json` and its Gradle plugin, along with the
  push startup callback and manifest Firebase auto-initialization/push entries.
  No replacement Firebase project is needed for this local app.
- Android plugin builds additionally installed SDK platforms 33, 34 and 35.
- The completed host Rust code-generation build cache was cleared to recover
  about 2 GB; generated Dart/Swift bindings remain available.
- Packaging later exhausted disk space. The temporary Flutter SDK's unused
  iOS/macOS release/web caches and completed Rust compiler intermediates were
  removed, preserving generated bindings and the compiled ARM64 JNI library.
  Packaging resumed with Gradle's `:app:assembleGalleryDebug`, the same Flutter
  target and Dart define, and
  `-x :ente_photos_frb:cargokitCargoBuildEnte_photos_frbDebug` to reuse that library.
  No Rust source changed between compilation and packaging. This was a recovery
  step for this build; normal fresh builds should use the helper above with
  sufficient space. Rust compiler caches will be rebuilt on the next full build.

## Phase 3 verification and remaining build work

- Photos and shared logging pass Dart analysis. The focused Flutter suites pass
  55 distinct tests across the phase 3 runs, including the new download/network
  and native-playback source policies.
- All 42 `ente-assets` Rust tests pass. They exercise actual local HTTP servers,
  including redirect rejection, resume/cancel, checksums and storage errors.
- The Photos Flutter plugin graph contains neither Firebase nor Sentry. Both
  app-only manifest merges pass the updated checker, which rejects telemetry
  providers and Sentry DSNs as well as cloud entry points. These merges exclude
  dependency manifests and do not replace checking a newly packaged APK.
- Native ML end-to-end compilation exhausted disk space before tests could run.
  No fresh phase 3 APK has been built. Temporary failed compiler outputs were
  removed; source, logs and the previous APK were preserved.
- Once at least 10 GB of additional working space is available with the existing
  toolchain, rerun the native ML test below, then the Android build helper.
  Recheck free space between them; a fresh toolchain still needs the larger
  allowance noted above.

Native ML regression (from `rust/`, requires public model/test-fixture downloads):

```sh
CARGO_PROFILE_DEV_DEBUG=0 CARGO_PROFILE_TEST_DEBUG=0 CARGO_INCREMENTAL=0 \
  CARGO_BUILD_JOBS=4 CARGO_TARGET_DIR=/private/tmp/ente-gallery-rust-check \
  cargo test --locked -p ente-ml --features ml-assets --test ml_indexing
```

The ONNX runtime initialization changed in this phase. Do not reuse the previous
ARM64 JNI library or skip the Cargo build task when making the next APK. After
packaging, rerun the manifest checker on `apkanalyzer manifest print`, APK
signature/ZIP/ABI checks, then install on a device for offline and traffic tests.

## Repository-pruning verification

The reduced tree now contains 36 Flutter workspace members (plus the Photos
Rust builder) and 19 Rust members. Offline locked dependency resolution passes.
The lockfiles lost 50 Flutter package versions and 443 Rust package versions,
with no version upgrades. The Photos cast plugin and unused networking adapters
were removed; shared packages still have some generic HTTP dependencies.

On 2026-12-04:

- The gallery-only Rust generator passed `cargo check` and ran end to end with
  `cargo run --offline --locked -p codegen -- frb photos`. Dart build_runner
  regenerated the bindings successfully without any deleted product directory.
- Photos and shared logging pass Dart analysis. All **68** tests in
  `mobile/apps/photos/scripts/test_gallery.sh` pass after pruning, including
  local memory playback/overlays, ML consent, app lock, picker, deletion and
  network policy. Local memory/consent tests were retained while obsolete cloud
  screen tests were removed.
- All **42** Rust asset-transfer tests pass against the reduced workspace.
- `python3 tool/check_gallery_repo.py` passes, checking local import paths,
  required workspace members and telemetry-plugin absence. Shell scripts,
  workflow YAML and changed Rust source formatting were also checked.
- Gradle's real `processGalleryDebugMainManifest` merge and the gallery manifest
  checker pass with the retained plugin manifests. Direct Gradle calls need
  `-Ptarget-platform=android-arm64` and
  `-Pdart-defines=Y3JvbmV0SHR0cE5vUGxheT10cnVl`, equivalent to the build helper's
  ARM64 target and `--dart-define=cronetHttpNoPlay=true`. These select the
  intended Flutter engine and avoid Play Services Cronet. The reduced Android
  graph required fetching its newly selected AndroidX tracing artifact.

The new `.github/workflows/gallery.yml` performs generation, source checks,
focused tests, native ML tests and an ARM64 debug APK build. It has no publishing
or production-signing steps. The workflow has not been run on GitHub yet.

A full APK from the pruned source, native ML golden tests and device/traffic
checks remain pending. The older phase 2 APK is still obsolete.

## Local favorites and albums (previous prototype)

The local organization source is implemented. The focused suite now includes
SQLite persistence, media identity/access, album dialogs, local picker membership,
viewer hearts and bulk favorites. The Android media plugin compiles offline with
the existing SDK, and the real dependency-inclusive gallery manifest still passes
its identity and telemetry checks. Source analysis and repository import checks
pass alongside these regressions. Validation on 2026-12-04 covered 97 distinct
focused tests: the 94-test gallery suite passed, then the 29 organization/media
tests passed after adding three further regressions. No source changes to native
ML were made in this phase.

Device validation remains required for MediaStore provider behavior: favorite an
image and a video, create and rename an album, add the same image to two albums,
remove it from one, delete the other album, and check that both originals survive.
Repeat after force-stop/relaunch, restricted photo access, SD-card removal (where
available), trash/restore and editing. Android 11+ preserves organization for an
in-place edit; older Android fingerprints changed bytes as a new identity.

The Albums tab searches local album names. Global search's cloud-album section,
archive and local person naming remain future work. Favorites and album membership
are app-private local metadata and are not written into the media files.

The current native library and APK have now been rebuilt and installed (below).
Full device feature tests and traffic verification remain pending.

## Pixel 10 installation — 2026-12-04

- Built the current `galleryDebug` ARM64 APK and installed it on the attached
  Pixel 10 running Android 17 with `adb install -r`.
- Installed package: `com.ente.gallery.debug`; launcher name: Ente Gallery;
  version `1.3.72-debug`, version code `2158`, minimum SDK 26, target SDK 36.
- APK: `mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk`.
  Size: 282.9 MiB. SHA-256: `24241916e533a2bb9e4fd9345bfc89f0d7e028eaa90dfc249114e6be1f3dc1b9`.
- Packaged manifest and APK Signature Scheme v2 verification passed. ZIP integrity
  and ARM64-only native libraries passed. The packaged Rust library's code/data
  sections match the fresh JNI output after Android strips symbols.
- The native Rust library was rebuilt from the current sources with telemetry
  disabled. To fit internal storage, build stages ran separately: compile JNI,
  record source/library hashes, remove finished Rust compiler intermediates,
  then assemble the APK while excluding that already-completed Cargo task.
  Rust sources stayed unchanged between those stages. No older JNI was reused.
- macOS denied writes to the external SSD; this build used internal storage.
  Gradle fetched missing AndroidX test-runner metadata for the debug build.
- Cold launch completed successfully in about 3.7 seconds. App initialization,
  ML service initialization and compute-controller initialization completed, and
  the process remained running without an unhandled exception in its startup log.
- Photo permission has not been granted. No personal media was opened or modified.
  The user can choose access in the app. Favorites/albums with real media,
  permission changes, trash/restore, offline ML and device network behavior still
  require functional verification; installation/startup alone do not prove them.


## Folders and automatic ML — 2026-12-05

This earlier build is superseded by the folder-management build below.

This APK supersedes the installed 2026-12-04 prototype. Per the user's request,
it was built but **not installed**; there was no connected device for functional
testing. The previous Pixel 10 startup result does not cover this update.

- Folders replace virtual albums in the main UI and file actions. Create, Move,
  Copy and Add via the device picker operate on physical files. Favorites remain
  a local smart view. There is no virtual-album conversion flow.
- Database v2 removes obsolete virtual-album bookkeeping without changing media
  or favorite identity records. A regression test exercises an actual v1-to-v2
  SQLite migration and verifies preserved favorites.
- ML starts automatically. Models download over Wi-Fi/Ethernet unless mobile
  data is enabled in Settings. Downloads cancel on disallowed connectivity or
  disabling ML, verify pinned sizes/hashes, and publish complete cache directories.
  Offline launches reuse cached models; background engines do not start downloads.
- Android/Kotlin compilation and the final ARM64 debug build passed. The unchanged
  Rust JNI from the previous source-verified build was reused; its packaged code
  and data sections still match that build's hashes. No Rust sources changed.
- Final Flutter analysis: no issues. Focused regression suite: **106 tests passed**.
  Source-graph validation and `git diff --check` passed.
- Packaged manifest check, APK v2 signature verification, ZIP integrity and
  ARM64-only native ABI verification passed.
- APK: `mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk`.
- Size: 343.7 MiB. SHA-256: `095c1b73e4218133ee8e9cdaf19bffdde8a186d3e1204adb26f6bedf62c65886`.

Device follow-up remains necessary for actual folder creation, Android write
permission approval/cancellation, same-volume move identity, collision copies,
selected-photo access, model download handoffs, offline inference and traffic
capture. New folder mutations require Android 11+. Folder rename/delete and
cross-volume Move are not included; cross-volume copies can be requested, with
provider failures reported per file. The physical media provider owns the final
behavior, which unit/channel tests cannot certify without a device.


## Folder rename/delete and cross-volume moves — 2026-12-05

This build is superseded by the Memories/UI build below. It was built but
**not installed or device-tested**, following
the user's instruction to finish code and APK without the disconnected device.

Implemented behavior:

- Folder menus provide Rename and Delete, including nested media directories.
  Full photo/video read access and a matching before/after permission snapshot are
  required. Non-media, hidden/unindexed or inaccessible contents and symbolic links
  block the entire folder operation. Top-level system and Android app directories
  are protected. Renaming folders containing pending/trashed media is blocked.
- Delete uses Android Trash. Empty directories are removed; directories retaining
  trashed media stay on disk for restoration. This is not permanent deletion.
- Create selects a connected storage volume. Cross-volume moves use original bytes
  (requesting Android media-location access when necessary), pending publication,
  flush/readback SHA-256 verification, durable recovery receipts, and a final
  source/destination check before deleting the original. Transfers also request
  original media format on Android 12+ to avoid video transcoding; see the
  [Android API contract](https://developer.android.com/reference/android/provider/MediaStore#EXTRA_ACCEPT_ORIGINAL_MEDIA_FORMAT).
  Unfinished copies and
  originals are retained, reported, and can be retried without duplicating the
  recorded destination. Recovery never deletes an existing original automatically.
- Same-volume moves and folder rename retain MediaStore IDs. Cross-volume moves
  get new IDs; local Favorites transfer through validated, idempotent receipts.
  ML indexes the destination under its new identity. SQLite migration v3 adds only
  receipt bookkeeping, retaining Favorites and leaving device media untouched.

Validation:

- Flutter analysis reports no issues; **124 Flutter tests passed**. The six new
  widget tests exercise deletion confirmation/cancellation, rename and its preflight
  failure, partial-result handling, and selecting an SD-card destination. Service
  tests cover partial operations, retained copies and Favorites recovery.
- **21 Kotlin unit tests passed** via `./gradlew :ente_photos_platform:testDebugUnitTest`.
  These cover copy/deletion ordering, checksum failures, changed/disconnected
  sources or destinations, recovery after deletion, journal failure, retry without
  recopying, nested inventories, hidden files, symlinks and safe empty-directory
  cleanup. The CI workflow now runs these tests.
- Source-graph validation and `git diff --check` passed.
- `:app:assembleGalleryDebug` passed for ARM64 with `cronetHttpNoPlay=true`.
  The unchanged source-verified Rust JNI was reused by excluding only
  `:ente_photos_frb:cargokitCargoBuildEnte_photos_frbDebug`. Packaged native code/data
  sections still match the previous verified source build. No Rust source changed.
  Missing temporary Flutter files were restored from the checksum-verified pinned
  archive before the final build; Flutter commit and Dart version match the pins.
- APK ZIP integrity, ARM64-only native ABI, new folder/move classes, manifest
  isolation and APK signature checks passed.
- APK: `mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk`.
- Size: 360,397,586 bytes (343.7 MiB).
- SHA-256: `00b153d8389d2bac63988f8acb50960874ca3cfad44613d1ae41db00fc3f45fb`.

Device follow-up is still required for Android permission approval/cancellation,
nested-folder rename and trash/restore, full versus selected photo access, and
actual internal-storage/SD-card moves. Use disposable sample images/videos to
exercise low space, unplugging storage mid-transfer, killing/restarting the app,
retry after deletion refusal, and Favorites recovery. Verify EXIF/video metadata
and original byte hashes. Provider-specific filesystem and MediaStore behavior
cannot be certified by JVM or mocked channel tests. Earlier ML inference and
network-capture gaps also remain. No connected-device test is claimed for this APK.

## Memories startup and existing Ente UI — 2026-12-05

This build is superseded by the folder transfer/date fixes below. It was built
but **not installed or device-tested**.

- Reused the original simple/smart memory computations, cache format, first-import
  upgrade and persistent 90% initial-refresh eligibility. Regular cards load
  independently of Memory Lane. Empty results are retried as local import batches
  arrive, and the existing clustering/cache pipeline runs when indexing reaches
  the initial-refresh threshold instead of waiting for the whole ML run.
- Replaced custom folder forms, confirmations, pickers, progress and feedback with
  existing Ente components. Folder and Favorites galleries use the existing gallery
  app bar. Folder tiles use upstream grid/list widgets with `ThumbnailWidget`
  covers and the exact `NoThumbnailWidget` placeholder used by albums. The physical
  folder model and operations are unchanged.
- Flutter analysis: no issues. Gallery regression suite: **136 tests passed**,
  including existing memory-cache validation and new 90% threshold coverage.
  All four folder layout tests passed again after adding actual thumbnail rendering
  and reusing the album placeholder. Light/dark layouts at 1.7x text scale were
  rendered and inspected; these use test images, not real-device media.
- Source-graph validation and `git diff --check` passed. ARM64 debug assembly,
  manifest isolation, APK v2 signature, ZIP integrity and native ABI checks passed.
  The unchanged Rust library's packaged code/data sections match the previous
  source-verified build. Native folder code was not changed in this update; its
  preceding 21-test validation remains applicable.
- APK: `mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk`.
- Size: 360,403,047 bytes (343.7 MiB).
- SHA-256: `df08df30ae5fefd16017adca67903f2f0a18c3c5af1c746bebc0084aecefdf9d`.

Real-device cold-start timing, first-library import and the refresh during an
actual ML run still need verification. Previously listed Android permission,
storage-transfer and network-capture checks remain pending.

## Folder transfer and date consistency — 2026-12-05

This APK is superseded by the review fixes below. It was built but
**not installed or device-tested**.

- Copy now uses the original-byte stream, including embedded GPS metadata and
  original video format. Android media-location permission is requested when
  needed; denial does not fall back to a redacted copy or change any files.
  The existing size, SHA-256 readback and pending-publication checks are reused.
- Destination preflight validates the entire selection and writable volume.
  DCIM/Pictures use the image/video collections, Movies accepts videos, and
  Download/Documents use MediaStore.Files. Unsupported destinations are disabled
  in the existing picker and checked again by native transfer code. Rename checks
  destination paths before starting too. No broad storage permission was added.
- Folder covers use the local index's Ente creation dates. Files not yet indexed
  use the existing asset-date resolver with the same Android timestamp inputs as
  photo_manager. Folder modification dates remain separate, and the existing
  menu and device-folder sorter expose Newest and Last updated independently.
  Covers and empty placeholders still use the existing Ente widgets.
- Static analysis: no issues. **144 Flutter tests and 26 Kotlin tests passed**.
  Added coverage includes original-access policy and refusal, destination/media
  compatibility, disabled picker choices, indexed/fallback cover dates, batched
  SQLite lookup, and distinct/reversed date sorting. Existing folder layout,
  transfer recovery, Favorites, memory and ML regression tests remain passing.
- Source-graph validation and `git diff --check` passed. ARM64 debug assembly,
  manifest isolation, APK v2 signature, ZIP integrity and native ABI checks passed.
  The new destination-policy class and channel entry point are in the APK.
  Only the unchanged Rust compilation task was skipped; packaged Rust code/data
  sections match the previous source-verified build.
- APK: `mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk`.
- Size: 360,408,583 bytes (343.7 MiB).
- SHA-256: `2beaaf82b9e5c72a2d748b84cb2270ad52c3c225201501b9ba9b979b467d7dc2`.

Device follow-up should verify original byte/EXIF preservation when Copy's media
location request is accepted or denied, image/video transfers to Download and
Documents, blocked mixed selections targeting Movies, and writable/read-only SD
cards. The existing rename, trash/restore, cross-volume interruption and recovery
checks remain pending, along with earlier memory/ML/network device checks.

## Review fixes, reuse and build cleanup — 2026-12-05

This build was superseded on 2026-12-18.

- Removed the duplicate Dart model installer/catalog and reused Rust AssetStore,
  preload progress, checksum verification, staging and resumable downloads. OCR,
  indexing and text models share cancelable connection/settings policy. Inference
  only uses published models, including while offline.
- Fixed the empty simple-memory reload/event loop and the retained ML fixture
  lock path. Explicit invalidation still refreshes empty memories.
- Folder/Favorites pages and the folder section reuse the existing device-folder
  page/sliver, selection and covers. Refreshes debounce and coalesce; bounded SQL
  loading shares a native date snapshot and only hydrates the requested fallback
  page. Folder/Favorites controls use localized strings.
- Unowned moves/renames into Download/Documents reuse verified copy/delete with
  Favorites recovery receipts, even on the same volume. Copies preserve filesystem
  timestamps before publication; preflight/permission lookups use batched queries.
- **145 Flutter tests, 27 Kotlin tests, 43 Rust asset tests and 22 ML/OCR asset
  tests passed.** App Dart analysis, Rust formatting, source-graph validation and
  diff whitespace checks passed. Tests include the empty-memory event loop,
  download revocation/races, folder refresh bursts, bounded SQL/native loading,
  scoped-storage routing and existing transfer recovery cases.
- Regenerated bindings with the pinned Flutter Rust Bridge 2.13.0 generator,
  ran build_runner and localization generation, and compiled the generated Rust
  bindings with the `flutter` feature. The full ARM64 debug build then compiled
  Rust again for Android; no native build task was skipped or old library reused.
- Removed obsolete Android/Flutter intermediates, failed build leftovers and
  completed host-only Rust caches. Kept source, generated bindings and the old APK
  until the replacement passed verification. SDKs and unrelated global caches
  were retained. Additional disk space became available during validation.
- APK manifest isolation, v2 signature, ZIP integrity and ARM64-only native
  library checks passed. The APK has the same native-library inventory as its
  predecessor and includes the freshly built Photos Rust library.
- APK: `mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk`.
- Size: 296,742,011 bytes (283.0 MiB).
- SHA-256: `fd553bf43edc59146076b7a4e980f93829105b81d00b23f39dff7afadb4aa075`.

Full model inference/golden tests and connected-device checks remain pending.
Verify Android permission approvals/cancellation, same-volume Download/Documents
moves/renames, post-scan dates for undated copies, SD-card interruptions/recovery,
and actual memory/ML timing and network behavior. JVM/channel tests cannot verify
MediaStore provider behavior. No changes were committed.

## Local gallery verification

The 2026-12-20 build passed manifest, v2 signature and ZIP
integrity checks. It contains 13 ARM64 libraries, including the rebuilt
Photos Rust library and Rive. The build used `CARGO_PROFILE_DEV_DEBUG=0` and
`CARGO_INCREMENTAL=0` to limit temporary disk use.

- `mobile/apps/photos/build/app/outputs/flutter-apk/app-gallery-debug.apk` is 322,218,387 bytes.
- SHA-256 `ed9b9cb72d97607d014e3634ccf3ae23b8e85f27a21273354c6aa202ff7a6801`
- 754 Flutter app, platform and panorama tests passed using the existing
  host bridge. All 15 lock-screen tests also passed.
- Dart analysis, the repository dependency check and all 36 Kotlin tests passed.
- Rust passed 607 Photos library tests, 13 bridge tests, 43 asset tests,
  five lock tests and the ML comparison against the Python reference results.
- The APK includes the disabled People widget resources and omits Albums widget
  resources. Only the Memories receiver is registered.
- The app tests cover Rituals, stale location edits, active search, manual tags
  across moves, hidden people in cached memories and revoked widget access.
  Regression tests cover interrupted imports, reused media IDs, overlapping
  People edits, interrupted face removals, background changes and late EXIF data.
- Play Billing and exact alarm permissions are absent from the packaged manifest.

If the Rive setup marker survives a cache cleanup but `librive_native.so` is
missing from the APK, run `dart run rive_native:setup --clean --platform android`
in `mobile/apps/photos` and rebuild. The macOS widget tests used the fallback
illustration because the macOS Rive library was unavailable.

Earlier Rust runs passed 43 asset tests, 22 ML and OCR
asset tests and the indexing comparison against Ente's Python reference
outputs. A separate check reopened the cached place dataset offline.

Device checks remain for Favorites on Android 8–10, MediaStore permissions,
cross-volume moves, folder slideshows, ritual reminder delivery, person and
place editing against a real photo library, and ML network changes.
Check that a photo restored in a different gallery is skipped when emptying Trash.
