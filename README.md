# Ente Gallery

An Android-first, on-device gallery derived from [Ente Photos](https://github.com/ente/ente).
The application ID is `com.ente.gallery` (`com.ente.gallery.debug` for debug builds).

Browse device photos and videos, edit media, use Android trash and the share sheet,
lock the app, and view local memories. Organize the actual files in **Folders**:
create, rename or delete folders, move originals between storage volumes, or copy
files into another folder. Folder deletion uses Android Trash. Favorites is
an on-device smart view.

On Android 8–10 you can browse folders and use Favorites. Folder changes
and Android Trash require Android 11 or later.
Folders reuse Ente's album-style photo tiles, thumbnail renderer and empty-album
placeholder. Folder forms, menus and gallery headers use existing Ente components.
Copy preserves original bytes and embedded location metadata, requesting Android
permission when necessary. Destination checks prevent unsupported transfers from
starting. Folder covers follow Ente's resolved photo dates; Newest and Last updated
remain separate sort choices.

Memories retain Ente's computation and cache implementation. Simple memories can
appear during the first library scan without waiting for Memory Lane. The existing
90% indexing threshold also triggers the smart-memory refresh during an ML run.

Face grouping and semantic search start automatically. Models download over
Wi-Fi or Ethernet by default. Settings lets you allow mobile data or turn ML off.
Newly imported photos are indexed regardless of when they were taken.
Changing to a disallowed connection cancels the download. Models are verified
against pinned hashes; processing and cached models work on-device. Place-name
data and memory music retain separate opt-ins. Photos and library metadata
stay on-device.

This fork has no account, cloud backup, subscriptions, collaborative albums,
public links, push notifications or telemetry. Unused products and their deployment
workflows have been removed. Some shared legacy models and compatibility code
remain. Favorites use a separate local database; folders come from Android's
media store and filesystem, without a second membership database.

## Build and test

See [Android build instructions](docs/local-gallery-build.md) for the pinned
Flutter, Android and Rust toolchain. With those tools installed:

```sh
mobile/apps/photos/scripts/build_android_gallery.sh
```

The helper resolves the locked dependencies, generates bindings and builds an
ARM64 debug APK. No signing secrets or Firebase project are needed.
[The implementation plan](docs/local-gallery-plan.md) records completed changes,
validation gaps and remaining work. The [latest build record](docs/local-gallery-build.md#local-gallery-verification)
includes test results and the ARM64 debug APK checksum.
The current build still needs device testing. The Pixel 10 startup check
covered an earlier build. Folder
mutations require Android 11+. Rename/delete require full photo and video access;
folders containing non-media or inaccessible files must be managed in a file
manager. Real-device permission, storage-transfer and network checks remain pending.

## Repository

- `mobile/apps/photos`: the gallery app, Android host and native media plugins.
- `mobile/packages`: shared packages needed by the gallery.
- `mobile/cargokit`, `mobile/gradle`: Rust/Android build integration.
- `rust`: the required Rust libraries and Flutter binding generator.
- `.github/workflows/gallery.yml`: checks and debug APK build; no publishing.

## License and attribution

Ente Gallery is a fork of Ente, licensed under [AGPL-3.0](LICENSE). Upstream
copyright notices and dependency licenses are preserved. This fork is not an
official Ente release.
