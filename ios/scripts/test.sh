#!/usr/bin/env bash
# Runs the TranslateKit package tests.
#
#   ios/scripts/test.sh            iOS Simulator via xcodebuild (authoritative; the app's platform)
#   ios/scripts/test.sh mac        `swift test` on this Mac (faster; code that is iOS-only will not build here)
#   ios/scripts/test.sh all        both
#
# Extra arguments after the mode go to xcodebuild / swift test, e.g.
#   ios/scripts/test.sh sim -only-testing:TranslateCoreTests
#   ios/scripts/test.sh mac --filter TranslateCoreTests
#
# Environment: SIM_DEVICE (default "iPhone 17"), DERIVED_DATA (default ios/build/DerivedData).
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PKG_DIR="$IOS_DIR/TranslateKit"
MODE="${1:-sim}"
[[ $# -gt 0 ]] && shift

SIM_DEVICE="${SIM_DEVICE:-iPhone 17}"
DERIVED_DATA="${DERIVED_DATA:-$IOS_DIR/build/DerivedData}"

run_sim() {
  echo "==> TranslateKit tests on iOS Simulator ($SIM_DEVICE)"
  cd "$PKG_DIR"
  mkdir -p "$DERIVED_DATA"
  local log="$DERIVED_DATA/test-sim.log"
  # Full output goes to the log; the console gets Swift Testing results, errors and the summary.
  xcodebuild test \
    -scheme TranslateKit-Package \
    -destination "platform=iOS Simulator,name=$SIM_DEVICE" \
    -derivedDataPath "$DERIVED_DATA" \
    "$@" 2>&1 | tee "$log" | { grep -E '✘|✔ Test run|error:|Failing tests|^\s+[A-Za-z_]+\(.*\)$|\*\* TEST' || true; }
  echo "(full log: $log)"
}

run_mac() {
  echo "==> TranslateKit tests on macOS (swift test)"
  cd "$PKG_DIR"
  swift test "$@"
}

case "$MODE" in
  sim) run_sim "$@" ;;
  mac) run_mac "$@" ;;
  all) run_mac && run_sim ;;
  *) echo "usage: $0 [sim|mac|all] [extra args]" >&2; exit 2 ;;
esac
