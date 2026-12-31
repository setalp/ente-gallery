# Local Android gallery implementation plan

Prepared on 2026-12-04 from upstream `ente/ente:main` at
`d3cc00af15b4af7ac6186cadc4c86f70cc07d9c9`.

## Scope and current state

- Android first, preserving Ente Photos' gallery design and interaction patterns.
- Photos, EXIF, organization metadata, face labels and embeddings stay on-device.
- ML is enabled automatically, with Wi-Fi/Ethernet model downloads by default.
  Mobile data and disabling ML are explicit settings. Photos and metadata never
  upload; music and place-name downloads retain their independent opt-ins.
- Move relocates originals between device folders. Copy creates additional files.
  Favorites are a live view of local files.
- Search includes People, Locations and folder-based Rituals. Naming a face
  group makes it available for manual tagging, group merges and Memories.
  The “This is me” setting is local. A custom location uses an existing
  geotagged photo and a radius, independently of city downloads.
- On Android 11 and later, Rituals count capture dates in a chosen device
  folder on selected weekdays. Deleting the ritual leaves the folder intact.
  Optional reminders open the folder. Renames in Gallery update the link.
- No account, backup subscription, cloud sync, collaborative albums or public links.
- Retain ordinary Android intents for opening, picking and explicitly sharing
  local files with another app.
- Preserve the upstream license and attribution.

The existing `setalp/ente` fork was cloned directly into this workspace and renamed
to `setalp/ente-gallery`. `origin` points to that fork; `upstream` points to `ente/ente`. The local working branch is
`codex/local-gallery`.

The user synchronized the fork through GitHub, discarding the 17 Ensu commits
from `main` without creating a backup branch. On 2026-12-04, both remote `main`
branches were verified at `4ffdf265fee174f74e9c9880a52bc988b46d454b`.
Local `main` and `codex/local-gallery` were then updated to that same commit.
The gallery branch advanced by a fast-forward; this plan was preserved.

Current update (2026-12-05): automatic local ML, physical folders, folder
rename/delete and verified cross-volume moves are implemented.
The user explicitly removed the virtual-album concept and declined a conversion
path. The v2 organization database removes only virtual-album bookkeeping and
preserves favorites and identity records for favorite files. There is no media
migration. Database v3 records applied move receipts so cross-volume Favorites
recovery is idempotent. Static analysis passes, along with 144 Flutter tests and
26 native safety tests. The latest APK validation is recorded in the build notes.
The user requested the APK only; this update is not installed or device-tested.

Memories and UI follow-up (2026-12-05): retained the upstream memory algorithms,
cache format, deferred first-import upgrade and 90% initial-refresh threshold.
The strip now displays regular memories independently of Memory Lane; an empty
strip retries the existing simple-memory calculation as local scan batches arrive.
Indexing checks the existing initial-refresh predicate between committed chunks
(at most once every 15 seconds) and reuses clustering/cache computation when ready.
There is no replacement scheduling framework or memory engine.

Folder forms, confirmations, pickers, progress and feedback now compose existing
Ente bottom sheets, text inputs, menus, buttons, loading and toast components.
Folder/Favorites pages use the existing gallery app bar. Folder grid/list views
reuse upstream device-folder tiles, which share the album design, with local
photo/video covers via `ThumbnailWidget` and the same `NoThumbnailWidget` used by
albums for empty folders. Tests exercise the actual cover renderer and shared
placeholder in light/dark themes and at larger text sizes. Real-device memory
timing, inference and Android folder operations remain unverified for this APK.

Folder transfer/date fixes (2026-12-05): Copy now uses the same original-byte
read path as cross-volume Move, including media-location permission and original
video format. Permission refusal stops before writes. Destination validation uses
the selected media types and writable volume: DCIM/Pictures use typed MediaStore
collections, Movies accepts videos, and Download/Documents use MediaStore.Files.
Unsupported destinations are disabled in the existing picker and independently
rejected before native mutation. Folder covers use indexed Ente creation dates,
with the existing asset-date resolver as fallback. The existing device-collection
sorter and menu provide distinct Newest and Last updated ordering.

Review fixes and reuse (2026-12-05): removed the duplicate Dart model installer
and catalog in favor of the existing Rust AssetStore and preload path. A shared
cancelable download policy now covers OCR as well as indexing/search; inference
requires cached models. Empty simple-memory results are valid caches and no longer
cause a reload/event loop. The retained ML fixture loader points to its new path.
Folders/Favorites reuse the existing folder sliver and gallery page, debounce and
coalesce refreshes, and share bounded SQL loading with a lightweight native date
snapshot. Native preflight queries are batched. Unowned moves/renames targeting
MediaStore.Files use the existing verified copy/delete flow and Favorites receipts,
including on the same volume. Copies preserve filesystem timestamps before media
publication. Validation passes: 145 Flutter tests, 27 native safety tests, 43 Rust
asset tests, 22 ML/OCR asset tests, generated binding compilation and Dart analysis.
A fresh ARM64 APK includes these changes and its rebuilt Rust library; artifact
checks pass. See the build notes for details and remaining device checks.

The earlier phase notes below are historical; the current decisions above and
phase 4 below supersede their opt-in-ML and virtual-album behavior.

Preparation and code planning are complete. Phase 1 source changes are prepared:
the Android
`gallery` flavor, separate app identity, link isolation, upstream-update guard,
build helper and APK manifest checker are implemented. See
[the Android build notes](local-gallery-build.md) for commands and verification.
Phase 2 source changes are implemented: Photos now uses a fixed local mode,
direct permission onboarding, local navigation/settings and a local app-lock host.
The obsolete welcome and signup-promotion widgets have been deleted.
Phase 3 source changes remove cloud startup/sync and telemetry, deny legacy
network clients and require consent for optional asset downloads. Phase 5 now
removes unrelated products and proven-unused cloud source; the retained shared
dependencies and validation limits are recorded below.

After disk space became available, the pinned Flutter/NDK tools were installed
and Rust bindings generated. Dart analysis, 37 focused Flutter tests and the
ARM64 gallery debug APK build passed for phase 2. The manifest extracted from that APK
also passed identity, media entry-point and cloud-component checks. Device smoke
testing remains a validation gate; no Android device or emulator was connected.
Phase 3 has separate passing source checks and asset tests, described below.
Its native ML regression build ran out of disk space, so the existing APK does
not contain the new cloud/telemetry changes and must be rebuilt.

## What the source already provides

Gallery mode is substantial enough to use as the foundation. Upstream documents
device folders, the photo/video viewer, local face grouping, semantic search,
maps, memories and app lock in
[`docs/photos/getting-started/gallery-mode.md`](docs/photos/getting-started/gallery-mode.md).
The source also has local indexing and Android trash paths. These have been
inspected, not verified by running the app in this workspace.

Key implementation seams:

| Area | Source | Finding |
| --- | --- | --- |
| Mode and consent | `mobile/apps/photos/lib/settings/local_settings.dart`, `service_locator.dart` | Fixed local mode and local capabilities. ML defaults on, obeying a Wi-Fi/Ethernet download policy and a persistent off switch. Place-name and memory downloads retain opt-ins. |
| Startup and background work | `mobile/apps/photos/lib/main.dart` | Initializes local scanning, notifications, widgets, app lock and local ML with a persistent enabled setting. Cloud service startup and remote sync have been removed. |
| Navigation | `mobile/apps/photos/lib/ui/tabs/home_widget.dart`, `ui/home/grant_permissions_widget.dart` | Existing gallery onboarding and permissions can be retained; account handoff and promotions can be removed. |
| File identity | `mobile/apps/photos/lib/db/offline_files_db.dart` | Existing local-ID to integer-ID mapping supports the local ML store. Reuse this identity system instead of inventing uploaded IDs. |
| Favorites | `mobile/apps/photos/lib/services/local_organization/local_organization_service.dart` | Membership uses device media IDs with local identity checks. |
| People | `mobile/apps/photos/lib/services/machine_learning/face_ml/person/person_service.dart`, `ui/viewer/people/cluster_page.dart` | The local entity database stores names, preferences and manual photo assignments. Ente’s ML store keeps face groups and feedback. |
| Downloads | `mobile/apps/photos/lib/core/network/gallery_network_policy.dart`, `services/location_service.dart` | Default-deny HTTP; public model assets use exact allowlisted URLs, pinned hashes, connection-aware cancellation and atomic cache publication. Music and place-name downloads remain opt-in. |
| Maps | `mobile/apps/photos/lib/ui/map/tile/layers.dart` | Live tile providers and map navigation removed. File details display local EXIF coordinates; optional offline place search uses a complete dataset, never coordinate-based requests. |
| Diagnostics | `mobile/apps/photos/lib/main.dart`, `mobile/packages/logging/lib/super_logging.dart` | Local rotating logs only; Sentry transports/configuration and Firebase packages removed from Photos. ONNX runtime telemetry explicitly disabled. |

## Feature decisions

Effort assessments below are based on source inspection, not completed builds.

| Feature | Decision | Implementation cost / constraint |
| --- | --- | --- |
| Timeline, device folders, viewer, zoom, video, EXIF | Keep | Existing local paths. |
| Image/video editing and saving copies | Keep and verify | Reuse editor and native media paths; verify local files and Android permissions. |
| Delete/restore and Android media picker | Keep | Preserve system confirmation, cancellation and Android-version behavior. |
| Themes, app lock, local memories | Keep | Existing gallery paths; audit notification and optional music downloads. |
| Face grouping and semantic search | Keep | Existing local ML databases; automatic models on allowed connections and local-only results. |
| Favorites | Implemented | Local persistent membership, viewer action, bulk actions and a favorites view. |
| Physical folders | Implemented | Create, rename and trash folders; Move originals within/between volumes; Copy files. |
| Virtual albums and Uncategorized | Removed | No virtual memberships, conversion flow, or alternate album construct. |
| Archive | Implement with local metadata | Moderate: persist an archive flag and apply the same visibility policy to timeline, search and memories. |
| Name people | Implemented | Label a group, merge groups into a person, correct mistaken matches and tag photos manually. |
| Hide / secure vault | Remove from the first version | App-only hiding would not protect files visible to other gallery apps. A real vault adds separate storage, recovery and lifecycle work. App lock remains. |
| Home-screen widgets | Keep Memories | The People widget implementation is retained for future work and stays disabled. The Albums widget has been removed. |
| Map gallery and place search | Keep optional local place search; remove live maps | Download the full location dataset only after opt-in. Display EXIF coordinates locally; no map tile requests based on photo GPS. |
| Android share sheet | Keep | Explicit user export of selected local files. |
| Cloud sharing, public links, collaborators, comments, likes | Remove | Require remote services and are outside this app. |
| Accounts, payments, plans, referrals, backup/upload, cross-device metadata/ML sync, server settings | Remove | No local-gallery purpose. |
| Cloud-backed free-up-space | Remove | Without a remote copy, the original behavior cannot safely retain the user's library. |
| Cast, remote streaming, cloud downloads, account migration | Remove | Outside the local Android gallery scope. |

## Ordered implementation

### 1. Establish an Android build and separate app identity

Status: gallery debug APK built and its packaged manifest verified; device
verification pending. A pristine upstream APK baseline has not been built.

- Install/use the repository-pinned Flutter 3.47.8 and Android NDK
  28.2.13676358. Keep dependency versions pinned initially.
- Resolve the mobile workspace and generate Photos bindings with
  `cargo codegen frb photos` from `rust/`.
- Build an upstream debug APK and record its baseline before deleting code.
- Give the fork a distinct Android application ID and display name so it can
  coexist with Ente Photos. Audit native authorities, intent filters, widget
  references and icon aliases; changing only the Gradle ID is insufficient.
- Keep `main` aligned with upstream; make gallery changes on
  `codex/local-gallery`.

Exit: installable debug APK, gallery-mode permissions and browsing exercised on
an Android device/emulator. Local build and binding-generation commands recorded.

### 2. Make the account-free gallery the only entry path

Status: source implementation complete; Dart analysis, 37 focused Flutter tests,
Android APK compilation and packaged-manifest checks pass. Device verification
is pending.

Implemented:

- Fixed local mode even when old preferences contain `enteGallery`.
- Direct photo-permission onboarding, including return from system settings;
  no account landing page or back-navigation fallback into login.
- Local home/folder/search tabs; removed feed, cloud album filters, incoming
  album/account links and backup choices in file-opening intents.
- Timeline status and limited-access controls no longer open backup or account
  recovery screens; permissions are refreshed on app resume.
- Settings/search contain local controls only. Security exposes app lock;
  its host does not expose account recovery or destructive logout.
- Removed signup banners from the timeline, face groups and settings.
- ML has separate explicit consent and local-processing/model-download copy.
  Live map controls were subsequently removed in phase 3.
- Only Memories is registered in Gallery. The People provider and its resources
  remain available for future work. The Albums provider and resources are removed.
- Only local memory notification payloads navigate from the home screen.
- Help/About link to this fork, local logs and licenses with upstream attribution.

Phase 2 alone does not establish network isolation. Phase 3 implements those
source boundaries; device traffic verification is still required.


- Enter local-gallery onboarding on first launch; retain denied/limited media
  permission states and returning-user behavior.
- Remove welcome sign-in/signup, account handoff, get-started banners, enable-
  backup promotions and the feed/shared/received tabs.
- Keep the existing grid, folder browser, viewer, editor, search, memories,
  settings and lock-screen design.
- Replace account recovery/logout callbacks in lock and settings flows with
  appropriate local behavior.
- Remove account links from deep-link and external-intent routing, including
  settings-search entries and background callbacks.

Exit: first launch, relaunch, back navigation, media intent and settings flows
cannot navigate to an account screen.

### 3. Remove cloud execution and constrain downloads

Status: source implementation and focused Dart/Rust asset checks pass. Native
ML end-to-end tests, a fresh APK and device traffic verification remain pending.

Implemented:

- Foreground/background startup no longer initializes account, collection,
  uploader, remote sync, contacts, cloud memories/sharing or social services.
  Background scans run without a network requirement. Local scanning, memory
  notifications, app lock and local ML remain.
- Replaced remote feature flags with fixed local capabilities. Stale account
  preferences cannot enable a session, cloud flags or AI consent. Dart account
  accessors return no credentials; Rust account/session constructors are blocked.
- Legacy API/upload/download clients fail before socket creation. Default Dart
  HTTP is disabled in the main/background entry points and managed workers.
  Native video players accept local file/content sources only; removed the
  upstream network demo-video fallback.
- Removed Firebase push service/packages, Sentry SDK/transports/DSNs and remote
  diagnostic upload support from Photos and its shared logging dependency.
  Logging stays local. ONNX runtime initialization explicitly disables telemetry.
- Deleted live tile providers and map navigation. Local EXIF coordinates remain
  visible. Optional place search downloads a fixed, hash-pinned global dataset;
  photo coordinates and queries are processed locally.
- Added Optional downloads settings, off by default, for place names and
  memory music. AI retains its separate opt-in. Cached music works with
  new downloads disabled; consent changes prevent subsequent download requests.
- Static music requests allow only HTTPS GET/HEAD on approved hosts and
  paths, without bodies, arbitrary headers, query parameters or redirects.
  Rust asset downloads reject redirects except the single GitHub CDN hop needed
  for the pinned desktop ONNX runtime archive used in ML tests.

Validation on 2026-12-04:

- Dart analysis of Photos and shared logging passes; 55 distinct focused Flutter
  tests pass across the phase 3 runs, including network/consent/playback policy,
  memories, entry points, settings, app lock, picker and local deletion.
- All 42 Rust asset tests pass, including real HTTP flows for redirects,
  cancellation, partial/resumed transfers, hash verification and storage errors.
- The Photos plugin dependency graph contains no Firebase or Sentry plugins.
  App-only gallery release/debug manifest merges pass the strengthened checker.
- The native ML end-to-end build failed during compilation with ENOSPC; no ML
  golden tests ran in this phase. Fresh Android compilation and packaged-manifest
  inspection must follow after more space is available. The native library must
  be rebuilt because its telemetry initialization changed.

Limits: these checks are not a device network capture or an OS firewall. Test cold start, offline
playback, download consent/revocation and offline ML on a device before declaring
the network exit criterion met.

Exit: default launch and use make no network requests. Opt-in downloads transfer
only requested assets and ordinary transport data, with no photos, EXIF, file
names, embeddings or people metadata in requests.

### 4. Folders and local favorites

- `DeviceFoldersClient` and `FolderMediaService` enumerate physical folders by
  storage volume and relative path; matching names in different locations remain
  distinct. Newly created folders live in `Pictures/EnteGallery/<name>/`.
  Real empty directories there remain visible without fake media or album rows.
- The Folders tab supports grid/list views, search and sorting. The viewer and
  bulk menu offer Move and Copy. A folder's Add action uses the device picker
  followed by an explicit Move/Copy choice.
- Android 11+ scoped media writes retain system permission prompts. Cancellation
  changes no files. Per-file results keep failed selections available for retry.
  Same-volume moves normally retain MediaStore IDs, favorites and ML identity.
  Unowned moves into Download/Documents use verified copy/delete and recover
  Favorites through receipts; the new ID is reindexed. Copies receive new IDs.
  Name collisions get separate filenames.
- Copies are staged as pending media, streamed and size-checked before publication;
  unpublished failed copies are discarded without touching their originals. Copying across
  volumes is supported by the API. Cross-volume Move now uses the verified
  copy/delete flow described below. Unsupported media/path combinations are
  rejected before any writes; remaining provider errors are reported per file.
- Virtual-album screens, actions, membership services and models were removed.
  Database migration v2 drops the old album tables and preserves favorites.
  No conversion path and no automatic rearranging/copying of media remains.
- Favorites retain native identity checks against MediaStore ID reuse, persisted
  SQLite state, bulk actions and permission-loss handling. Same-ID moves retain
  favorites, while a new copy starts without a favorite flag.
- ML now defaults enabled. Explicit choices persist, and declined legacy prompts
  remain disabled. The foreground downloads fixed public models on allowed
  connections, verifies sizes and SHA-256 hashes, and atomically publishes model
  directories. Connectivity or settings changes cancel downloads; cold offline
  startup reuses published models. Background engines only consume cached models.
  Model readiness and new-media discovery restart indexing through existing
  battery/thermal/interaction controls. No photo or library metadata is sent.

Validation: Dart analysis, 124 Flutter tests, 21 native safety tests, Android Kotlin
compilation and the
ARM64 debug build pass. Tests cover migration preservation, permission loss,
identity replacement, cancellation/partial transfer results, Wi-Fi policy,
checksum failures, interrupted downloads, cold-cache behavior and the native/Dart
catalog parity. Packaged manifest, signature, ZIP, ABI and native-code identity
checks are recorded in the build notes. Device permission prompts, real MediaStore
moves/copies, ML inference and traffic capture are **not verified for this update**;
the user requested finishing the code and APK without a connected device.

Folder management extension (2026-12-05):

- Folder options offer Rename and Delete. Preflight inventories the entire subtree,
  including empty subfolders, and requires full image/video access. Storage roots,
  top-level system folders, Android app directories, links and unknown/inaccessible
  contents are rejected. Rename also rejects pending or trashed media.
- The preflight snapshot is checked again after all Android write-permission
  prompts. Permission batches stay within Android's 2,000-URI limit; cancellation
  before the operation leaves files unchanged. Changes during permission prompts
  require a fresh preview.
- Rename relocates each media row within the same volume, retaining IDs where
  scoped-storage grants allow in-place updates. Unowned Download/Documents rows
  use verified copy/delete with Favorites recovery. It preserves subfolder paths and removes only empty old
  directories. A local rename receipt allows retrying into the destination created
  by a partial operation; unrelated existing destinations are rejected.
- Delete moves visible images/videos, including nested contents, into Android
  Trash. Only empty directories are removed. A directory holding recoverable
  trashed files remains on disk; restored photos reappear in their original folder.
  It is not a permanent recursive filesystem deletion.
- Create includes a storage selector. Cross-volume Move requests original-media
  access when needed, writes a pending copy, flushes it, and verifies SHA-256 by
  reading it back. A durable receipt is saved before publication. Source identity,
  generation and bytes, plus destination identity and bytes, are checked again
  before removing the original. Android 12+ reads explicitly request the original
  format to prevent video transcoding. A denied deletion retains both files; retry reuses
  the recorded copy rather than making another. Changed files require review.
- Recovery never automatically deletes a surviving original. Completed receipts
  migrate Favorites to the verified new media ID and stay durable until SQLite
  commits and acknowledges them. Replaying a receipt cannot undo a later explicit
  unfavorite. Cross-volume moves receive new IDs and are reindexed for ML.
- Partial changes are reported with affected IDs, per-file errors and retained
  destination copies. Final folder checks failing after a storage disconnection
  preserve these outcomes. No broad storage-management permission was added.

Archive remains separate work. Android 10 and older retain
existing browsing; the folder mutation API reports its Android 11 requirement.

### 5. Reduce the repository and build graph

Status: unrelated products and unused source removed. Dependency resolution and
gallery-only binding generation pass from the reduced tree. Fresh APK and device
validation still depend on available disk space.

Implemented on 2026-12-04:

- Removed root Android/Apple products, Auth, Locker, Ensu, CLI, server, web,
  desktop, infrastructure, deployment scripts and unrelated documentation.
  Removed the Photos iOS host, obsolete app flavors and upstream release flows.
- Retained 36 Flutter workspace members plus the Photos Rust builder (37 local
  package directories), and 19 Rust workspace members. Lockfiles were pruned
  without upgrading package versions; 443 Rust package versions disappeared.
- Simplified fixed local-mode/account/feature-flag branches and deleted 136
  unreachable Photos Dart files, including cloud screens, cast UI, map views,
  account promotions, download queues and video prefetching. Removed unused
  remote hydration, contact search, upload and sharing helpers from shared files.
- Removed the unused cast plugin and direct networking adapters. Firebase and
  Sentry are absent from the complete Flutter lockfile. Some generic network
  packages remain transitive dependencies of shared packages.
- Reduced `cargo codegen frb photos` to the gallery's Flutter bindings and shared
  value types. It no longer builds or generates Auth, Locker, desktop, native
  Apple/Android product or iOS notification bindings. The reduced generator has
  compiled and run successfully, including Dart build_runner and formatting.
- Moved the public ML fixture manifest from `infra` into
  `rust/crates/ml/tests/fixtures/assets.json`, preserving its contents. Removed
  Museum/server integration tests with their deleted backend; local tests remain.
- Added `tool/check_gallery_repo.py` to validate retained package paths, local
  imports, Rust workspace membership and telemetry-plugin absence. Added
  `scripts/test_gallery.sh` and a gallery-only CI workflow that generates, checks,
  tests and builds a debug-signed APK without publishing.
- Updated the root/app/Rust READMEs, contribution instructions, issue template
  and support links for this fork. Upstream license and copyright notices remain.

The gallery no longer registers an uploader, account service, cloud smart albums
or the upstream updater. Some legacy file and collection helpers still reference
remote data types and disabled network clients. The app lock uses its local host.

Validation: clean Dart analysis, 68 local Flutter tests, 42 Rust asset tests,
offline locked resolution, full binding regeneration and the Gradle merge of
the app plus plugin manifests pass. The merged manifest passes the gallery
identity/entry-point/telemetry checker. Shell/YAML/source-graph checks pass too.
Temporary compiler outputs from this validation were cleared after completion.
Native ML golden tests, a full new APK, GitHub CI execution and device traffic
checks are still pending; the previous phase 2 APK does not validate this tree.

Exit: a clean checkout resolves dependencies, generates bindings, runs relevant
checks and builds without any deleted product directory.

### 6. Validate the local product

- Run existing relevant DB, local metadata, viewer, permission and ML tests;
  add behavioral tests for new metadata and network boundaries.
- Exercise clean install, denied/partial/full permissions, empty and large
  libraries, photo/video editing, delete/restore/cancel, favorites, albums,
  archive, app lock, process death and background rescan.
- Validate cold start in airplane mode, canceled/interrupted model download,
  completed-model offline search and face grouping, low disk space, and consent
  revocation. Verify no background upload or automatic reporting.
- Inspect the merged Android manifest and installed behavior, including
  coexistence with upstream Ente Photos.
- Record APK size and remaining limitations. Do not call the fork local-only
  merely because account UI has disappeared.

## Verification performed during preparation

- Confirmed fork ownership and its relationship to `ente/ente` through GitHub.
- Inspected the 17 fork-only commits: all belong to Ensu retrieval work and
  associated docs/shared Rust lockfile changes; none modifies Photos.
- Cloned the fork, fetched upstream and created the local gallery branch at the
  initial audit commit. After the user synchronized the fork, verified matching
  remote heads and updated both local branches to `4ffdf265fee174f74e9c9880a52bc988b46d454b`.
  No changes were made to other local Ente checkouts.
- Inspected gallery feature gates, local-ID storage, startup services, Flutter
  workspace dependencies, Rust bindings and Android build settings.
- Confirmed the 39-directory Photos path-dependency closure has no missing local
  package paths before removal.
- Android SDK 36, Java 17 and Rust 1.99.0 are installed. Flutter/Dart are not on
  PATH. Installed NDK is 27.3.13750724; upstream requires 28.2.13676358.
- No Flutter tests, Android build or device verification has been run yet.

## Android build integration findings

The new flavor uses the install-source plugin's existing `independent` variant,
which excludes install-referrer tracking. ABI filters now honor Flutter's
`--target-platform` instead of forcing x86_64 in every debug build.

Firebase push removal started while resolving the new package identity: removed
Photos' upstream Google services configuration/build plugin, the main push
startup/background callback, and gallery-manifest Firebase initialization and
push components. Phase 3 also removes the Firebase Dart packages and all Sentry
dependencies from the Photos dependency closure. The shared workspace lockfile
still lists Sentry for other apps; those apps are scheduled for phase 5 removal.
