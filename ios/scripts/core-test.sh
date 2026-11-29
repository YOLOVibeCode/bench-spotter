#!/bin/sh
# Runs SpotterCore's tests on the Mac: the app's logic, with no simulator, no glasses and no kit.
#
#   ios/scripts/core-test.sh                       every test
#   ios/scripts/core-test.sh --filter IntentParser   some of them
#
# Whatever follows the script's name is handed to `swift test`.
#
#   BENCH_SPOTTER_BUILD_DIR   where build products go. Default: ios/build (git-ignored).
set -eu

ios=$(cd "$(dirname "$0")/.." && pwd)
build=${BENCH_SPOTTER_BUILD_DIR:-$ios/build}
mkdir -p "$build"

cd "$ios/Packages/SpotterCore"
exec swift test --scratch-path "$build/spottercore" "$@"
