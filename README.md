# bench-spotter

A hands-free guide for bench work. You wear Ray-Ban Meta glasses, look at the thing you are working on, ask a
question aloud, and hear the answer in the glasses. The answer comes from Claude, which is given a picture of what
you were looking at and your own notes about the equipment. Ask to be guided and it walks you through a job one
step at a time.

The name: a spotter stands beside you, watches the work and tells you what you cannot see for yourself.

**Status (2027-01-02): built and tested without glasses. The app has been signed, installed and started on a real iPhone; nothing else has been tried on a phone, and nothing on real glasses.**
The brain runs as a login service of the owner's Mac, and it and the desk client can be used from a terminal today. It can keep a bench log of every session on the Mac, when the owner switches that on. The app passes its tests on simulated glasses.
This file is the specification. The section [State](#state) says what exists and how far each part has been
proven. Where it says "not known", nobody has tried it on real glasses.

Not affiliated with Meta, Ray-Ban or Anthropic.

## The goal

The owner repairs laser tag equipment: vests, and the guns that plug into them. The wish, in the owner's words: look
through the packs and, while going through them, ask questions. Both hands are on the work, so **hands-free is the
point**, not an extra.

Three things the owner wants to say, and what each one needs:

| The owner says | Kind of help | What it needs |
|---|---|---|
| "I'm looking at this and I want to figure out how the signal goes from the gun to the front. Guide me through it." | A walk along a path, part by part. | The path in the notes; a picture at each part to confirm it is the right one. |
| "I'm going to look through this pack. Tell me what would be next to make sure it's sturdy and stable." | A walk down a checklist. | A checklist in the notes; "next" to move on; a picture when a check is visual. |
| "How do I go about starting to fix the comms issues?" | A fault-finding walk: each answer picks the next step. | The procedure in the notes; yes-or-no answers and readings spoken back. |

All three are **walkthroughs**: the guide gives one step, waits, and moves on when told. A single question
("what is this connector for?") is the other kind of help, and can be asked at any time, also in the middle of a
walkthrough.

## A session

1. The phone is in a pocket. "Hey Meta, start Bench Spotter." (Until starting by voice works: one tap in the app.)
2. A short tone: the guide is listening.
3. Look at a board. "*Key word*, what is this connector for?" A tone, then a spoken answer.
4. "And the one next to it?" within a few seconds. The guide remembers what was just said.
5. "*Key word*, guide me through checking the comms." The guide answers "Step 1 of 34: ..." and waits.
6. Do the step. "Next." The guide gives step 2. No key word is needed for "next" during a walkthrough.
7. The guide asks "Did the message go away?" Do the check, then "Yes." It picks the next step from the answer.
8. "Where was I?" after an interruption. "Go back." "Say that again." "Tell me more."
9. "*Key word*, goodbye", or tap and hold the temple of the glasses. The session ends.

## What you can say

| Say | When | What happens |
|---|---|---|
| *Key word*, then a question | Any time the guide is not speaking | A picture is taken at the end of the question. Answer in one to three sentences. While the guide speaks, only "stop" and "goodbye" are acted on. |
| *Key word*, guide me through ... | Any time | A walkthrough starts: "Step 1 of N". |
| A follow-up with no key word | For 12 seconds after an answer, from two seconds after the guide stopped speaking | Treated as a question about the same thing. A picture goes with it. |
| "Next" (also "done", "okay") | In a walkthrough | The next step. A fresh picture goes with it. |
| "Go back" | In a walkthrough | The step before. |
| "Where was I" | In a walkthrough | The current step again, and what comes after. |
| "Look" | In a walkthrough, or after the key word | A fresh picture; the guide says what it sees and whether the step looks right. |
| "Yes", "no", "I do", "I can't", a reading ("three point three volts"), "it says ..." | After the guide asked for it, for two minutes, from two seconds after the guide stopped speaking | The answer to the guide's question. After two minutes it needs the key word. A reply that is word for word what the guide just said needs the key word too. |
| "Say that again" | After an answer | The last answer is repeated from the phone. Nothing is sent. |
| "Tell me more" | After an answer | The longer answer, up to eight sentences. |
| "Leave this walk" | In a walkthrough | The walkthrough ends. The guide remembers where it was if you come back, until the session ends or the brain is restarted. |
| *Key word*, "stop" | While the guide is speaking | It stops speaking. |
| *Key word*, "goodbye" (also "end session") | Any time | The session ends. |
| Double tap on the temple | Any time | Stops the answer if one is being spoken; otherwise "next" in a walkthrough, "look" outside one. |
| Short press of the capture button | Any time | "Look": a fresh picture goes to the guide. |

The guide never hears a bare "next" outside a walkthrough, and a bare "yes" only while it is waiting for an answer
to its own question. It does not act on its own voice.

## Requirements

### Must have

| # | Requirement | How it is checked |
|---|---|---|
| R1 | Hands-free once a session runs: nothing needs the phone's screen. | A 20-minute bench session with the phone locked in a pocket. |
| R2 | Ask aloud, hear the answer in the glasses. | Ten questions in a row at the bench. |
| R3 | Each answer uses a picture from the glasses' camera, taken when the question is asked. | Questions that can only be answered from the picture ("what colour is the wire on pin 1?"). |
| R4 | Each answer uses the owner's notes: a folder of documents on the owner's computer (the *knowledge folder*). | Questions that can only be answered from the notes. |
| R5 | Follow-up questions work: a session keeps its conversation. | "And the one next to it?" |
| R6 | A sound for every state: listening, question heard, working, error, connection lost, session ended. | Nobody looks at a screen during the bench session. |
| R7 | Answers are for the ear: one to three sentences. "Tell me more" gives the long answer. When the picture is not clear enough, the guide says so and does not guess. | Listen to the ten answers; one question with the camera covered. |
| R8 | No new pay-per-use bill by default (see [Brain](#2-brain)). | The default setup uses no API key. |
| R9 | Nothing is kept on the phone or the Mac by default: pictures, audio and the conversation are dropped when the session ends. The owner may switch on the bench log on the Mac (decided 2027-01-02): then the brain keeps the words and, as set, the pictures of each session in a folder of the notes, and a sheet of what the guide recorded; the app says so on the Session screen. Audio is never kept, and nothing is kept on the phone. What the answering service keeps on its side is in [PRIVACY.md](PRIVACY.md). | Look on the phone and the Mac after a session: with the log off, nothing; with it on, only the log folder has changed. |
| R10 | The answer starts within 5 seconds of the end of the question. This is a target, to be measured. | Timed over the ten questions. |
| R11 | Walkthroughs: asked to be guided, the guide finds the procedure in the notes and gives one step per answer, "Step N of M". | The three examples in [The goal](#the-goal). |
| R12 | In a walkthrough, "next", "go back", "where was I" and "leave this walk" work without the key word. "Next" always moves on; the guide never holds the wearer at a step. | A 34-step procedure walked with "next" only. |
| R13 | When a step has a check, the guide asks one question, hears "yes", "no" or a reading without the key word, and picks the next step from it. When the check is a measured value, it asks for the value and judges it against the notes itself. | A fault-finding walk where an answer skips steps. |
| R14 | A question in the middle of a walkthrough is answered and the walkthrough stays where it was. A walkthrough survives a paused session, a lost connection and a restart of the brain. | Ask a side question at step 5, then "next"; restart the brain at step 5, then "where was I". |
| R15 | When the notes have no procedure for what was asked, the guide says so first. It may then offer a list put together from the notes, and says that it was put together. It never invents a part number or a value. | Ask for a walkthrough the notes do not have. |

### Later, each with the sign that it is time

| Feature | Build it when |
|---|---|
| "Read that": a full-resolution photo for small print. Built as a switch; off until needed. | The first run shows a stream picture cannot read part numbers. |
| "Save that": a dated note and the picture go into the equipment's record. | The owner wants to keep something from a session. |
| The guide can do things, such as run a check on the bench computer. | A question in a session needed live data, not notes. |
| The API brain (brain B). | R10 fails with brain A on the owner's ears, and the owner says yes to pay-per-use. |
| A careful answer on request ("think it through"), from a slower model. | The fast model gives a loose or wrong answer in real use. |
| A second knowledge folder, for other kinds of work. | The owner uses the guide away from this bench. |
| A camera that is started for each question, in place of one that stays on. | An hour at two frames a second still empties the glasses (U4). |

### Out of scope

- Understanding continuous video. The guide looks only when asked.
- Recording in the background, identifying people, or anything the wearer did not start.
- Controlling equipment. The guide advises; the wearer does.
- An App Store release (Meta's kit cannot be published there today), Android, and the screen of Meta Ray-Ban Display
  glasses.

## How a question travels

```mermaid
sequenceDiagram
    participant G as Glasses
    participant P as iPhone app
    participant B as Brain (owner's Mac)
    participant C as Claude
    P->>B: start (when the session begins)
    B->>C: start a conversation, read the notes it will need
    G->>P: speech
    P->>P: hears the key word, or "next", or a reply; takes the words as text
    P->>G: tone: heard
    G->>P: one picture from the camera
    P->>B: ask: words + picture + session id
    B->>C: the words and the picture, in the same conversation
    C-->>B: one state line, then the answer as it is written
    B-->>P: state (walkthrough, step, what it waits for), then answer text as it arrives
    P->>G: spoken answer, a sentence at a time
    P->>B: end (when the session ends)
```

## Parts

```
brain/    the answering service for the Mac, and a desk client to try it with no phone and no glasses
ios/      the iPhone app
docs/     design notes, the first run on glasses, how to test
```

### 1. iPhone app

Swift, iOS 26 or later, built on Meta's Wearables Device Access Toolkit (Swift package
`meta/meta-wearables-dat-ios`, pinned to an exact version). The project file is generated from `ios/project.yml`
with XcodeGen and is not committed.

**Two layers.**

- `ios/Packages/SpotterCore`: everything that is logic and nothing that is hardware. The key word and the commands,
  the reply window, the filter for the guide's own voice, the walkthrough state, cutting an answer into sentences,
  the event-stream reader, the brain client, and the one loop that owns the session's state. It builds on the Mac
  and is tested there in seconds.
- `ios/BenchSpotter`: thin adapters around the glasses, the microphone, the speech recogniser, the speech
  synthesiser and the tones. Each one sits behind a small interface from SpotterCore and has a fake for tests.

**Hearing the wearer: three set-ups behind one setting.** Nobody has heard any of them on glasses, and Meta's own
guides pull in two directions, so all three exist and the first run picks one. A change takes effect at the next
session.

| Set-up | The words come from | Sound to the glasses | Start with the phone locked |
|---|---|---|---|
| `glasses` | The speech recognition on the glasses (beta in Meta's kit). | Full quality. | Yes. |
| `stream` | The microphones' sound carried on the camera stream (beta), recognised on the iPhone. | Full quality. | Yes. |
| `headset` | The glasses as a Bluetooth headset, recognised on the iPhone. | Voice quality (mono). | No: the microphone cannot be opened from a locked phone. |

The iPhone recogniser is Apple's `SpeechAnalyzer`, on the device, with the older `SFSpeechRecognizer` as a second
choice. The glasses' recogniser is reported to stop sending text about a minute after it starts, so the app restarts
it on a timer.

**The key word.** One setting, with a list of spellings the recogniser may write for it. Outside a walkthrough
nothing is acted on without it, except a follow-up in the 12 seconds after an answer.

**The guide's own voice.** The glasses' microphones hear the answer being spoken. While it speaks, and for two
seconds after, the app acts only on the key word followed by "stop" or "goodbye" (the two may arrive as two pieces
of text), and it drops text that repeats a run of what it just said, word for word. A question after the key word
while the guide is speaking is dropped without a sound; whether it should stop the voice instead is an open decision.

**The picture: two ways behind one setting, and a third on request.**

| Way | What it is | Notes |
|---|---|---|
| `frame` | The newest frame of a camera stream kept running at a low frame rate. | The stream is compressed (HEVC) so that it keeps arriving with the app in the background; the app decodes it. |
| `still` | A still taken from the running stream when the question ends. | No decoding. Its size and delay on real glasses are not documented. |
| `photo` | A full-resolution photo, for "read that". | The stream has to stop first and other features have to be restarted after. Off by default. |

**The camera link: a setting.** From version 1.2.0 Meta's kit can carry the camera over a direct Wi-Fi Aware
link (experimental, iOS 26.5 or later), so the phone stays on its own Wi-Fi and keeps reaching the brain. The
first stream with a pair of glasses brings a request to pair, with a code. With the phone in hand the app shows
the code and asks "Pair the camera link?"; a stream that is starting waits for the answer. With the phone put
away nobody can read the code, so the app turns the request down at once and the kit uses the glasses' own
hotspot for that stream, as before. The setting `hotspot` turns every request down. The Glasses page of
Settings shows which way the camera came.

A fresh picture goes with a key-word question, "look", "next" and a spoken reply. It does not go with "say that
again", "where was I", "go back" or "tell me more". Pictures are sent at no more than 1,280 pixels on the long side.

**Speaking.** The iPhone's built-in voices, fed a sentence at a time as the answer arrives, played through the
glasses.

**Tones.** Six short generated tones (listening, heard, working, error, connection lost, ended), played on one
audio engine that runs for the whole session. The listening tone comes when the brain, the glasses and the
recogniser are all ready. A pause sounds like a lost connection, and coming back sounds like listening. An answer
that the brain cut off gets the connection-lost tone and "The answer was cut off."; an answer with no words gets
the error tone.

**A step never moves on unheard.** Nothing is sent, and no picture is taken, while the session waits (a pause,
glasses out of reach, no network). An answer that arrives while it may not be spoken is spoken afterwards when
nothing of it had been heard. A step that arrived in full and was then displaced by a new question is spoken
first, and the answer to the question after it. Only the key word and "stop" drop it.

**Screens.** The app is used with the phone in a pocket; the screens are for setup and fault-finding.

- *Session*: the state in one word with a sign in its colour, a line about the glasses, Start and Stop; a card
  with what is still to set up (brain, registration, camera, microphone), each line opening where it is done;
  the walkthrough and step, the last question and answer. The typing field and the details are folded away.
- *Settings*: brain address and token (pasted as one pairing link, kept in the Keychain, then checked at once),
  the glasses, key word and its spellings, voice, the version. The hearing set-up, the picture way, the windows
  and sound are on its Advanced page.
- *First run*: the checks in [First run on glasses](#first-run-on-glasses), each with a button and a result, so the
  open questions are answered with this app and not with a separate sample.
- *Simulated glasses* (debug builds): Meta's Mock Device Kit, fed from the phone's own camera and microphone. The
  whole loop can be tried on a real phone with no glasses.

### 2. Brain

A small service on the owner's Mac (`brain/`: Node 26, TypeScript run directly, no dependencies to install). It
takes the wearer's words and a picture and returns the answer as text that arrives as it is written.

**Calls.** The same for every brain, so one can replace another. Every call carries
`Authorization: Bearer <token>`; the token is made on first start and lives in a file outside the repository.

| Call | The app sends | The brain returns |
|---|---|---|
| `POST /start` | `session`; `resume` (optional: `walk`, `step`, `total`, the walkthrough the app remembers; used only when the brain does not know the session) | Starts the conversation and has it read the notes it will need. `200` when ready, with `brain` and `model`. |
| `POST /ask` | `session`; `text`; `kind` (`question`, `reply`, `command`); `command` (`next`, `back`, `where`, `more`, `look`, `leave`) when it is one; `image` (JPEG, base64, optional); `detail` (`short`, `long`); `resume` as for `/start` | An event stream, below. A second `/ask` for the same session replaces the one still running. A session the brain does not know is started first; the stream then begins with `working`. |
| `POST /end` | `session` | Ends the conversation. Nothing of it is left on the Mac. |
| `GET /health` | | `version`, `brain`, `model`, and whether Claude Code is signed in. |

**Events on `/ask`** (server-sent events; a comment line every 5 seconds keeps the link open):

| Event | Data | Meaning |
|---|---|---|
| `meta` | `walk`, `step`, `total`, `expect` (`none`, `yesno`, `reading`, `choice`), `look` | Sent before any text. `walk` not `none` switches walkthrough words on; `expect` not `none` opens the reply window. While the guide only offers a walkthrough, `walk` stays `none` and `expect` is set. It can come again in the same answer: when Claude corrects itself, when the answer ends with a question that its state line did not wait for, or when an answer that had moved the step was cut off. The last one counts. |
| `working` | | The brain is looking something up. The app plays the working tone. |
| `text` | `text` | A piece of the spoken answer. |
| `done` | `interrupted`, `firstTextMs`, `totalMs` | The answer is complete, or was replaced or cancelled. |
| `error` | `code` (`not_signed_in`, `busy`, `timeout`, `brain_restarted`, `bad_request`), `say` | `say` is one sentence the app can speak. It ends the stream; no `done` follows. |

Closing the connection cancels the answer. A call the brain refuses is answered with a status that is not 200 and
the body `{code, say}`; the code is `unauthorized` when the token is missing or wrong. `not_signed_in` also covers a
Claude Code that started with a key, a tool or a connector the brain did not ask for. `busy` also means that the
plan's limit is reached. One session is live by default: a new session id ends the old one.

**How the brain talks to Claude.** The brain adds a short set of rules for the guide (`brain/prompt/guide.md`): answer
for the ear; notes before general knowledge; say when the picture is not clear enough; never invent a part number or a
value; say the hazard when a question touches a battery or mains power; never describe or identify people; how
walkthroughs go. Claude starts every reply with one state line that the brain removes and turns into the `meta` event:

```
@@ walk=<id|none> step=<n>/<total> expect=<none|yesno|reading|choice> look=<yes|no>
```

When the line is missing the brain keeps the last state and passes the text on once that part of the answer is
complete; words that come before a look-up without a state line are not passed on. If the conversation is lost, the
brain starts a new one and tells it which walkthrough and step the wearer was on. Three things the brain does not
leave to the rules:

- An answer that was cut off does not count: the step stays where it was, and the next "next" gives the step nobody
  heard.
- A side question, "look", "tell me more" and "where was I" do not answer the guide's own question. When the reply
  stays on the same step and its state line waits for nothing, the brain keeps what the guide was waiting for, so
  the app goes on listening for the wearer's answer.
- An answer that ends with a question is always waited for: when its state line said `expect=none`, the brain sends
  a second `meta` with `expect=choice`.

- **Brain A (the default): the owner's own Claude Code, run on the Mac inside the knowledge folder.** One process
  per session, kept warm, started with only three tools (read a file, list files, search files), no other tools, no
  connectors, no session file, and none of the owner's personal Claude Code settings. It uses the Claude plan the
  owner already pays for, so there is no new bill; the brain refuses to start if an API key is in its environment. It can see paid extra
  usage only on a request that already used it; it then stops asking until the plan's window has reset, or until
  it is started again. To never pay, switch extra usage off in the Claude account.
  The brain never reads, stores or forwards a login. This is one person using their own Claude Code on their own
  computer for themselves. Anyone who wants to offer this to other people uses brain B.
- **The model is a setting.** Measured on the owner's notes with real pictures (see [Measured so far](#measured-so-far)):
  the fast setting (`claude-sonnet-5`, thinking off) started every answer in under a second; the careful setting
  (`sonnet`, which thinks first) took 2 to 7 seconds on questions with a picture. The default is fast.
- **Fake brain.** Fixed answers and a scripted walkthrough, for the app's tests and for trying the app with no
  Claude at all.
- **Brain B (later): the Claude API, called directly.** Pay-per-use, so it needs the owner's yes and a spending
  cap on its key.

The brain listens only on the address in its settings (the Mac's own address by default; the owner's private
network address to reach it from the phone). It is never open to the internet. The link is plain HTTP: use an
address on a network that encrypts by itself (a VPN), not a shared Wi-Fi.

### 3. Knowledge folder

A folder on the owner's Mac with notes, checklists and equipment records. Its path, and the list of files the brain
reads at the start of a session, are in the brain's settings file, outside this repository. This repository never
contains the folder and never quotes it. The brain refuses the home folder as the knowledge folder, a knowledge
folder that holds the brain's own settings file, and one with a `.claude/settings.json` in it, because Claude Code
would load that file and run its hooks.

A walkthrough is only as good as the procedure behind it. Where the notes have a numbered procedure the guide
walks it. Where they have none, requirement R15 applies. A short **bench brief** in the knowledge folder (one file
with the walkthroughs written out, and the rules for hands-on work) is the place to put the ones the owner wants.

### 4. Desk client

`brain/bin/spotter` talks to the brain from a terminal on the Mac: type what you would say, attach a picture file,
hear the answer through the Mac's speaker. It is how the brain and the walkthroughs are tried with no phone and no
glasses, and how a new procedure in the notes is rehearsed before it is used at the bench.

## What Meta's kit provides

Read from Meta's developer documentation (version 1.1) and the kit's own interfaces (version 1.1.0), 2026-11-28;
brought up to version 1.2.0 (documentation and interfaces) on 2026-12-20. The interfaces were compiled and run
against simulated glasses. Nothing here has been tried on real glasses.

| Subject | What the documentation and the interfaces say |
|---|---|
| Glasses | Ray-Ban Meta Gen 1 and Gen 2, Ray-Ban Meta Optics, Meta Ray-Ban Display, Oakley Meta HSTN, Oakley Meta Vanguard. |
| The package | A binary Swift package. Each release is its own tag; the main branch has no package file, so the app pins an exact version. iOS 17.2 or later, device and simulator. |
| Developer mode | Switched on in the Meta AI app. An unpublished app can then register and use the glasses with no review by Meta. Only one third-party app stays registered at a time. |
| Registration and permissions | Both open the Meta AI app. They belong to setup on the phone, not to a hands-free session. |
| Camera stream | 360 x 640, 504 x 896 or 720 x 1280, at 2, 7, 15, 24 or 30 frames a second. Uncompressed frames stop arriving when the app leaves the foreground; the compressed (HEVC) stream keeps arriving and the app decodes it. There is no "latest frame" call: the app keeps its own. |
| Camera link | The guides differ. One says quality is limited by Bluetooth; another says the stream runs over a Wi-Fi network that the glasses host and the phone joins, which needs the Hotspot Configuration capability and the Local Network permission. From 1.2.0 (experimental, iOS 26.5 or later): when the app declares Wi-Fi Aware in its Info.plist and entitlements, the stream uses a direct Wi-Fi Aware link and the phone stays on its own network. The first stream with a pair of glasses asks to pair, with a code for the app to show; the app confirms or declines, and with no answer within 60 seconds the kit falls back to the hotspot. A missing Local Network permission has its own error. 1.1.1 lifted a 500 kbps cap on the stream. |
| Stills and photos | A still from the running stream (JPEG or HEIC; size not documented; fails after 10 seconds). A separate full-size photo, beta, up to 4032 x 3024: the stream has to stop first, one at a time. |
| Sound | The kit plays no sound: the app uses the iPhone's audio session. The Bluetooth voice mode (microphone and mono output) and the high-quality output mode exclude each other. Microphone sound can also ride on the camera stream (beta) without the voice mode. |
| Speech | Recognition on the glasses, beta: text with partial and final results. No language setting, no custom vocabulary, no wake word. Reported to stop sending text about a minute after it starts. |
| Start by voice | "Hey Meta, start *app name*" opens the app, also when it was not running. Experimental. It needs a project in the Wearables Developer Center and a version on a testing release channel. The app must answer every such start exactly once. |
| Touch and buttons | Beta. A double tap on the temple arrives as "select"; the capture button reports short press, hold and double press. A single tap pauses or resumes the session and tap-and-hold stops it; the app receives neither. |
| Session | Started, paused or stopped, with no reason given. Folding the glasses stops it, and opening them does not restart it. After a pause the beta features have to be started again. From 1.2.0 a session refused because the glasses are not worn says so, and a stream the glasses end (a camera fault, another app, heat) stops with an error instead of staying paused. |
| Testing | Mock Device Kit: simulated glasses inside the app. Camera feed from a video file or the phone's camera, a still, scripted speech text, taps, pause, fold, heat, battery, denied permissions. It cannot inject microphone sound. Tests that use it run inside the app on a simulator. |
| Distribution | The App Store is not supported at present. Testers are invited by email to one private release channel. |
| Terms | The kit and its samples come under Meta's developer terms, not an open-source licence. Sample code may not be copied into an open repository. The terms ask for a privacy policy and limit what data from the glasses may be used for. |
| Acceptable use | Meta encourages "guided procedures" and "context on demand: the wearer points at something and asks; your app answers. Deliberate, not ambient." No covert capture, no identifying people. |

## Measured so far

On the owner's Mac, 2026-11-28. Every figure is one to seven samples from one afternoon.

**Time from sending the words to the first word of the answer, brain A, in the owner's real knowledge folder with
real pictures.** The phone's own share (hearing the end of the question, the network) comes on top; with the iPhone
recogniser on synthetic speech that was 0.7 to 1.7 seconds.

| Kind of turn | Careful (`sonnet`) | Fast (`claude-sonnet-5`, thinking off) |
|---|---|---|
| "Next" | 1.0 to 2.2 s | 0.5 to 0.7 s |
| Question with a picture | 2.1 to 4.3 s | 0.5 to 0.6 s |
| Start of a walkthrough, with a picture | 6.9 s | 0.5 s |
| "Where was I" | 0.4 to 0.6 s | 0.7 s |
| First question of a session, notes not read beforehand | 5.8 s | not measured |
| First question of a session, notes read at `/start` | 2.3 s | not measured |

- The smaller, cheaper model was slower than the careful one on picture turns (3.5 to 10 s). It is not offered.
- The state line was there in 102 of 103 turns over 12 runs. "Go back", "where was I", a side question, "tell me
  more", a second walkthrough and a restart of the process all held.
- Brain A refused to write a file and to run a command when asked to, and wrote nothing in the knowledge folder.

**Simulated glasses.** A test app linked to Meta's kit built for the simulator from the command line, and 15 tests
against the Mock Device Kit passed in 44 seconds: stream, still, speech text, double tap, pause, fold, heat, denied
permission.

**The brain as built, the same evening.**

- The manual check on made-up notes (`npm run check:live`) passed R11 to R15 and its picture question twice in a
  row on the fast setting and once on the careful one, on the rules as they are now. First words with no look-up:
  0.4 to 0.6 seconds in the middle, 1.5 to 1.8 seconds at the slowest. The runs, and the one that failed before the
  last rule change, are in `docs/brain.md`.
- The three examples in [The goal](#the-goal) were asked through the desk client in the owner's real knowledge
  folder, with a real picture: each started the right walkthrough and kept its place through side questions,
  "look", a change of walkthrough and coming back. With four files of notes read at the start, first words came
  after 0.6 to 1.8 seconds, and after 3.7 to 4.9 seconds when the guide looked something up first.

## Not known yet

Each of these can change which setting is right. They are in the order to test them. The *First run* screen has a
check for each one marked there.

| # | Question | Why it matters | Where |
|---|---|---|---|
| U1 | With the phone locked in a pocket, do the session, the camera and the hearing keep running, in each of the three hearing set-ups? | R1 depends on it. | First run |
| U2 | Which link carries the camera on the owner's glasses: Wi-Fi Aware, paired once on the phone, or the glasses' own hotspot? While it runs, can the phone still reach the brain, and how long does the change take? Does a request that was turned down come back at the next stream? | If the phone joins the glasses' Wi-Fi, the brain must be reached over the mobile network. Wi-Fi Aware should keep the phone on its own Wi-Fi. | First run |
| U3 | Can a stream frame or a stream still read small print (chip markings, labels) at bench distance? How large and how late is the still? | Decides the picture way, and whether "read that" is needed. | First run |
| U4 | How long do the glasses last, and how warm do they get, with the camera ready for an hour? | Decides the frame rate of the camera that stays on. A camera started per question is not built (see Later). | First run |
| U5 | How does each recogniser write the key word, part names and numbers? How long after the last word does its final text come? | Decides the hearing set-up and the key word's spellings. | First run |
| U6 | How much of its own voice does the app hear, and can "stop" get through while it speaks? | Decides whether an answer can be interrupted by voice or only by a double tap. | First run |
| U7 | How long from the end of a question to the first spoken word, on the glasses, with each model setting? How much of the plan's allowance does an hour use? | R10, and the choice of model. | First session |
| U8 | Does "Hey Meta, start ..." open the app while the phone is locked? | Hands-free from the very start. | After the Developer Center project exists |
| U9 | Do the double tap and the capture button reach the app on the owner's model, and do speech and touch work in plain developer mode? | The backup for when talking is awkward. | First run |
| U10 | How long does a reply window need to stay open, and does room noise ever get taken for "next" or "yes"? | The numbers in [What you can say](#what-you-can-say) are first guesses. | First sessions |
| U11 | How does a long session behave? Every picture adds to the conversation; the brain starts a fresh one after a set number, once the session has been quiet for 30 seconds and the guide waits for nothing (at twice the number, at once), and carries the walkthrough over. | Sessions of an hour. | First long session |

## State

A part is **built** when its code and tests are in this repository and the tests pass. It is **proven** only when
the owner has done the "proven when" line wearing the glasses. Until then every milestone below is unproven.

| Part | Built | Tested without glasses | Proven when |
|---|---|---|---|
| Brain: calls, events, brain A, fake brain, state line, restart with the walkthrough kept | 2026-11-28 | 521 tests with no Claude (with the bench log, 2027-01-02). The manual check with the real Claude Code on made-up notes passed R11 to R15 twice on the fast setting and once on the careful one. | The three examples run from the desk client against the owner's notes. Done once by the builder on 2026-11-28; the owner has not done it yet. |
| Desk client | 2026-11-28 | Inside the brain's 446 tests. | The owner has walked one procedure with it. |
| SpotterCore: words, windows, own-voice filter, sentences, brain client, the session loop | 2026-11-28 | 240 tests on the Mac; two of them run against the repository's fake brain when one is named. | Ten questions at the bench with the phone in a pocket (R2 to R9). |
| App: glasses session, stream, still, hearing set-ups, speaking, tones | 2026-11-28 | 160 tests inside the app on a simulator against Meta's Mock Device Kit (kit 1.2.0 since 2026-12-20): 159 pass by themselves, one more with the fake brain named. Unsigned builds for a phone succeed, and on 2026-11-29 a signed build was installed and started on a real iPhone (nothing was run in it). The phone's sound in the headset way, a locked phone and Apple's recognisers on a phone were compiled and nothing more. | A 20-minute session without the phone being touched (R1), including a walkthrough (R11 to R14). |
| First run screen | 2026-11-28 | Every check runs to its end on simulated glasses, with its time cut short. | U1 to U6 and U9 are answered in the table above. |
| Camera link over Wi-Fi Aware (Meta's kit 1.2.0) | 2026-12-20 | The pairing rules, the question on the screen and the setting, with requests made up by the tests: Meta's simulated glasses never ask to pair. Glasses that are not worn refuse a session with their own words, and a link that drops three frames in ten still gives a fresh picture, both on simulated glasses. Unsigned builds for a phone succeed, debug and release; a signed one was built with the Wi-Fi Aware entitlement and installed on the owner's iPhone on 2026-12-20, after the owner signed in to Xcode again. | The phone pairs with the owner's glasses once, and U2 shows the brain answering while the camera runs. |
| Brain as a login service of the Mac | 2027-01-01 | Its file, what is read from launchd, and install, status and remove against a stand-in launchd, inside the brain's tests. On the owner's Mac on 2027-01-01: installed, answered with Claude Code signed in, and started again by itself 24 seconds after being killed. | The owner restarts the Mac and the phone reaches the brain without anything being started by hand. |
| Packaging: icon, app colour, launch screen, setup card, Advanced page, version 0.2.0 | 2027-01-01 | The icon and colours are in the built app, white reads on the app's colour, the card's rules (done, to do, not known yet; where each line goes), the brain's answer behind it, and every screen draws, on a simulator. | The owner sees the icon on the Home Screen, and the card has gone once the phone is set up. |
| Bench log: a running record of each session on the Mac, and a sheet of what was found | 2027-01-02 | The day's file, the pictures, the record lines and the sheet, inside the brain's tests, against the stand-in for Claude Code; the app reads and shows whether the brain keeps one, on a simulator. On 2027-01-02 the real Claude Code, through the desk client on made-up notes, recorded states and notes as asked and answered from the log in a new session, after two fixes to the rules and the reader ([brain.md](docs/brain.md#the-bench-log)). Not switched on at the owner's Mac yet. | At the bench the owner settles three items aloud and finds them on the sheet, and asks "what did we find on" one of them the next day. |
| Start by voice, double tap, capture button | 2026-11-28 | On simulated glasses, with the app in front. | A session starts and ends with the phone never leaving the pocket. |

Two reviews, of the brain and of the app, each found defects, had every finding checked by a second reviewer who
tried to refute it, and fixed the confirmed ones with a test that fails without the fix. What they left open is
in [Open decisions](#open-decisions) and in the documents under `docs/`.

### First run on glasses

The specification first said: prove the risky parts with Meta's sample before writing an app. The owner asked on
2026-11-28 for the whole app instead. So every choice that the first run was meant to settle is a setting, and the
app carries its own checks. The first run is still the first thing to do with glasses, and its answers are written
into [Not known yet](#not-known-yet) in place of the questions. Steps: `docs/first-run.md`.

## Testing

- `brain/`: `npm test`. The calls, the events, the state line, replacing and cancelling an answer, restart with the
  walkthrough kept, the token, limits. Brain A's own code is tested against a stand-in for Claude Code that speaks
  the same JSON lines with made-up words, so no test uses the plan. A separate, manual check (`npm run check:live`,
  15 to 16 model turns on the plan) walks a made-up knowledge folder with the real Claude Code: a path walk, a
  checklist the notes lack, a step that asks for a reading, a fault-finding list that skips steps, and a restart.
- `ios/Packages/SpotterCore`: `swift test` on the Mac. No simulator, no audio, no kit.
- `ios/`: tests inside the app on a simulator, against Meta's Mock Device Kit and the fake brain: a whole scripted
  walkthrough, pause and resume, folded glasses, denied permission, lost connection.
- What only real glasses can show is the "proven when" column in [State](#state), and the owner does it wearing them.
- Tests and examples in this repository use a made-up knowledge folder. No picture, sound or text from a real
  session is ever committed.

How to run each: `docs/testing.md`.

## Open decisions

These are the owner's.

| Decision | Proposed | Why |
|---|---|---|
| The app's spoken name for "Hey Meta, start ...". | "Bench Spotter" | Meta asks for a name that is clear when spoken. |
| The key word that starts a question. | "Okay Spotter" | On synthetic voices the bare word "Spotter" was mis-heard for two of three; "Okay Spotter" was heard for all three. "Hey Meta" belongs to the glasses and cannot be used; the bare word "Meta" was heard as "meter". |
| The model setting. | Fast | See [Measured so far](#measured-so-far). To be heard side by side. |
| A bench brief with the walkthroughs the notes do not have. | A draft is in the owner's knowledge folder, marked as not approved; the guide says so when it starts one of its walkthroughs | Two of the three examples have no written procedure. |
| Keep anything from a session. | The bench log, on the Mac only, switched on by the owner (yes given 2027-01-02) | R9. Off by default; every picture is kept when it is on (`benchLogPictures`). |
| The setting on the owner's Claude account that lets conversations be used to improve models. | Off | Pictures from the glasses go to Claude; see [PRIVACY.md](PRIVACY.md). |
| A question after the key word while the guide is speaking. | Dropped without a sound, as built | The other ways: it stops the voice and is asked, or a tone says it was not taken. To be judged with the "Own voice" check of the first run (U6). |
| A word one letter away from the key word, after "okay" ("Okay, spotted it"). | Counts as the key word (setting, on) | Recognisers may write the key word that way; the first run shows how they really write it (U5). |
| A request to pair the camera link while the phone is put away. | Turned down at once; that stream uses the glasses' hotspot | Nobody can read the code, and the kit would hold the stream for a minute before giving up by itself. Pair once with the phone in hand (First run, U2). |
| A short press of the glasses' capture button. | "Look": a picture goes to the guide | That button also takes the wearer's own photos. One setting switches taps and button off together. |
| Speech with no key word in the 12 seconds after an answer and the two minutes after a check. | Sent with a picture | It may be somebody else's voice. A setting that sends no picture with such speech is not built. |
| A pairing link to an address that is not on a private network. | Warned about, not refused | The owner may have a reason; the link is plain HTTP either way. |
| The phone's network drops in a session. | The session waits, with the connection-lost tone | The other way keeps listening, so that "say that again" still works from the phone. |
| Licence for this repository. | Not chosen | |

## Setup only the owner can do

1. Update the glasses and the Meta AI app.
2. In the Meta AI app, turn on developer mode: Settings, App Info, tap the App version number five times, then switch
   Developer Mode on.
3. On the iPhone, turn on Developer Mode (Settings, Privacy & Security), so a build from Xcode can be installed.
4. Put the signing team and the app's identifier in `ios/Config/Secrets.xcconfig` (git-ignored; see
   `docs/setup.md`), and switch on the Hotspot Configuration and Wi-Fi Aware capabilities for that identifier. They need
   a paid Apple developer team.
5. Sign up at the Wearables Developer Center and create a project. Starting by voice needs it, and a version of
   the app on a testing channel there that the owner joins as a tester.
6. Say which glasses they are (Gen 1 or Gen 2).
7. Have a private network between the phone and the Mac (a VPN between your own devices), set the brain's `host`
   to the Mac's address on it, and pair the phone with `npm run pair` (`docs/setup.md`).

## Rules for this repository

It is public.

- No keys, tokens or passwords, and no file that holds one.
- Nothing from the knowledge folder, and no pictures, sound or text from a session.
- No people's names, addresses, computer names or network addresses.
- No code copied from Meta's samples, none of Meta's frameworks, and no long quotes of Meta's documentation. The
  kit is referenced by its address and version.
- Settings that differ per computer live in git-ignored files or outside the repository.
- Used at the owner's own bench. Not around people who have not agreed to a camera.

## Sources

Meta's developer documentation, read 2026-11-28:

- Setup: https://wearables.developer.meta.com/docs/develop/dat/getting-started-toolkit/
- iOS integration: https://wearables.developer.meta.com/docs/develop/dat/build-integration-ios/
- Camera stream: https://wearables.developer.meta.com/docs/develop/dat/streaming/
- Photo capture: https://wearables.developer.meta.com/docs/develop/dat/camera-capture/
- Microphones and speakers: https://wearables.developer.meta.com/docs/develop/dat/microphones-and-speakers/
- Speech: https://wearables.developer.meta.com/docs/develop/dat/speech/
- Start by voice: https://wearables.developer.meta.com/docs/develop/dat/voice-invocations/
- Touch and buttons: https://wearables.developer.meta.com/docs/develop/dat/inputs/
- Session: https://wearables.developer.meta.com/docs/develop/dat/lifecycle-events/
- Permissions: https://wearables.developer.meta.com/docs/develop/dat/permissions-requests/
- Release channels: https://wearables.developer.meta.com/docs/develop/dat/set-up-release-channels/
- Simulated glasses: https://wearables.developer.meta.com/docs/develop/dat/mock-device-kit/
- Acceptable use: https://wearables.developer.meta.com/docs/develop/dat/acceptable-use/
- The kit for iOS: https://github.com/meta/meta-wearables-dat-ios
- The same documentation as plain text, for coding agents: https://wearables.developer.meta.com/llms.txt

Claude Code, read 2026-11-28:

- Running it from a program: https://code.claude.com/docs/en/headless
- What it keeps and sends: https://code.claude.com/docs/en/data-usage
