#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [[ "$(uname -s)" == "Darwin" ]]; then
  # Runs directly on macOS with Xcode command line tools.
  xcrun clang -fobjc-arc -fblocks -I"$ROOT/include" \
    "$ROOT/tests/core_tests.m" \
    "$ROOT/src/MPCUpdateParser.m" \
    "$ROOT/src/MPCActivity.m" \
    -framework Foundation -framework CoreFoundation \
    -o "$TMP/mpc-core-tests"
else
  # The core code uses Foundation only. On Ubuntu GitHub runners, GNUstep's
  # Foundation is enough; none of these three files uses blocks or ARC-only API.
  command -v gnustep-config >/dev/null || {
    echo 'gnustep-config is required (Ubuntu: gnustep-devel)' >&2
    exit 1
  }
  # shellcheck disable=SC2046
  clang -fno-objc-arc -fobjc-runtime=gcc -fblocks -I"$ROOT/include" \
    -I"$(gcc -print-file-name=include)" \
    -Wno-deprecated-declarations $(gnustep-config --objc-flags) \
    "$ROOT/tests/core_tests.m" \
    "$ROOT/src/MPCUpdateParser.m" \
    "$ROOT/src/MPCActivity.m" \
    $(gnustep-config --base-libs) -lBlocksRuntime \
    -o "$TMP/mpc-core-tests"
fi
"$TMP/mpc-core-tests"
