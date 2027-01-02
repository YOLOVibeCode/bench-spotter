# The iPhone app

The specification is the [README](../README.md) at the top of the repository. This file says what is in
`ios/`, how to build and test it, and how to build on it.

**State (2026-11-28, kit 1.2.0 since 2026-12-20, version 0.2.0 since 2027-01-01):** built: the glasses layer, the voice layer, the session runner and the four screens, with the app's icon, colour and launch screen.
Inside the app on a simulator, against simulated glasses, there are 160 tests: 159 pass, and one more is
skipped unless a fake brain is named (it passes then). SpotterCore has 240 tests on the Mac, two of which
run only when a fake brain is named. The app has been installed and started on a real iPhone (2026-11-29); nothing else has been tried on a phone, and nothing on real glasses. How the app is put together, its settings and its tones: [`docs/app.md`](../docs/app.md).

## What is here

```
project.yml              the Xcode project, as text (XcodeGen). BenchSpotter.xcodeproj is made from it, not committed
Config/                  Base.xcconfig (committed), Secrets.example.xcconfig; Secrets.xcconfig is git-ignored
Packages/SpotterCore/    the app's logic. No hardware, no kit. Tested on the Mac. It has its own README
BenchSpotter/
  App/                   the app's entry, the settings, the pairing with the brain (Keychain)
  Glasses/               everything that touches Meta's kit
  Voice/                 the phone's sound, the six tones, the voice, the iPhone's speech recognition, the network watch
  Session/               the session runner, its plan, the gate for everything that makes a session wait
  Screens/               Session (with the setup card), Settings (with the Glasses and Advanced pages), First run, Simulated glasses
  Assets.xcassets        the icon, the app's colour, the launch screen's colour and mark, drawn by scripts/make-icon.swift
  Info.plist             what the phone and the kit read: links, permissions, background modes
BenchSpotterTests/       tests that run inside the app on a simulator
Fixtures/                three test pictures for the simulated glasses, made by scripts/make-fixtures.swift
scripts/                 test.sh, core-test.sh, hear-on-mac.sh, make-fixtures.swift, make-icon.swift
```

Meta's kit is not in this repository. `project.yml` names it by address and exact version (1.2.0), and Xcode
fetches it. Building needs the kit, under Meta's developer terms.

## Build and test

You need Xcode 26.4 or later and XcodeGen (`xcodegen`). Nothing else.

```
ios/scripts/core-test.sh     SpotterCore, on the Mac. A few seconds.
ios/scripts/test.sh          the app and its tests, on a simulator. About three minutes.
ios/scripts/hear-on-mac.sh   the iPhone's recogniser, on the Mac, on sound files. About two minutes.
```

`test.sh` makes the project file, builds, and runs the tests inside the app on a simulator named
`BenchSpotter-Test` (an iPhone 17 Pro on the newest iOS installed). It makes that simulator when it is missing
and uses no other, so other work on the same Mac is left alone. Build products and logs go to `ios/build/`,
which is git-ignored; set `BENCH_SPOTTER_BUILD_DIR` to put them elsewhere. Anything after the script's name
goes to `xcodebuild`:

```
ios/scripts/test.sh -only-testing:BenchSpotterTests/SessionTests
ios/scripts/test.sh -only-testing:BenchSpotterTests/SpeechTests/testTheWatchdogRestartsARecogniserThatWentQuiet
```

The tests need no glasses, no brain and no Claude. They must run inside the app: Meta's kit does not start
without a host app, so `swift test` cannot reach any of it.

What the scripts write stays in the build folder, as far as the tools let themselves be told. `core-test.sh`
gives Swift's package manager a folder there for its cache, its settings and its list of trusted packages,
which it would otherwise keep in the Library folder of your home. `test.sh` cannot move the cache of
package manifests that `xcodebuild` keeps in the same place, so it switches that cache off. Three things
still land in your home and cannot be helped from a script: the simulator's own files; the list of package
collections, which `xcodebuild` opens at every start; and the link `~/.swiftpm/security`, which the package
manager makes again at every start. Nothing of this project is written into any of them.

A run that hangs is stopped after 15 minutes (`BENCH_SPOTTER_TEST_LIMIT`, in seconds). One way to get there:
a test that registers the app with the simulated Meta AI app and then fails can leave the app unable to quit.
A run can also sit still for ten minutes after its last test and then end well: `xcodebuild` is collecting
diagnostics from the simulator, and gives up by itself. The test log says so in its last lines.

The last line of the script counts four things: passed, failed, skipped and lost. A test that crashes the
app neither passes nor fails; it starts and is never heard of again. Those are the lost ones, and the
script names them and fails.

When many tests are lost at once, in every test that runs a session, suspect the build folder before the
code. A folder that was used with an older `project.yml` can hold an old copy of SpotterCore's module
beside the new one, and the app is then built against the old copy. Delete `<build folder>/derived/Build`
and run the script again. (Seen on 2026-11-28: 20 tests lost, all gone after a clean build.)

To open the project in Xcode: `cd ios && xcodegen generate && open BenchSpotter.xcodeproj`.

### What the tests cover

| File | What it checks |
|---|---|
| `SessionTests` | Start, pause and resume (by a tap and by the app), stop, tap and hold, folded glasses, glasses out of reach and back, glasses that stay away, heat, battery; a problem that is over leaves the status, and a newer one stays. |
| `RegistrationTests` | Registered and not; the camera and microphone allowed and not; that a missing permission stops the start with a clean error; that nothing asks for a permission during a session. |
| `PictureTests` | A frame becomes a JPEG of the right size that shows the test picture, down to its text; the still; the full photo and that everything works again after it; a picture older than the limit is refused; no picture without a session; nothing that was written into a picture file beside the picture (place, time, maker, serial number) goes with it. |
| `SpeechTests` | What is said arrives as text; the watchdog restarts a recogniser that went quiet; an open sentence is not lost at a restart; a restart waits for the end of a sentence; listening comes back after a pause and after the glasses came back; a recogniser that cannot start again is reported once and tried until it can, and its problem leaves the status when it listens again; a stop while the recogniser is still starting leaves nothing listening. |
| `InputTests` | The double tap; the capture button, short, held and double; "Hey Meta, start ..." answered once. |
| `AudioTests` | Sound on the stream is handed on with its format and level; simulated glasses are not asked for sound. |
| `PairingTests` | The pairing link is kept in the Keychain and nowhere else; a link that opens the app changes nothing until the owner says yes, and is refused while a session runs; a Keychain entry left over from an earlier install is removed at the first start; what is said about an address that is not private or not encrypted; what the app's Info.plist must say. |
| `LoopTests` | A whole walkthrough from the simulated glasses through SpotterCore's loop to a made-up brain and back: the question, the picture that reached the brain, "next" by tap and by voice, a pause, a lost connection, the end. A question in a session that has no picture to give goes without one, and says why. |
| `RunnerTests` | The same, through the session runner: a question after the key word, a yes-or-no reply and "next" with no key word, a side question, "say that again", a pause, a call that takes the sound, a lost network, glasses out of reach and back, folded glasses. Then: stop and start again, a phone that is not paired, no glasses (also with a brain that does not answer), "Hey Meta, start", the "headset" start order, the "stream" set-up, the "still" picture way, Stop before the glasses are started, Stop during a start, Stop while the brain has not answered its start, an iPhone recogniser that stops, and the line about a glasses' recogniser that could not start, which goes when it listens again. |
| `PlanTests` | Which pieces each of the three hearing set-ups and two picture ways gets, and in which order they start. The gate: one tone for going away and one for coming back, whatever the reasons. |
| `VoiceTests` | The six tones can be told apart and have no clicks; the audio engine starts, plays them and stops; the voice speaks, stops at once and never leaves a waiter hanging; sound is brought to the recogniser's format; the first recogniser that starts does the listening, and a stop during a start is not lost; the older recogniser's request keeps the sound on the phone; the sound route in words; the network watch; the stand-in guide. |
| `CameraLinkTests` | The Wi-Fi Aware pairing of the camera link: the rules on their own, then the link and the screen with requests made up by the test (the simulated glasses never ask). The hotspot setting and a phone that is put away turn a request down at once; "Pair" confirms and "Use the glasses' hotspot" declines; nobody answering ends as timed out; a stream that is starting waits while the code is on the screen; the code is never in a short word; the setting is kept. Kit 1.2.0 on simulated glasses: glasses that are not worn refuse a session with their own words, and a link that drops three frames in ten still gives a fresh picture. |
| `SettingsTests` | The settings are kept between runs of the app and settings from an older build still load; an address and token typed by hand go into the Keychain only; "Check the brain". |
| `SetupStepTests`, `PackagingTests` | The card on the Session screen: a phone never set up has all four steps to do, in order; everything done hides it; what is only not known yet (glasses out of reach, a pairing not checked) does not keep it up; a brain that did not answer, and a registration that was started, are still to do; each line goes where it is done. The built app has its icon, its colour, its launch colour and mark; white text reads on the app's colour; the version line; whether the brain answered, against a small server on the phone that answers as the brain does, signed in and not, and whether it keeps a bench log (on, off, or a brain that does not say). With `TEST_RUNNER_BENCH_SPOTTER_SCREENS_DIR` set it draws the Session and Settings screens with the log on, to be looked at. |
| `FirstRunTests`, `ScreenTests` | Every check of the First run screen runs to its end against simulated glasses and writes a result with no words, pictures or addresses in it; a result names the stream's size and rate as they are in use; a check that needs hearing says why when no recogniser started; every screen draws, and is covered while the app is not in front. |
| `BrainCrossTests` | The app and the brain together, over real HTTP against the repository's fake brain. Skipped unless a brain is named (below), and skipped when the brain that is named is not the fake one. |

### The app and the brain together

One test runs a walkthrough from the simulated glasses through the session runner and the real brain client
to the repository's fake brain, which needs no Claude. Start the fake brain with a token made up for the
test (16 characters or more: the fake brain refuses a shorter one), then hand its address and that token to
the test (`xcodebuild` passes on what starts with `TEST_RUNNER_`):

```
cd brain && npm run fake -- --port 8791 --token <test token>
TEST_RUNNER_BENCH_SPOTTER_BRAIN_URL=http://127.0.0.1:8791 TEST_RUNNER_BENCH_SPOTTER_BRAIN_TOKEN=<test token> \
    ios/scripts/test.sh -only-testing:BenchSpotterTests/BrainCrossTests
```

Use a port of its own for the fake brain when the real brain may be running on the same Mac. The test asks
the brain how it is before anything else, and goes on only when the answer says "fake": a brain that is not
the fake one is never started and never asked a question. SpotterCore's own test against a running brain
does the same.

### The iPhone's recogniser, on the Mac

Apple's new recognisers do not run in the iOS simulator. They do run on a Mac with macOS 26 or later.
`ios/scripts/hear-on-mac.sh` builds the app's own adapter (`Voice/AnalyzerSpeechSource.swift`) for the Mac,
plays sound files to it, and prints what it writes and what SpotterCore makes of that. With no files it
makes its own, with the Mac's voice. With your own recordings it shows how the recogniser writes the key
word in your voice; keep those outside the repository.

```
ios/scripts/hear-on-mac.sh                          both engines, on speech made by the Mac's own voice
ios/scripts/hear-on-mac.sh dictation one.wav        one engine, your own recording
```

### What a green run does not show

Simulated glasses play a video file at its own size and rate, whatever was asked. They keep speech and taps
alive across a pause, where real glasses are known not to. They send no sound. They do not get hot, run out of
battery or sit in a pocket behind a locked phone. A green run says the wiring is right. Everything in the top
README's "Not known yet" is still not known.

The simulator has no Bluetooth, the tests open no microphone, and Apple's new recognisers do not run in it. So
the phone's sound in the "headset" way, a call that takes the sound, the locked phone and the older iPhone
recogniser have been compiled and nothing more. In the tests the session runner is given sound that is silent
and, for the "stream" and "headset" set-ups, a made-up recogniser.

## Try the app with no glasses

Build and install on the simulator, then start it with simulated glasses and the stand-in guide:

```
xcrun simctl install BenchSpotter-Test <build folder>/derived/Build/Products/Debug-iphonesimulator/BenchSpotter.app
xcrun simctl launch BenchSpotter-Test com.example.benchspotter --simulated-glasses --start --stand-in-brain --quiet
```

Debug builds understand these launch arguments:

| Argument | What it does |
|---|---|
| `--simulated-glasses` | Pairs simulated glasses and feeds them the test video. |
| `--start` | Starts a session. With `--stand-in-brain` it talks to the stand-in guide on the phone, which needs no brain; without, to the brain the app is paired with. |
| `--ask <words>` | Once the session listens, types these words as a question. |
| `--quiet` | Tones and voice at no volume, for this run only. The simulator plays through the Mac's speakers. |
| `--screen <name>` | Opens on `session`, `settings`, `glasses`, `advanced`, `first-run` or `simulated`. |
| `--status-file` | Writes the state of the glasses and the session (no picture, no words) to `tmp/bench-spotter-status.txt` in the app's own folder, so a script can check a run. |
| `--mock-test-server` | Starts the kit's local web server, through which a script outside the app can drive the simulated glasses: a tap, a fold, a sentence. Its port is in `tmp/mwdat_test_server_port.txt`. |

In the app itself, the Simulated glasses screen has a button for everything the wearer can do, and the
Session screen has a field to type words in place of speaking them (fold out "Type in place of speaking").

On a real phone, a debug build can feed the simulated glasses from the phone's own camera (Simulated glasses
screen, "This phone's back camera") and from its own microphone ("Hear through this phone's microphone").
Nobody has tried that yet.

A release build has none of this: every line that uses the simulated glasses is inside `#if DEBUG`, and the
test pictures and the camera permission text are left out. The simulated glasses' library is still copied into
a release build, unused, because Xcode cannot link a package product in one configuration only.

## Build for a phone

[`docs/setup.md`](../docs/setup.md) has every step, from a clean Mac to the paired app. In short: copy
`Config/Secrets.example.xcconfig` to `Config/Secrets.xcconfig`, put in your team and an app identifier of your
own, and switch on the Hotspot Configuration and Wi-Fi Aware capabilities for that identifier. An unsigned build for a phone
compiles, debug and release (`xcodebuild build ... -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO`);
a signed one has not been made.

## The glasses layer

`BenchSpotter/Glasses/` is the only code that knows Meta's kit. Above it there are SpotterCore's interfaces and
a few plain types.

| File | What it is |
|---|---|
| `GlassesKit` | Starts the kit, once. Everything else asks here first. |
| `GlassesLink` | Registration, permissions, which glasses are in reach, the session and its camera stream. It is the app's `GlassesEvents`. One per app, alive for the whole run. |
| `GlassesStatus` | What a screen shows about the glasses, and `GlassesProblem`: what went wrong, with one sentence for the ear. |
| `GlassesConfig` | Every number of this layer, as a setting: stream size and rate, how old a frame may be, waits. |
| `GlassesCamera`, `FrameDecoder`, `PictureTools` | The newest frame of the stream, decoded on the phone; stills; the JPEG that goes to the brain. |
| `GlassesPictures` | SpotterCore's `PictureSource`: frame, still, or full photo, as the request says. |
| `GlassesSpeechSource` | SpotterCore's `TranscriptSource` over the glasses' own speech recognition, with the watchdog. |
| `StreamAudio` | The microphones' sound that rides on the camera stream, for the "stream" hearing set-up. |
| `GlassesInputs` | The double tap and the capture button. |
| `VoiceStart` | "Hey Meta, start Bench Spotter". |
| `SimulatedGlasses` | Debug builds only: Meta's Mock Device Kit behind names that say what the wearer does. |

### What the loop is told

| The glasses | The loop gets |
|---|---|
| A session is up and the camera stream is running | `sessionStarted` |
| One tap on the temple, or the app pauses | `sessionPaused` |
| A second tap; the stream runs again and the taps and the listening are set up again | `sessionResumed` |
| Tap and hold, the glasses folded, or the app stops | `sessionStopped` |
| Out of reach or switched off | `connectionLost`; then `sessionStarted` when they are back and a new session is up |
| Away for longer than `reconnectGiveUpSeconds` (5 minutes) | `sessionStopped` |
| Double tap | `doubleTap` |
| Capture button | `captureButton(.short)`, `.hold` or `.double` |
| "Hey Meta, start ..." | `voiceStart` |

The kit does not say why a session stopped. The link looks at the glasses: a closed hinge means folded; still
connected means the wearer ended it; anything else is a lost connection, and the link starts a new session by
itself when the glasses are back. The loop and the brain's conversation carry on across that.

### Rules the layer keeps, so nothing above it has to

- The kit is started once, before anything touches it. When that fails, nothing reaches for it again.
- Registration and permission requests open the Meta AI app. They are refused while a session runs. Starting a
  session only ever checks, silently, and stops with a clean error when something is missing.
- The camera stream is compressed (HEVC), the only kind that keeps arriving in the background, and is decoded
  in software.
- A frame older than `maxFrameAgeSeconds` (2 seconds) is refused. So is a frame from a session that is gone.
  A still or a photo that arrives after the asker gave up is dropped, never kept for the next asker.
- A still or a photo is never handed on as the file the glasses made. It is made again from its pixels, also
  when it is small enough already, so nothing written into the file beside the picture is sent. How large
  the file was when it came from the glasses is kept as numbers (`link.camera.facts`), for the First run.
- Speech and the taps are set up only once the stream is running, and again after every resume and every full
  photo.
- The full photo stops the stream, takes the photo, and always brings the stream back, also when the photo
  failed or the asker stopped waiting.
- The glasses' recogniser is restarted on a timer, between sentences when that can be done. A sentence that is
  open at a restart is passed on as finished text first.
- When the glasses' recogniser cannot be started in a session that runs (after a pause, or after the glasses
  came back), that is reported through `link.problems()`, once for each kind of failure, and it is tried
  again every `speechRetrySeconds` (10 seconds) until it listens. When it does, the recogniser says that the
  problem is over (`link.resolve`), and the problem leaves the link's status. At the very start of a session
  the failure is thrown to whoever started the recogniser instead, and the loop speaks.
- A stop that arrives while a recogniser is still starting is not lost: the recogniser is stopped as soon
  as it is up, and is taken off the link.
- A short press of the capture button is held back for a moment, in case it is the first half of a double press.
- Every "Hey Meta, start" request is answered exactly once, and before anything else is done about it.
- Simulated glasses are never asked for sound on the stream: a simulated stream that is asked for it never starts.

## Above the glasses layer

The voice layer, the session runner and the screens are described in [`docs/app.md`](../docs/app.md). What
they take from this layer:

- **The session.** `SessionRunner` starts the link with what the settings ask for
  (`GlassesSessionOptions(settings:)`), listens to `link.events()` from before the start, and hands them to
  the loop through `SessionGate`. `link.problems()` becomes an error tone. The red line on the Session
  screen follows the problem in the link's status: a part that lives on the session puts its own problem
  there with `link.report`, and takes it away with `link.resolve` when it is over.
- **Hearing.** "glasses": `GlassesSpeechSource`. "stream": the iPhone's recogniser, fed from
  `link.audio.buffers()` and `link.audio.levels()`. "headset": the same recogniser, fed from the phone's
  microphone; the phone's sound is settled before `link.start`. The loop starts the recogniser while the
  brain starts, and plays the "listening" tone when both are ready.
- **The link's configuration.** `GlassesLink` keeps the `GlassesConfig` it was made with (`link.config`),
  for as long as the app runs. What the Glasses page of Settings saves takes effect when the app is next
  opened. Whoever writes a result down reads `link.config`, not the saved settings.
- **Starting by voice.** The runner listens to `link.events()` for the whole run of the app. On `voiceStart`
  with no session running it starts one.
- **First run screen.** `link.camera.facts`, `link.audio.facts` and `VoiceStart.requests` hold the numbers
  its checks need. None of them holds a picture or a word.
- **Tests.** Derive from `GlassesTestCase`: it gives simulated glasses that are worn and showing the test
  pictures, a fresh `link`, and `events`. `RunnerRig` puts a session runner on top with fakes behind it.
  `PictureCheck` reads a picture back. SpotterCore's fakes are in `SpotterCoreTesting`.
- A test that waits on the glasses must wait for a state, never for a time. `status("...") { ... }`,
  `events.expect([...])`, `rig.reach { ... }` and `waitUntil` do that.
- A test must not start the older iPhone recogniser for a language the simulator knows: the phone's question
  "allow speech recognition?" cannot be answered from a script, and stays on the simulator's screen until the
  simulator is restarted.

## Measured on simulated glasses

On one Mac, 2026-11-28, iPhone 17 Pro simulator, iOS 26.5. These are facts about the simulated glasses, not
about real ones.

| What | Measured |
|---|---|
| Hosted tests | 130 tests in about 3 minutes: 129 with no brain named, and the one that runs against the repository's fake brain (16 seconds by itself). With 128 of them, three whole runs in a row with no failure; with 130, two more whole runs of the 129 that need no brain, and the one against the fake brain by itself. Before those, one run in which one test failed once: it compared two counts of the camera while a frame was between them, and now waits until none is. In one of the first three, `xcodebuild` spent ten more minutes "collecting diagnostics from simulator" after every test had passed, gave that up and reported success; why it began is not known. |
| A session in the running app | With simulated glasses and the stand-in guide: the phone's sound, the voice (at no volume) and the loop all real. A typed question was answered with a 41 KB picture attached. |
| The iPhone's recogniser, on the Mac | `hear-on-mac.sh`, the Mac's own voice, seven sentences: both engines wrote all seven, and SpotterCore made the right thing of each. From the end of the speech to the words being taken: 0.7 to 1.5 seconds with `speech`, under 0.8 with `dictation` (two runs). |
| A clean build of the app and the tests | About 20 seconds, with the kit already fetched. |
| A session from `start` to a running stream | About 1.1 seconds. |
| A frame as JPEG | 720 x 1280, about 43 KB. Every frame decoded in software. |
| A still from the stream | 1600 x 1200 test picture, brought to 1280 x 960: 66 KB after 0.02 to 0.03 seconds. |
| The full photo, with the stream stopped and brought back | 4032 x 3024 test picture, brought to 1280 x 960: 73 KB after about 0.2 seconds. |
| The app with simulated glasses | Started, showed the stream's picture, and was still up and decoding after 40 seconds. |
| Folding | The hinge reads closed and the link stays up. Switching off drops the link. That is how the two are told apart here; real glasses may differ. |
| An app that is not registered | Is shown no glasses at all. Once registered, the camera and the microphone read as denied until asked for. |
| Several stills asked for at the same moment | Came back damaged. The camera now waits for one to land before it asks for the next. |
