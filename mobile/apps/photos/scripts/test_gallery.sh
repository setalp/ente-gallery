#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."

dart pub workspace list --json |
  jq -er '.packages[] | select(.name != "ente_workspace") | .path' |
  while IFS= read -r member; do
    [[ -d "$member/test" ]] || continue
    echo "Testing ${member#"$PWD/"}"
    (cd "$member" && flutter test --no-pub "$@") </dev/null
  done
