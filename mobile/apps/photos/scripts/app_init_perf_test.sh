#!/usr/bin/env bash
set -euo pipefail

# Use a test device with Gallery media access and sample photos or videos.
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec flutter drive \
  --driver=test_driver/perf_driver.dart \
  --target=integration_test/app_init_test.dart \
  --profile --flavor gallery --no-dds --keep-app-running "$@"
