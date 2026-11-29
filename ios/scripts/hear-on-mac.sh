#!/bin/sh
# Runs the app's iPhone recogniser (Voice/AnalyzerSpeechSource.swift) on this Mac, on sound files, and prints
# what it writes and what SpotterCore makes of it. Apple's new recognisers do not run in the iOS simulator;
# they do run on a Mac with macOS 26 or later. No glasses, no phone, no brain, no Claude.
#
#   ios/scripts/hear-on-mac.sh                          both engines, on speech made by the Mac's own voice
#   ios/scripts/hear-on-mac.sh speech                   one engine: speech or dictation
#   ios/scripts/hear-on-mac.sh speech one.wav two.wav   your own recordings, played in this order
#
# Recordings of a real voice stay outside the repository. (*.wav is git-ignored, so one cannot slip in.)
# The first run may fetch the language model, which the Mac shares with its other apps.
#
#   BENCH_SPOTTER_BUILD_DIR   where build products and the made speech go. Default: ios/build (git-ignored).
set -eu

ios=$(cd "$(dirname "$0")/.." && pwd)
build=${BENCH_SPOTTER_BUILD_DIR:-$ios/build}/hear-on-mac
mkdir -p "$build/audio"

engines="speech dictation"
case "${1:-}" in
    speech | dictation)
        engines=$1
        shift
        ;;
esac

if [ "$#" -eq 0 ]; then
    # A question, bare words that count only in a walkthrough, a request to be guided, a reading, and "stop".
    # 48 kHz floating point, as a phone's own microphone gives it: the adapter has to convert it.
    number=0
    while IFS= read -r line; do
        number=$((number + 1))
        say -o "$build/audio/said-$number.wav" --data-format=LEF32@48000 "$line"
        set -- "$@" "$build/audio/said-$number.wav"
    done <<LINES
Okay Spotter, what is this connector for?
Next.
Yes.
Okay Spotter, guide me through checking the power supply.
Three point three volts.
Go back.
Okay Spotter, stop.
LINES
fi

target="$(uname -m)-apple-macos26.0"
xcrun swiftc -swift-version 6 -target "$target" -parse-as-library -emit-module -emit-library \
    -module-name SpotterCore -o "$build/libSpotterCore.dylib" -emit-module-path "$build/SpotterCore.swiftmodule" \
    "$ios"/Packages/SpotterCore/Sources/SpotterCore/*.swift
xcrun swiftc -swift-version 6 -target "$target" -I "$build" -L "$build" -lSpotterCore -o "$build/hear" \
    "$ios/scripts/hear-on-mac/Stubs.swift" "$ios/scripts/hear-on-mac/main.swift" \
    "$ios/BenchSpotter/Voice/AudioFeed.swift" "$ios/BenchSpotter/Voice/AnalyzerSpeechSource.swift"

for engine in $engines; do
    DYLD_LIBRARY_PATH="$build" "$build/hear" "$engine" "$@"
done
