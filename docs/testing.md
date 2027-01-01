# Testing

How to run every test in this repository, what each one shows, and what none of them can show. No test here
needs glasses, a phone or Claude. The one check that uses the real Claude Code is run by hand and says so.

The counts are from 2026-11-28, and for the app on simulated glasses from 2026-12-20 (Meta's kit 1.2.0).

## In short

| What | Command | Needs | Takes |
|---|---|---|---|
| The brain and the desk client | `cd brain && npm test` | Node 26 | about 40 seconds |
| The app's logic (SpotterCore) | `ios/scripts/core-test.sh` | Xcode 26.4 or later | a few seconds |
| The app, on simulated glasses | `ios/scripts/test.sh` | Xcode, XcodeGen, an iOS 26 simulator | about three minutes |
| The app and the brain together | `ios/scripts/test.sh` with a fake brain named (below) | the above, and Node 26 | under a minute |
| The iPhone's recogniser, on the Mac | `ios/scripts/hear-on-mac.sh` | macOS 26 or later | about two minutes |
| The guide's rules with the real Claude Code | `cd brain && npm run check:live` | Claude Code, signed in to a plan | about two minutes, 15 to 16 model turns |

Before a push, run the first three and `gitleaks dir . --redact`.

## The brain: `npm test`

446 tests. They start the real service on a port of this Mac, with a temporary folder for settings, token and
notes, and never touch `~/.config/bench-spotter/` or the owner's notes. Brain A is tested against a stand-in for
Claude Code (`brain/test/support/stand-in-claude.mjs`) that speaks the same JSON lines with made-up words, so no
test uses the plan. What they cover, file by file: [`docs/brain.md`](brain.md#tests).

## The app's logic: `ios/scripts/core-test.sh`

239 tests of `ios/Packages/SpotterCore` on the Mac: the words the app listens for, the windows for follow-ups
and replies, the filter for the guide's own voice, the end of a question, the sentences handed to the voice,
the brain client over real HTTP against a small server inside the test, and the session loop with made-up
glasses, a made-up recogniser and a clock the test moves by hand. No simulator, no sound, no kit.

Anything after the script's name goes to `swift test`, for example `--filter IntentParser`.

## The app on simulated glasses: `ios/scripts/test.sh`

160 tests that run inside the app on a simulator, against Meta's Mock Device Kit (159 by themselves, and one
more with a fake brain named, below): start, pause, fold, glasses out
of reach and back, pictures, speech as text, taps, the session runner with a whole walkthrough, the settings,
the pairing link, the pairing of the camera link over Wi-Fi Aware, the First run checks, the setup card, the icon and colours, and every screen. The script makes its own simulator
(`BenchSpotter-Test`) and uses no other. What each test file checks, and the rules for writing more:
[`ios/README.md`](../ios/README.md#what-the-tests-cover).

Build products go to `ios/build/` (git-ignored); set `BENCH_SPOTTER_BUILD_DIR` to put them elsewhere. The last
line of a run reads `N passed, N failed, N skipped, N lost`; a test is lost when the app crashed under it, and
that fails the run.

## The app and the brain together

One test sends a walkthrough from the simulated glasses through the app to the repository's fake brain over
real HTTP. The fake brain needs no Claude. Make up a token for the test, 16 characters or more:

```
cd brain && npm run fake -- --port 8791 --token <test token>
TEST_RUNNER_BENCH_SPOTTER_BRAIN_URL=http://127.0.0.1:8791 TEST_RUNNER_BENCH_SPOTTER_BRAIN_TOKEN=<test token> \
    ios/scripts/test.sh -only-testing:BenchSpotterTests/BrainCrossTests
```

Without the two variables that test is skipped and says why. It asks the brain's `/health` first and sends
nothing else unless the answer says it is the fake brain. Two of SpotterCore's tests do the same with
`BENCH_SPOTTER_BRAIN_URL` and `BENCH_SPOTTER_BRAIN_TOKEN` set for `ios/scripts/core-test.sh`.

## The iPhone's recogniser, on the Mac

Apple's new recognisers do not run in the iOS simulator, but they do run on the Mac.
`ios/scripts/hear-on-mac.sh` builds the app's own recogniser adapter for the Mac, plays sound files to it and
prints what it writes and what the app would make of it. With no files it uses the Mac's own voice. With
recordings of your own voice it shows how the key word is written; keep those outside the repository.

## The guide's rules with the real Claude Code: `npm run check:live`

This is the only check that uses the owner's Claude plan, so it is never part of `npm test` and is run by hand.
It walks the made-up notes in `brain/test/kb/` (a quiz buzzer box) with the real Claude Code and judges
requirements R11 to R15 and one question about a picture. It stops after 16 model turns whatever happens, and
refuses to run next to an API key.

```
cd brain
npm run check:live                                 the whole check, fast setting
npm run check:live -- --model sonnet --thinking default      the careful setting
npm run check:live -- --parts missing,made,cut     three extra parts: a lost put-together list, a cut-off "next"
```

Run it after any change to `brain/prompt/guide.md`, and judge a change on the whole check: a part alone has
passed with rules that failed the whole. A few passes are a few samples of a sampled model. The runs so far,
and what each line of its output means: [`docs/brain.md`](brain.md#the-manual-check-with-the-real-claude-code).

## Trying it by hand, with no glasses

- **The brain, from a terminal.** `cd brain && npm start`, then in a second terminal `npm run ask` (add
  `-- --say` to hear the answers). Type what you would say at the bench. `npm run fake` in place of `npm start`
  gives fixed answers with no Claude.
- **The app, in the simulator**, with simulated glasses and a stand-in guide on the phone:
  [`ios/README.md`](../ios/README.md#try-the-app-with-no-glasses).

## What none of this shows

Simulated glasses play a video file, keep speech and taps alive across a pause, send no sound, do not get hot
and never sit in a pocket behind a locked phone. The simulator has no Bluetooth and the tests open no
microphone. So a green run says the wiring is right and nothing more. Everything in the README's
[Not known yet](../README.md#not-known-yet) is still not known, and a part counts as proven only when the owner
has done its "proven when" line wearing the glasses. The first thing to do with glasses is
[`docs/first-run.md`](first-run.md).
