#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 checks/cargo-versions/check.py ..
python3 checks/cargo-workspace-dependencies/check.py ..
cargo fmt --check
cargo clippy --locked -p ente-photos-frb --all-targets
