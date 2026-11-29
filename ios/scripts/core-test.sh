#!/bin/sh
# Runs SpotterCore's tests on the Mac: the app's logic, with no simulator, no glasses and no kit.
#
#   ios/scripts/core-test.sh                       every test
#   ios/scripts/core-test.sh --filter IntentParser   some of them
#
# Whatever follows the script's name is handed to `swift test`.
#
#   BENCH_SPOTTER_BUILD_DIR   where build products go. Default: ios/build (git-ignored).
#
# What `swift test` writes stays in that folder. Left alone, the package manager keeps a cache, its settings
# and its list of trusted packages in the Library folder of your home; here each of the three gets a folder
# of its own under the build folder. One thing it still does by itself, at every start and whatever it is
# told: it makes its link ~/.swiftpm/security again. Nothing is written through that link.
set -eu

ios=$(cd "$(dirname "$0")/.." && pwd)
build=${BENCH_SPOTTER_BUILD_DIR:-$ios/build}
mkdir -p "$build/swiftpm"

cd "$ios/Packages/SpotterCore"
exec swift test --scratch-path "$build/spottercore" \
    --cache-path "$build/swiftpm/cache" --config-path "$build/swiftpm/configuration" \
    --security-path "$build/swiftpm/security" "$@"
