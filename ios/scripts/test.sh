#!/bin/sh
# Builds the app and runs its tests inside the app, on a simulator, against simulated glasses.
# No glasses, no brain and no Claude are needed.
#
#   ios/scripts/test.sh                                              every test
#   ios/scripts/test.sh -only-testing:BenchSpotterTests/SessionTests   one class
#
# Whatever follows the script's name is handed to xcodebuild.
#
#   BENCH_SPOTTER_BUILD_DIR   where build products and logs go. Default: ios/build (git-ignored).
#   BENCH_SPOTTER_SIMULATOR   the simulator's name. Default: BenchSpotter-Test. It is made when missing:
#                             an iPhone 17 Pro on the newest iOS that is installed. Only this one is used,
#                             so other work on this Mac is left alone.
#   BENCH_SPOTTER_TEST_LIMIT  seconds before a test run that hangs is stopped. Default: 900.
set -eu

ios=$(cd "$(dirname "$0")/.." && pwd)
build=${BENCH_SPOTTER_BUILD_DIR:-$ios/build}
simulator=${BENCH_SPOTTER_SIMULATOR:-BenchSpotter-Test}
limit=${BENCH_SPOTTER_TEST_LIMIT:-900}
logs=$build/logs
mkdir -p "$logs"

for tool in xcodegen xcodebuild xcrun; do
    command -v "$tool" >/dev/null 2>&1 || { echo "$tool is not installed." >&2; exit 2; }
done

# The pictures the simulated glasses show. They are in the repository; make them again if they are gone.
if [ ! -f "$ios/Fixtures/bench-feed.mov" ] || [ ! -f "$ios/Fixtures/bench-still.jpg" ] || [ ! -f "$ios/Fixtures/bench-photo.jpg" ]; then
    echo "Making the test pictures."
    swift -suppress-warnings "$ios/scripts/make-fixtures.swift" "$ios/Fixtures"
fi

# The simulator: find it by name, or make it.
find_simulator() {
    xcrun simctl list devices available | sed -n "s/^ *$simulator (\([0-9A-F-]*\)).*/\1/p" | head -1
}
id=$(find_simulator)
if [ -z "$id" ]; then
    runtime=$(xcrun simctl list runtimes | sed -n 's/^iOS .* - \(com\.apple\.CoreSimulator\.SimRuntime\.iOS-[0-9-]*\)$/\1/p' | tail -1)
    if [ -z "$runtime" ]; then
        echo "No iOS simulator runtime is installed. Install one in Xcode (Settings, Components)." >&2
        exit 2
    fi
    echo "Making the simulator $simulator (iPhone 17 Pro, $runtime)."
    xcrun simctl create "$simulator" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$runtime" >/dev/null
    id=$(find_simulator)
fi
[ -n "$id" ] || { echo "The simulator $simulator could not be found or made." >&2; exit 2; }

cd "$ios"
xcodegen generate --quiet

# xcodebuild, with what it writes kept inside the build folder as far as it lets itself be told.
#
# Its package manager also keeps a cache of package manifests in the Library folder of your home, and no
# option moves that one. So it is switched off: the two manifests here are read again at each run, which
# costs a second or two. (The setting is Xcode's own and is not in its documentation. Should a later Xcode
# no longer know it, nothing breaks: the cache is then used again.)
#
# What still lands in your home, and cannot be helped from here: the simulator's own files, the list of
# package collections that xcodebuild opens at every start (nothing of this project goes into it), and the
# package manager's link ~/.swiftpm/security, which it makes again at every start.
build_with() {
    action=$1
    shift
    xcodebuild "$action" -project BenchSpotter.xcodeproj -scheme BenchSpotter \
        -destination "platform=iOS Simulator,id=$id" \
        -derivedDataPath "$build/derived" -clonedSourcePackagesDirPath "$build/packages" \
        -packageCachePath "$build/package-cache" -IDEDisablePackageManifestCaching=YES "$@"
}

# New files each time: a run that was stopped earlier may still be writing into its old ones.
rm -f "$logs/build.log" "$logs/test.log"

echo "Building (log: $logs/build.log)."
if ! build_with build-for-testing >"$logs/build.log" 2>&1; then
    grep -E "error:|\*\* " "$logs/build.log" | sort -u | head -40 >&2
    echo "The build failed. The whole log: $logs/build.log" >&2
    exit 1
fi
grep -E "warning: " "$logs/build.log" | grep -v appintentsmetadataprocessor | sort -u | head -20 || true

xcrun simctl bootstatus "$id" -b >/dev/null 2>&1 || true

echo "Testing on $simulator ($id) (log: $logs/test.log)."
began=$(date +%s)
# A test that crashes the app can leave xcodebuild waiting for ever. So the run gets a time limit.
build_with test-without-building -test-timeouts-enabled YES -default-test-execution-time-allowance 120 "$@" \
    >"$logs/test.log" 2>&1 &
run=$!
(
    sleep "$limit"
    echo "Stopped after $limit seconds." >>"$logs/test.log"
    kill "$run" 2>/dev/null
    sleep 5
    kill -9 "$run" 2>/dev/null
) >/dev/null 2>&1 &
watch=$!
status=0
wait "$run" 2>/dev/null || status=$?
kill "$watch" 2>/dev/null || true
wait "$watch" 2>/dev/null || true
took=$(($(date +%s) - began))

passed=$(grep -c "^Test Case .* passed" "$logs/test.log" || true)
failed=$(grep -c "^Test Case .* failed" "$logs/test.log" || true)
skipped=$(grep -c "^Test Case .* skipped" "$logs/test.log" || true)
grep -E "^Test Case .* failed|: error: |exceeded execution time|^Stopped after" "$logs/test.log" | cut -c1-600 || true
# A test that crashes the app neither passes nor fails: it starts and is never heard of again.
sed -E -n "s/^Test Case '(.*)' started.*/\1/p" "$logs/test.log" | sort >"$logs/started.txt"
sed -E -n "s/^Test Case '(.*)' (passed|failed|skipped).*/\1/p" "$logs/test.log" | sort >"$logs/ended.txt"
lost=$(comm -23 "$logs/started.txt" "$logs/ended.txt" | wc -l | tr -d ' ')
if [ "$lost" -ne 0 ]; then
    echo "Started and never ended (the app crashed or hung):"
    comm -23 "$logs/started.txt" "$logs/ended.txt" | cut -c1-300
fi
echo "$passed passed, $failed failed, $skipped skipped, $lost lost, in $took seconds."
if [ "$status" -ne 0 ] || [ "$failed" -ne 0 ] || [ "$lost" -ne 0 ] || [ "$passed" -eq 0 ]; then
    echo "The tests did not all pass. The whole log: $logs/test.log" >&2
    exit 1
fi
