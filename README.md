# bench-spotter

A hands-free guide for bench work. You wear Ray-Ban Meta glasses, look at the thing you are working on, ask a
question aloud, and hear the answer in the glasses. The answer comes from Claude, which is given a picture of what
you were looking at and your own notes about the equipment.

The name: a spotter stands beside you, watches the work and tells you what you cannot see for yourself.

**Status (2026-11-28): specification only. No code yet.** This file is the specification the app is built from.
Where it says "not known", nobody has tried it on real glasses.

Not affiliated with Meta, Ray-Ban or Anthropic.

## The goal

The owner repairs laser tag equipment: vests, and the guns that plug into them. The wish, in the owner's words: look
through the packs and, while going through them, ask questions. Both hands are on the work, so **hands-free is the
point**, not an extra.

A session should go like this:

1. The phone is in a pocket. "Hey Meta, start *app name*."
2. A short tone: the guide is listening.
3. Look at a board. "*Key word*, what is this connector for?"
4. A tone, then a spoken answer a few seconds later.
5. "And the one next to it?" The guide remembers what was just said.
6. "*Key word*, stop", or tap and hold the temple of the glasses. The session ends.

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
| R9 | Nothing is kept by default: pictures, audio and the conversation are dropped when the session ends. | Look on the phone and the Mac after a session. |
| R10 | The answer starts within 5 seconds of the end of the question. This is a target, to be measured. | Timed over the ten questions. |

### Next, once the first version works

| Feature | Why |
|---|---|
| Start by voice: "Hey Meta, start *app name*". | Without it a session starts with one tap on the phone. |
| "Look now" by a double tap on the temple or the capture button. | For when talking is awkward. |
| Stop by voice. | So the session ends hands-free too. |

### Later, each with the sign that it is time

| Feature | Build it when |
|---|---|
| A full-resolution photo for small print ("read that"). | Milestone 0 shows a video frame cannot read part numbers. |
| "Save that": a dated note and the picture go into the equipment's record. | The owner wants to keep something from a session. |
| The guide can do things, such as run a check on the bench computer. | A question in a session needed live data, not notes. |
| The API brain. | R10 fails with the default brain. |
| A second knowledge folder, for other kinds of work. | The owner uses the guide away from this bench. |

### Out of scope

- Understanding continuous video. The guide looks only when asked.
- Recording in the background, identifying people, or anything the wearer did not start.
- An App Store release (Meta's kit cannot be published there today), Android, and the screen of Meta Ray-Ban Display
  glasses.

## How a question travels

```mermaid
sequenceDiagram
    participant G as Glasses
    participant P as iPhone app
    participant B as Brain (owner's Mac)
    participant C as Claude
    G->>P: speech from the microphones
    P->>P: hears the key word, takes the question as text
    P->>G: tone: question heard
    G->>P: one picture from the camera
    P->>B: question + picture + session id
    B->>C: question, picture, notes from the knowledge folder
    C-->>B: answer, as it is written
    B-->>P: answer text, as it arrives
    P->>G: spoken answer
```

## Parts

### 1. iPhone app

Swift, built on Meta's Wearables Device Access Toolkit (Swift package from `meta/meta-wearables-dat-ios`).

- **Jobs:** register with the Meta AI app, run the glasses session, keep the camera ready, listen, notice the key
  word and the end of a question, take a picture, send both to the brain, speak the answer, play the tones, and
  recover when the session pauses or the connection drops.
- **Screen:** one screen with the state, the last question and answer, Start and Stop, and settings (brain address,
  key word). The screen is for setup and fault-finding. It is not used during a session.
- **Hearing the question:** first choice is the speech recognition that runs on the glasses (beta in Meta's kit).
  The fallback is the iPhone's own speech recognition on the glasses' microphone sound. Milestone 1 decides, by
  testing with part names and numbers.
- **Speaking the answer:** the iPhone's built-in voices, played through the glasses.
- **The picture:** one frame from a camera stream kept at a low frame rate, or one photo per question. Meta's guide
  says a lower frame rate can give a clearer frame. Milestone 0 decides.

### 2. Brain

A small service on the owner's Mac. Its one job: take a question and a picture, and return the answer as text that
arrives as it is written.

Proposed calls, the same for every brain so one can replace the other:

| Call | The app sends | The brain returns |
|---|---|---|
| `POST /ask` | `session` id, `question` text, `image` (JPEG, optional), `detail` (`short` or `long`) | The answer as a text stream (server-sent events), then `done`. |
| `POST /end` | `session` id | Nothing. The conversation and its pictures are dropped. |
| `GET /health` | | Version and which brain is running. |

The brain is reachable only on the owner's private network, and each call carries a shared token that lives in a
git-ignored file. It is never open to the internet.

- **Brain A (the default): Claude Code on the Mac, run inside the knowledge folder.** It uses the Claude plan the
  owner already pays for, so there is no new bill. It reads the notes directly and can later run tools. It is
  expected to be the slower brain. How slow is not known.
- **Brain B (optional): the Claude API, called directly.** Quicker to the first word. It is pay-per-use, so it
  needs the owner's yes and a spending cap on its key. The notes are sent as cached context.

What both brains tell Claude: answer for the ear in one to three sentences; use the notes before general knowledge;
say when the picture is not clear enough; never invent a part number or a value; mention the hazard when a question
touches a battery or mains power.

### 3. Knowledge folder

A folder on the owner's Mac with notes, checklists and equipment records. Its path is in git-ignored settings. This
repository never contains it and never quotes it.

## What Meta's kit provides

Read from Meta's developer documentation, version 1.1, on 2026-11-28. Nothing here has been tried on the owner's
glasses.

| Subject | What the documentation says |
|---|---|
| Glasses | Ray-Ban Meta Gen 1 and Gen 2, Ray-Ban Meta Optics, Meta Ray-Ban Display, Oakley Meta HSTN, Oakley Meta Vanguard. |
| Phone and tools | iOS 17.2 or later. Xcode 26.4 or later. |
| Developer mode | Switched on in the Meta AI app. An unpublished app can then register and use the glasses with no review by Meta. Only one third-party app stays registered at a time. |
| Permissions | Registration and the camera and microphone permissions are granted in the Meta AI app, once or always. |
| Camera stream | 360 x 640, 504 x 896 or 720 x 1280, at 2, 7, 15, 24 or 30 frames a second. Each frame is compressed to fit the link, so a frame can look worse than its size suggests. |
| Camera link | The two guides differ. The stream guide says quality is limited by Bluetooth. The iOS guide says the stream runs over a Wi-Fi network that the glasses host and the phone joins, which needs the Hotspot Configuration capability and the Local Network permission; without them there is no stream. |
| Photo | A single still at up to the full sensor size, JPEG or HEIC. Beta: an app that uses it cannot be published yet. One photo at a time, and not while a stream runs. |
| Sound | Two Bluetooth modes that exclude each other: high-quality output only, or two-way voice (mono, 8 or 16 kHz) with the microphones aimed at the wearer's voice. A camera stream can also carry microphone sound (beta), with room noise at its natural level. |
| Speech | Speech recognition on the glasses, delivering text with partial and final results. Beta. It can stop after inactivity or a timeout. |
| Start by voice | "Hey Meta, start *app name*" opens the app, also when it was not running. Marked experimental. It needs a project in the Wearables Developer Center and a version on a testing release channel. The app must answer every such start exactly once. |
| Touch and buttons | Beta. A double tap on the temple arrives as "select"; the capture button reports short press, hold and double press. A single tap pauses or resumes the session and tap-and-hold stops it; the glasses keep those two for themselves. Which events real glasses deliver differs by model. |
| Session | Started, paused or stopped, with no reason given. Folding the glasses stops it. Another app or a system feature can pause or stop it. |
| Testing | Mock Device Kit: simulated glasses inside the app, for tests with no hardware. A MockDevice MCP server lets a coding agent drive the simulated glasses. |
| Help for coding agents | A Claude Code plugin (`claude plugin marketplace add meta/meta-wearables-dat-ios`, then `claude plugin install mwdat-ios@mwdat-ios-marketplace`), a documentation search server, and an `AGENTS.md` in the kit's repository. |
| Distribution | The App Store is not supported at present. Testers are invited by email to one private release channel. |
| Acceptable use | Meta encourages "hands-free capture and logging" for inspection and repair, and "context on demand: the wearer points at something and asks; your app answers. Deliberate, not ambient." Its design principle: "narrow purpose, short retention, obvious to bystanders." Meta reviews apps and can withdraw access. |

## Not known yet

Each of these can change the design. They are in the order to test them.

| # | Question | Why it matters | Tested in |
|---|---|---|---|
| U1 | With the phone locked in a pocket, do the session, the camera and the listening keep running? | R1 depends on it. Meta's guides do not say. | Milestone 0 |
| U2 | Which link carries the camera on the owner's glasses? While it runs, can the phone still reach the brain? | If the phone joins the glasses' Wi-Fi, the brain must be reached over the mobile network. | Milestone 0 |
| U3 | Can a stream frame read small print (chip markings, labels) at bench distance? How long does a full photo take to arrive? | Decides between a stream frame and a photo per question. | Milestone 0 |
| U4 | How long do the glasses last, and how warm do they get, with the camera ready for an hour? | Decides between a camera that stays on and one started per question. | Milestone 0 |
| U5 | Can the glasses' speech recognition listen for a whole session? How well does it take part names and numbers? | Decides how the app hears the question. | Milestone 1 |
| U6 | Can the app listen while it speaks? | Needed to interrupt a long answer with "stop". | Milestone 1 |
| U7 | How long from the end of a question to the first spoken word with brain A? How much of the plan's allowance does an hour use? | R10, and the choice of brain. | Milestone 1 |
| U8 | Does "Hey Meta, start …" open the app while the phone is locked? | Hands-free from the very start. | Milestone 3 |
| U9 | Do the double tap and the capture button reach the app on the owner's model? | The backup for when talking is awkward. | Milestone 3 |

## Build order

Smallest thing first. A milestone is done only when its last line is true.

### Milestone 0: prove the risky parts

No app of our own yet.

- Build Meta's sample app (`samples/CameraAccess` in `meta/meta-wearables-dat-ios`) onto the owner's phone in
  developer mode.
- Answer U1 to U4 with it, and write the answers into the table above in place of the questions.
- **Done when** the answers are in this file and the design in [Parts](#parts) is confirmed or changed to fit them.

### Milestone 1: ask and hear

- The app: start with a tap, key word and question, one picture, brain A, spoken answer, tones.
- Brain A with `/ask`, `/end` and `/health`, and a fake brain for the app's tests.
- Tests run on simulated glasses.
- **Done when** the owner has asked ten questions about real equipment with the phone in a pocket, R2 to R9 hold,
  and U5 to U7 are answered.

### Milestone 2: whole sessions

- Follow-up questions, "say that again", "tell me more", "stop".
- Recovery from a paused session, a lost connection and folded glasses, each with its sound.
- **Done when** a 30-minute session runs without the phone being touched.

### Milestone 3: hands-free start, and the backups

- "Hey Meta, start *app name*". This needs the owner's project in the Wearables Developer Center.
- Double tap or capture button for "look now".
- A full-resolution photo for "read that", if U3 says it is needed.
- **Done when** a session starts and ends by voice with the phone never leaving the pocket.

### Milestone 4: keep and do

Only on the owner's word: "save that", and tools the guide can run.

## Testing

- App logic is tested against Meta's Mock Device Kit, so tests need no glasses.
- The app's tests use a fake brain. The brain's tests use fixed questions and fixed pictures.
- What only real glasses can show is listed as the "done when" line of each milestone, and the owner does it wearing
  them.

## Open decisions

These are the owner's.

| Decision | Proposed |
|---|---|
| The app's spoken name for "Hey Meta, start …". Meta asks for a name that is clear when spoken. | "Bench Spotter" |
| The key word that starts a question. | "Spotter" |
| Which brain. | A, and B only if R10 fails |
| Keep anything from a session. | No |
| Licence for this repository. | Not chosen |

## Setup only the owner can do

1. Update the glasses and the Meta AI app.
2. In the Meta AI app, turn on developer mode: Settings, App Info, tap the App version number five times, then switch
   Developer Mode on.
3. Sign up at the Wearables Developer Center and create a project. Starting by voice needs it.
4. Say which glasses they are (Gen 1 or Gen 2).

## Rules for this repository

It is public.

- No keys, tokens or passwords, and no file that holds one.
- Nothing from the knowledge folder, and no pictures or sound from a session.
- No people's names, addresses, computer names or network addresses.
- Settings that differ per computer live in git-ignored files.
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
