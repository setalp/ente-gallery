#!/usr/bin/env bash
set -euo pipefail

# Build the local gallery from this checkout. A pristine upstream baseline
# requires a separate checkout of the recorded upstream commit.
if [[ $# -gt 1 || "${1:-gallery}" != gallery ]]; then
    echo "Usage: $0 [gallery]" >&2
    exit 2
fi
flavor=gallery

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
for tool in flutter dart cargo python3 apkanalyzer; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Missing $tool on PATH. See docs/local-gallery-build.md." >&2
        exit 1
    fi
done

flutter_version="$(flutter --version --machine | python3 -c 'import json, sys; print(json.load(sys.stdin)["frameworkVersion"])')"
if [[ "$flutter_version" != "3.47.8" ]]; then
    echo "Expected Flutter 3.47.8; found $flutter_version." >&2
    exit 1
fi

sdk_dir="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [[ -z "$sdk_dir" || ! -d "$sdk_dir/ndk/28.2.13676358" ]]; then
    echo "Set ANDROID_HOME to an SDK containing NDK 28.2.13676358." >&2
    exit 1
fi
if [[ ! -d "$sdk_dir/platforms/android-36" ]]; then
    echo "Install Android SDK platform 36 in $sdk_dir." >&2
    exit 1
fi

cd "$repo_dir/mobile"
flutter pub get --enforce-lockfile
cd "$repo_dir/mobile/packages/strings"
flutter gen-l10n
cd "$repo_dir/rust"
cargo codegen frb photos
cd "$repo_dir/mobile/apps/photos"
flutter build apk --debug --flavor "$flavor" \
    --target-platform android-arm64

apk_path="$repo_dir/mobile/apps/photos/build/app/outputs/flutter-apk/app-$flavor-debug.apk"
if [[ "$flavor" == gallery ]]; then
    manifest_path="$repo_dir/mobile/apps/photos/build/gallery-debug-manifest.xml"
    apkanalyzer manifest print "$apk_path" > "$manifest_path"
    python3 "$repo_dir/mobile/apps/photos/tool/check_gallery_manifest.py" "$manifest_path"
fi
echo "APK: $apk_path"
