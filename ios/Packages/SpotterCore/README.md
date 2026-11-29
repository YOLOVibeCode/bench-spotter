# SpotterCore

The logic of the iPhone app, with no hardware in it. It decides what was said, takes the picture, asks the brain,
cuts the answer into sentences, and keeps the place in a walkthrough. It has no microphone, no speaker, no
glasses and none of Meta's kit in it, so it builds on the Mac and its tests run there in a few seconds.

The specification is the [README](../../../README.md) at the top of the repository. Its table "What you can say"
is what this package implements, row by row.

## Test

```
cd ios/Packages/SpotterCore
swift test
```

No simulator, no audio, no kit, no Claude. The tests of the brain client start a small server on the Mac's own
address for a moment; nothing leaves the Mac.

One more suite is skipped unless it is asked for: a whole session over real HTTP against the repository's
fake brain. Start that brain with a test token, then give its address and the token:

```
cd brain && npm run fake -- --port 8791 --token <test token>
cd ios/Packages/SpotterCore
BENCH_SPOTTER_BRAIN_URL=http://127.0.0.1:8791 BENCH_SPOTTER_BRAIN_TOKEN=<test token> swift test --filter AgainstARunningBrain
```

To check that it also builds for the iPhone. Pass the path options: without them `xcodebuild` writes into
the Library folder of your home.

```
xcodebuild build -scheme SpotterCore -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath ../../build/derived -clonedSourcePackagesDirPath ../../build/packages \
    -packageCachePath ../../build/package-cache
```

`ios/scripts/core-test.sh` runs the tests with the build output in `ios/build` (git-ignored), or wherever
`BENCH_SPOTTER_BUILD_DIR` says. The package manager's cache, its settings and its list of trusted packages
go there too. A plain `swift test` writes into `.build` in this folder, which is git-ignored too, and keeps
those three in the Library folder of your home (`--cache-path`, `--config-path` and `--security-path` move
them).

## What is in it

| File | What it does |
|---|---|
| `SpotterSettings.swift` | Every number and choice the first run on glasses has to settle, with its first guess. |
| `Types.swift` | What was heard, what it means, the six tones, the place in a walkthrough. |
| `KeyWordMatcher.swift` | Finds the key word, however the recogniser spelled it. |
| `Phrases.swift`, `ReplyGrammar.swift` | The fixed phrases ("next", "go back" ...) and the shapes of a reply ("yes", a reading). |
| `IntentParser.swift` | Text in, meaning out: the whole table "What you can say", the guide's own voice, the end of a question. |
| `EnergyVAD.swift` | Voice or quiet, from how loud the microphone is. For the set-ups that give the phone sound. |
| `SentenceChunker.swift` | Cuts an answer into sentences as it arrives, for the voice. |
| `SSEParser.swift` | Reads the brain's event stream. |
| `BrainTypes.swift`, `BrainClient.swift`, `HTTPBrainClient.swift` | The four calls to the brain, and what a failure sounds like. |
| `PairingLink.swift` | The brain's address and token as one link. |
| `Seams.swift` | The interfaces to the hardware: hearing, speaking, tones, the camera, the clock, the glasses. |
| `VoiceLoop.swift` | The one loop that owns a session. |

`SpotterCoreTesting` is a second library with a fake for each interface, a clock that tests move by hand, and
two brains that need no Claude: one that says what a test tells it to, and one that walks a made-up desk lamp
through a path, a checklist and a fault-finding procedure. The app's own tests use them too.

## How the app uses it

One `VoiceLoop` is one session. The app gives it an adapter for each interface and lets it run:

```swift
let link = try PairingLink(pastedText)                       // benchspotter://pair?url=...&token=...
let loop = VoiceLoop(
    settings: settings,
    brain: HTTPBrainClient(pairing: link, timeouts: settings.brainTimeouts),
    speech: speaker, tones: tonePlayer, pictures: camera)
Task { for await now in await loop.snapshots() { show(now) } }   // the Session screen
await loop.run(hearing: recogniser, glasses: glassesEvents)       // returns when the session has ended
```

`await loop.end()` is the Stop button.

## The rules, in short

The wearer's words reach the loop as text. This is what it does with them.

- **The key word** ("Okay Spotter", and the spellings in the settings) starts a question. The words after it are
  taken down until the wearer has gone quiet, then sent with a fresh picture. "Guide me through ..." is such a
  question.
- **In a walkthrough**, while the guide is idle, these need no key word: "next" ("done", "okay"), "go back",
  "where was I", "look", "leave this walk", "say that again", "tell me more".
- **After the guide asked something**, for two minutes, a short reply needs no key word: "yes" or "no", a
  reading, "it says ...", a choice. Which of these is taken depends on what the guide asked for. Later, or
  longer (more than ten words), it needs the key word.
- **A yes or a no** is a reply that begins in one of these ways. Yes: "yes", "yeah", "yep", "yup",
  "correct", "affirmative", "right", "sure"; "it did", "it does", "it is", "it has", "it was", "they are",
  "they do"; "I do", "I can", "I did", "I have", "I hear it", "I see it". No: "no", "nope", "nah",
  "negative", "not yet", and each of the others with "not" ("it didn't", "it is not", "they aren't",
  "I don't", "I can't", "I cannot", "I have not"). More words may follow ("I don't hear it"). Talk that
  only begins with "I" is not a reply ("I need the other screwdriver").
- **After any answer**, for 12 seconds, a follow-up of two or more words needs no key word.
- **"Stop" and "goodbye"** always need the key word. The key word may come in a piece of text of its own,
  with "stop" in the next one.
- **The guide's own voice.** While it speaks, only the key word with "stop" or "goodbye" is acted on. For two
  seconds after, nothing without the key word is. For eight seconds after, text that repeats a run of its
  last answer is dropped: text that begins with one of the answer's words and goes on as the answer did,
  word for word (in five words or more, one in five may differ). A reply or a follow-up that only uses
  some of the guide's words is the wearer's: "Yes, it is." after "Is it screwed in firmly?", "And the one
  next to it?" after an answer that named the neighbour. What cannot be told apart is a reply that is
  exactly the guide's own last words; said with the key word, or eight seconds later, it is taken.
- Everything else is ignored.

A fresh picture goes with a question, a follow-up, a reply, "look" and "next". None goes with "go back",
"where was I", "tell me more" or "leave this walk". "Say that again" is answered from the phone's memory and
sends nothing.

A double tap stops the answer if one is being spoken; otherwise it is "next" in a walkthrough and "look"
outside one. A short press of the capture button is "look".

### An answer that may not be spoken when it arrives

A step must never move on unheard. Three things can keep an answer from being spoken: a pause, glasses
out of reach, and the key word heard while the answer is being fetched (the wearer may be about to speak).

- When nothing of the answer has been spoken yet, its sentences are kept and spoken whole when the pause is
  over (after the "listening" tone), or when nothing followed the key word.
- When a question did follow the key word, it takes the place of the answer that gave way. So does anything
  else that is said then, and a double tap. There is one exception: an answer that had arrived in full and
  had moved the walkthrough (its state names another walkthrough or step than before). The brain has counted
  that step, so it is not dropped. It is spoken first, and the answer to the new question follows it. "Say
  that again" then repeats the answer to the question. When the new question cannot speak either, because
  of a pause, the step is spoken after the pause.
- An answer that was still arriving when the new question took its place is cancelled. The brain then puts
  its step back by itself, and the next "next" gives it.
- When the words were taken and nothing has gone to the brain yet, the turn is dropped: no picture is
  taken and nothing is sent while the session waits. Nothing has moved, so the wearer says it again.
- When the answer was cut short in the middle, it is not spoken again. "Say that again" has all of it.
- An answer the wearer stopped (the key word and "stop", a double tap) stays unspoken. So does a step that
  was still waiting to be spoken first: it is not spoken later, in front of another answer.
- When the brain failed meanwhile, the sentence about that is kept and spoken the same way. It is not an
  answer: no window for a follow-up opens after it.

An answer the brain ends before it is complete (`done` with `interrupted`) is not taken for a whole one:
what arrived is spoken, then the "connection lost" tone and "The answer was cut off."; it opens no window
for a follow-up and is not kept as the words of the step. An answer with no words in it gets the error
tone and "I have no answer to that. Ask again."

### The end of a question

A question may come in several pieces, with pauses. It ends:

- with text only (the glasses' recogniser): 1.5 seconds after a finished piece of text, or 2.5 seconds after
  text that was never finished;
- with sound (the stream and headset set-ups): 1 second after the microphone went quiet, once the text is
  finished. While the microphone hears a voice the question goes on;
- 3 seconds, in both cases, when the words so far stop on "and", "the", "um" and the like.

Every one of these numbers is a setting.

### Tones

| Tone | When |
|---|---|
| listening | The session has started: the brain is ready and, with `run`, the recogniser listens. Also when a paused session resumes or the glasses come back. |
| heard | The words were taken: at the end of a question, or at once for "next", a reply, a tap. |
| working | The brain says it is looking something up. |
| error | The brain reports a problem, or refuses the call, or something other than the brain answered; the recogniser could not start or gave up; an answer had no words. One sentence is spoken after the tone. |
| connection lost | The brain cannot be reached, an answer broke off or was cut off by the brain, the glasses dropped out, or the session was paused. |
| ended | The session has ended. |

With `run`, the brain and the recogniser start side by side, and `run` waits for neither: it returns as
soon as the session has ended, also when the brain has not answered its start. A recogniser that was
still starting then is stopped once it has started. At the end the "ended" tone plays, the session is
forgotten and whoever watches the loop is told; only then is the brain told, twice if need be, and a
brain that could not be told is in `snapshot.lastError`. The call that tells the brain runs in a task of
its own: `run` cancels the tasks that heard "goodbye" or took the stop from the glasses, and the call must
not be given up with them.

### What a session keeps

The loop remembers the last question and answer, the walkthrough and step, and the words of the current step.
That is what lets it repeat an answer, and answer "where was I" when the brain cannot be reached. The step also
goes to the brain with each question, so that a brain that was restarted can find the place again. All of it
is in memory only and is dropped when the session ends.
