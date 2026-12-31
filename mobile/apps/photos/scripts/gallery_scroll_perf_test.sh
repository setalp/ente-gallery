#!/usr/bin/env bash
set -euo pipefail

# Use a test device with Gallery media access and enough media to scroll.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec flutter drive \
  --driver=test_driver/perf_driver.dart \
  --target=integration_test/home_gallery_scroll_test.dart \
  --profile --flavor gallery --no-dds --keep-app-running "$@"
