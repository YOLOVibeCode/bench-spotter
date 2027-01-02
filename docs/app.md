# The iPhone app

How the app in `ios/` is put together: its two layers, what each adapter does, the three ways of hearing
the wearer and when to choose which, the six tones, and every setting.

The specification is the [README](../README.md). How to build and test: [`ios/README.md`](../ios/README.md).
How to get it onto a phone: [setup.md](setup.md). What to do first with glasses: [first-run.md](first-run.md).

**State (2026-11-28; Meta's kit 1.2.0 since 2026-12-20; version 0.2.0 with its icon since 2027-01-01):** built. It runs in the iOS simulator against simulated glasses, and 159 tests pass
there; one more runs only when a fake brain is named, and passes then. On 2026-11-29 the app was installed and started on a real iPhone; nothing beyond that has been tried on a phone, and nothing on real glasses. Where this file says "not tried", it means that.

## Two layers

```
ios/Packages/SpotterCore     the logic. No hardware, no kit. Tested on the Mac in seconds.
ios/BenchSpotter             thin adapters around the hardware, a session runner, and four screens.
  Glasses/                   everything that touches Meta's kit
  Voice/                     the phone's sound, the tones, the voice, the iPhone's speech recognition
  Session/                   the session runner, and what it is made of
  Screens/                   Session, Settings, First run, Simulated glasses
  App/                       the app's entry, the settings, the pairing with the brain
```

SpotterCore decides what was said, takes the picture, asks the brain, cuts the answer into sentences and
keeps the place in a walkthrough. It reaches the hardware only through six small interfaces. The app has one
adapter for each, and every adapter has a fake for tests.

| SpotterCore's interface | The app's adapter | What it does |
|---|---|---|
| `TranscriptSource` | `GlassesSpeechSource`, `AnalyzerSpeechSource`, `LegacySpeechSource` | Turns the wearer's speech into text. |
| `SpeechOutput` | `Speaker` | Speaks the answer, a sentence at a time. |
| `TonePlaying` | `EngineTones` on `AudioIO` | Plays the six tones. |
| `PictureSource` | `GlassesPictures` | One picture from the glasses' camera. |
| `GlassesEvents` | `SessionGate`, fed by `GlassesLink` | Paused, resumed, lost, stopped, the double tap, the capture button. |
| `BrainClient` | `HTTPBrainClient` (in SpotterCore) | The four calls to the brain. |

## The adapters

### Glasses (`Glasses/`)

The only code that knows Meta's kit. `GlassesLink` holds the session and the camera stream, `GlassesPictures`
hands out a frame, a still or a full photo, `GlassesSpeechSource` is the glasses' own recogniser with a
timer that restarts it, `StreamAudio` hands on the microphones' sound that rides on the camera stream, and
`SimulatedGlasses` (debug builds) is Meta's Mock Device Kit. [`ios/README.md`](../ios/README.md) has the
details and the rules this layer keeps.

The camera link (`Glasses/CameraLinkPairing.swift`). From Meta's kit 1.2.0 the first stream with a pair of
glasses may bring a request to pair over Wi-Fi Aware, with a code. `LinkPairingRules` decides, with no kit:
with the setting `hotspot`, or with the app not in front (the phone put away, where nobody can read the code),
the request is turned down at once and the kit uses the glasses' hotspot; otherwise the code goes into the
status, the screen asks "Pair the camera link?", and a stream that is starting waits until the owner has
answered and the pairing is over, then has its usual time again. The code is never written into a log, a
result or the status file. Meta's simulated glasses never ask to pair, so the tests hand the link requests
of their own.

A still or a full photo is never handed on as the file the glasses made. The picture is made again from its
pixels, so nothing written into the file beside the picture goes to the brain: no place, no time, no name
of a device.

### The phone's sound (`Voice/AudioIO.swift`)

One audio session and **one audio engine for the whole session**.

- It is set up in one of two ways. *Playback*: sound out only, full quality; for the "glasses" and "stream"
  set-ups. *Headset*: the Bluetooth voice route, with the glasses as microphone and speaker; for the
  "headset" set-up.
- The tones are played on a player of that engine. Nothing else is opened to play a tone.
- In the headset way the microphone's sound is taken from the same engine and handed to the recogniser.
- A call, Siri, another app's sound, a change of the route's format and a restart of the phone's sound
  service all arrive as events. It brings the sound back by itself: at once when the phone says the
  interruption is over, and with a try every 10 seconds when the phone never says so.
- It is what keeps the app running with the phone locked, as far as iOS allows that. The app has the
  "audio" background mode, and an app whose sound is running is not put to sleep. In the headset way the
  open microphone does it. In the other way nothing is recorded, and nobody knows yet whether a running
  engine that plays nothing is enough. If the lock test of the First run shows that it is not, the setting
  "Keep the app awake with silence" plays a sound too quiet to hear for the whole session.
- From the background the phone lets an app play only beside other apps' sound, not instead of it. When
  the first try is refused, the session is set up to play beside them.

Not tried: any Bluetooth route, the microphone, an interruption, a locked phone. In the simulator the engine
starts, plays the tones and stops.

### The tones (`Voice/Tones.swift`)

Made in code. The app carries no sound files. See [The six tones](#the-six-tones).

### The voice (`Voice/Speaker.swift`)

The iPhone's built-in voices, inside the app's own audio session, so the voice goes where the session's
sound goes.

- A sentence at a time, in order, as the answer arrives.
- A stop is instant and waits for nothing. The phone's voice does not always report that a dropped
  sentence has ended, so the adapter keeps its own count.
- "Is it done?" always gets an answer. When the voice gives no sign of life for longer than a sentence can
  take, the answer counts as stopped.
- The voice is a setting. Left alone, it is the best one installed for the language: premium before
  enhanced before plain, the phone's usual voice first among equals. Better voices are fetched by the owner
  in the phone's settings (Accessibility, Read & Speak, Voices). An app cannot fetch them.

### The iPhone's recognisers (`Voice/AnalyzerSpeechSource.swift`, `Voice/LegacySpeechSource.swift`)

For the "stream" and "headset" set-ups. They do not know where their sound comes from: an `AudioFeed` gives
it to them, from the camera stream or from the microphone.

| Recogniser | What it is | Notes |
|---|---|---|
| `speech` | Apple's `SpeechAnalyzer` with `SpeechTranscriber`. First choice. | Writes with capitals and full stops. Takes no word hints. Never pushed to finish early: that was seen to turn "Next." into dots. |
| `dictation` | `SpeechAnalyzer` with `DictationTranscriber`. | Writes word by word and uses the word hints. A lone short word may not come out until more is said, so the adapter asks it to finish when the microphone goes quiet. |
| `legacy` | `SFSpeechRecognizer`. Second choice. | Kept on the phone: it refuses to start when it would have to send sound to a server. One task per stretch of speech, rolling. Needs the owner's permission for speech recognition. |

The setting "iPhone recogniser" names one, or says "the first that starts": `speech`, then `dictation`,
then `legacy`. Each refuses cleanly on a phone where it cannot work, and the next one is tried. A session
that ends while one of them is still starting stops that one as soon as it is up; nothing is left listening.

When one of them stops by itself in the middle of a session it is started again without being asked. The
wearer hears the error tone, and the Session screen says that the iPhone's speech recognition stopped.

All of them send every piece of text on, the changing ones and the finished ones, and how loud the sound
is. SpotterCore hears the end of a question in that: quiet on the microphone after finished text.

The sound is brought to what the recogniser asks for (16 kHz, whole numbers) on its way in. The language
model is fetched by the system the first time. Do that once on Wi-Fi with "Prepare the iPhone's speech
recognition" on the Settings screen.

Apple's new recognisers do not run in the iOS simulator. They do run on a Mac:
`ios/scripts/hear-on-mac.sh` runs the same adapter there on sound files and prints what it writes and what
SpotterCore makes of it. With the Mac's own voice as the speaker, both engines wrote all seven test
sentences and every one was understood (2026-11-28). The older recogniser has only been compiled, and
tested as far as "refuses for a language it does not know".

### The network watch (`Voice/PathWatcher.swift`)

Watches whether the phone has a network at all, and which kinds: Wi-Fi, mobile, a tunnel (what a private
network app, such as a VPN, puts up). When the network
has been gone for a few seconds the session waits and the wearer hears "connection lost"; when it is back,
"listening". It is also the measuring tool for README question U2. Whether the brain answers is a different
question; the brain client answers that one.

## The session runner (`Session/`)

`SessionRunner` builds a session from the settings and runs it. It lives outside every screen, so a session
goes on with the phone locked.

**What a session is built from** is worked out first, as a plain value (`SessionPlan`):

| Set-up | Phone's sound | Glasses stream | Recogniser | Start order |
|---|---|---|---|---|
| `glasses` | out only | picture only | the glasses' own | sound, brain told, glasses, loop |
| `stream` | out only | picture and sound | the iPhone's, fed from the stream | sound, brain told, glasses, loop |
| `headset` | Bluetooth voice route | picture only | the iPhone's, fed from the microphone | microphone permission, sound, voice route settled, brain told, glasses, loop |

- The "headset" order matters. The voice route has to be settled before the camera starts, or the route
  can fail without a word. And the phone opens the microphone only while the app is on screen.
- "Brain told" is the brain's `/start`. It is sent before the glasses start and runs meanwhile, so the
  first question is not the one that waits for the notes to be read.
- "Loop" is SpotterCore's `VoiceLoop`. It starts the recogniser while it waits for the brain, and plays
  the "listening" tone when the brain, the glasses and the recogniser are all ready: the tone means "speak
  now". The taps work as soon as the brain is ready. When no recogniser can start, the wearer hears the
  error tone and "I cannot hear you. Check the hearing set-up in the app." in place of the tone, and the
  Session screen says under Details why each one refused.
- The picture way decides whether the stream's frames are decoded on the phone: yes for `frame`, no for
  `still`.

**Starting.** A tap on Start, or "Hey Meta, start Bench Spotter". When a start fails the wearer hears the
error tone and one sentence that says why: not paired, no glasses, camera not allowed, no headset. That is
said at once. It does not wait for the brain, which may be a minute away from answering its `/start`; what
the brain was told to begin is ended afterwards.

Stop works at every moment of a start. Pressed before the glasses were asked for anything, nothing more is
started: not the brain, and not the camera. Pressed while the brain has not answered yet, the glasses, the
camera and the sound go down at once all the same.

**While it runs.** Everything that can make the session wait goes through one gate (`SessionGate`):

| Reason | Sounds like |
|---|---|
| One tap on the temple | paused |
| A call, Siri or another app takes the phone's sound | paused |
| The glasses are out of reach or switched off | connection lost |
| The phone has no network | connection lost |
| "Headset" set-up, and the microphone in use is no longer a Bluetooth one | connection lost |

The wearer hears one tone for going away, and "listening" only when every reason is gone. The walkthrough
and the brain's conversation are kept across all of them.

An answer that was on its way when the session went away is not lost, and a step never moves on unheard:

- When nothing of the answer had been spoken yet, it is spoken after the "listening" tone, whole.
- When the words had been taken and nothing had gone to the brain yet, nothing is sent while the session
  waits: no picture is taken either. Nothing has moved, so the wearer says it again after the tone.
- When the answer was cut short in the middle, it is not spoken again. The wearer heard it begin, and has
  "say that again" and "where was I".

The same holds when the key word is heard while an answer is being fetched and nothing follows it: the
answer gives way for the six seconds in which the wearer may speak, and is spoken after them. When a
question does follow, it takes the answer's place. A step is the exception: when it had arrived in full,
the brain has counted it, so it is spoken first and the answer to the question follows it. A step that was
still arriving is cancelled, and the brain puts it back by itself. "Stop" before the step could be spoken
drops it with the answer: what the wearer stopped is not spoken later.

**Trouble in the middle of a session.** Heat, a low battery, a camera that stopped, and a recogniser that
could not be started again all arrive the same way: the error tone (not more often than every ten
seconds) and one sentence on the Session screen. The voice is left to the loop. The glasses' recogniser is
tried again every ten seconds until it listens; its sentence leaves the screen then. The other sentences
stay until a newer one takes their place, or the session ends.

**Ending.** Stop on the screen, "goodbye", tap and hold, or folded glasses. The loop plays the "ended" tone
and forgets the session. The runner then stops the recogniser, the glasses and the sound at once; the brain
is told at the same time, and nothing waits for its answer. What the First run screen showed is dropped
too.

## The three hearing set-ups, and when to choose which

Nobody has heard any of them on glasses. All three exist so that the first run can choose.

| | `glasses` | `stream` | `headset` |
|---|---|---|---|
| The words come from | The glasses' own speech recognition. | The microphones' sound on the camera stream, recognised on the iPhone. | The glasses as a Bluetooth headset, recognised on the iPhone. |
| Sound to the glasses | Full quality. | Full quality. | Voice quality, one channel. |
| Start with the phone locked | Yes. | Yes. | No. |
| Language and word hints | None: the glasses decide. | The iPhone's, with word hints. | The iPhone's, with word hints. |
| What is known to be awkward | Reported to go quiet about a minute after it starts; the app restarts it on a timer. May need a project in Meta's Developer Center. | The microphones are not aimed at the wearer: the room is heard too. Beta in Meta's kit. | A session can only begin with the app open. Answers sound like a phone call. |
| In the simulator | Works: the simulated glasses "hear" typed text. | The simulated glasses send no sound. | No Bluetooth. |

Start with **`glasses`**: it is the default, it keeps full sound quality and it starts from a pocket.

Choose **`stream`** when the glasses' recogniser cannot be used on these glasses, writes the key word or
part names badly, or goes quiet in spite of the restarts. It keeps full sound quality and the pocket start,
and it brings the iPhone's recogniser with its word hints.

Choose **`headset`** when the stream carries no sound, or too much of the room. Its microphones are aimed at
the wearer. The price is the voice-quality sound and a start with the phone in the hand.

The First run screen's lock test (U1), "how the recogniser writes" (U5) and "own voice" (U6) are run once
for each set-up that is a candidate. A change takes effect at the next session.

## The six tones

Each has a shape of its own, so it can be told from the others with eyes closed: how many notes, and
whether they rise, fall or repeat. "Play the six tones" on the Settings screen says each name and plays it.

| Tone | Sounds like | When |
|---|---|---|
| listening | Two notes going up. | The session has started and the recogniser listens. Also when it comes back from a pause or a lost connection. |
| heard | One short high blip. | The words were taken: at the end of a question, or at once for "next", a reply, a tap. |
| working | Two soft, very short ticks. | The brain is looking something up. |
| error | One long low buzz. | Something is wrong. One sentence follows, aloud or on the Session screen. |
| connection lost | The same note three times, like a busy line. | The glasses, the network or the brain cannot be reached, an answer was cut off, or the session was paused. |
| ended | Three notes going down, the last one long. | The session has ended. |

Every pitch is below 1400 Hz, so a tone survives the narrow Bluetooth voice link. The longest lasts half a
second. "Error", "connection lost" and "ended" are waited for before anything follows them; the others are
not, so a question is not held up by its own blip.

There is no tone of its own for "paused": a pause sounds like a lost connection.

An answer is never left in silence. When the brain ends one before it is complete, the wearer hears what
arrived, the "connection lost" tone and "The answer was cut off."; the cut words do not count as the step.
When an answer has no words in it at all: the error tone and "I have no answer to that. Ask again."

## The settings

Every choice the first run has to settle is a setting, with its first guess as the default. They are kept
on the phone as one piece of JSON in the app's preferences. A setting that an older build did not know
keeps its default. A change takes effect at the next session.

The brain's address and token are not settings. They are kept in the Keychain, and the token is never shown.
iOS keeps a Keychain entry when an app is deleted. So at its first start after being put on the phone the
app removes a pairing left over from an earlier install: a deleted app does not come back paired.

### On the Settings screen

| Setting | First guess | What it is |
|---|---|---|
| Key word | Okay Spotter | The word that starts a question. |
| Other spellings | ok spotter, hey spotter, spotter, ... | Other ways a recogniser may write the key word. |
| Also take a word one letter away | on | "Okay Sputter" counts. |
| Voice | the best one installed | |
| Speed | the phone's normal speed | |

### On the Advanced page of Settings

How the wearer is heard, how the picture is taken, the windows of time, sound and network. The first run on
glasses decides most of these, so they are one step further away than the everyday ones. "Back to the first
guesses" at the bottom of this page sets every setting back, on both pages; the pairing stays.

| Setting | First guess | What it is |
|---|---|---|
| Hearing set-up | glasses | See above. |
| Restart the listening every | 50 s | For the glasses' own recogniser. |
| iPhone recogniser | the first that starts | `speech`, `dictation` or the older one. |
| Language | en-US | What the iPhone listens for. |
| Words worth expecting | none | Part names, as hints for the recognisers that take them. |
| Only with a Bluetooth microphone | on | "Headset": refuse to start on the phone's own microphone. Off for a try-out with no glasses. |
| Wait for the voice route | 2 s | "Headset": how long the route may take to settle before the camera starts. |
| Picture way | frame | `frame` or `still`. |
| "Read that" takes a full photo | off | Off until the first run shows small print cannot be read without it. |
| Longest side sent | 1280 pixels | |
| Wait for the picture | 3 s | After that the question goes without one. |
| Follow-up, after an answer | 12 s | How long a question with no key word is taken. |
| Reply, after the guide asked | 120 s | How long "yes", "no" or a reading is taken with no key word. |
| Wait after the key word alone | 6 s | |
| Quiet after finished text | 1.5 s | Ends a question, with text only. |
| Quiet after unfinished text | 2.5 s | The same, when the recogniser never finished the text. |
| Quiet on the microphone | 1 s | Ends a question, in the set-ups with sound. |
| Quiet after "and", "the", "um" | 3 s | The words so far show that more is coming. |
| Deaf after the guide spoke | 2 s | Nothing without the key word is acted on. |
| Drop its own words for | 8 s | Text that repeats a run of the guide's last answer, word for word, is dropped. A reply or a follow-up that only uses some of its words is taken. |
| Keep the app awake with silence | off | For "glasses" and "stream", if the phone puts the app to sleep in a pocket. |
| Let other apps' sound go on | off | Off: the guide takes the phone's sound for the session. |
| Sound only on a Bluetooth device | off | On: no voice and no tones from the phone's own speaker. |
| Loudness of the tones | 0.35 | 0 to 1. |
| Watch the phone's network | on | |
| Gone for this long counts | 3 s | |

### On the Glasses page of Settings

| Setting | First guess | What it is |
|---|---|---|
| Size | 720 x 1280 | What the camera stream is asked for. |
| Frames a second | 7 | 2, 7, 15, 24 or 30. A low rate keeps the camera ready for little power. |
| A frame is too old after | 2 s | An older frame is refused, and the question goes without a picture. |
| Take the double tap and the button | on | |
| Link | Wi-Fi Aware | How the picture travels: Wi-Fi Aware, paired once with a code, or the glasses' hotspot. See [Glasses](#glasses-glasses). |

These five are read once, when the app is opened. A change takes effect the next time the app is opened,
not at the next session. Bringing the app back to the front does not open it again: close it fully (swipe
it away in the app switcher) and open it. The First run results name the size and rate the stream really
ran at, and say so when the saved setting differs.

### Not on a screen

The rest are in the saved settings and have no row on a screen yet: the other waits of the glasses layer
(`GlassesConfig`), the finer numbers of the listening (`SpotterSettings`) and of the sound
(`VoiceSettings`). Each is named and explained where it is declared.

## The screens

The app is used with the phone in a pocket. The screens are for setup and for finding faults. They are
plain, and the type is never smaller than "extra large".

The icon is a pair of glasses and a spark, white on the app's colour, a deep teal; it has a dark and a tinted
version for the Home Screen. Buttons, links and switches take that colour (white on it reads at 5 to 1). The
launch screen is the mark on the same grey as the screens' lists, so it turns into the first screen without a
flash. All of it is drawn by `ios/scripts/make-icon.swift` into `ios/BenchSpotter/Assets.xcassets`; change the
script and run it again, never the pictures by hand.

- **Session.** What the guide is doing, in one large word with a sign in its colour (an ear in green while it
  listens, the app's colour while it takes down a question, asks the brain or speaks, orange when paused,
  red when the connection is lost), and one line about the glasses: ready, folded or out of reach, and the
  battery. Start and Stop. Why it is waiting, when it is.
  While no session runs and something is still to set up, a card "Before the first session" lists the four
  things a session needs: the brain paired and answering, the glasses registered, the camera and the
  microphone allowed. Each line is done, still to do, or not known yet (what the glasses allow is known only
  while they are in reach). A line that is not done opens the place where it is done: the Brain part of
  Settings, or the Glasses page. The card goes when nothing is left to do; lines that are only not known yet
  do not keep it up. A pairing from an earlier run is asked once, when the screen first shows, whether the
  brain answers: only "how are you" (`GET /health`) is sent.
  During a session: the walkthrough and its step, the last question as the recogniser wrote it, the last
  answer. Folded away below: a field to type words in place of speaking them ("Ask" puts the key word in
  front, "Say as it is" sends the words alone, as for "next" or "yes"), and the details for finding faults:
  which recogniser took the job, what became of the last picture, how long the answer took to begin, where
  the sound goes (in words: "a Bluetooth device, full quality", "the phone's own speaker"), the steps of the
  last start.
- **Settings.** The pairing: press Paste. Under "Other ways to pair", a field for a pasted link (shown as
  dots, because the token is in it) and the address and token typed by hand. Pairing asks the brain at once
  whether it answers, and the line under "Paired with" says so: "Answers", "Did not answer" or "Not checked
  yet". It also says when the address is not on a private network, and when the link to it is not encrypted.
  Once the brain has answered, "Bench log" says whether it keeps a bench log on the Mac ("On: kept on the Mac"
  or "Off: nothing is kept"); a brain from before the log says nothing, and the row is not shown.
  "Check the brain" asks again and gives the whole answer. Then the Glasses page, the key word, the voice with
  its two try-outs ("Try the voice" and "Play the six tones"), the Advanced page, and About: the app's
  version and build.
- **First run.** One check for each open question. See [first-run.md](first-run.md).
- **Simulated glasses** (debug builds). A button for everything the wearer can do: say something, double
  tap, tap, tap and hold, the capture button, fold, take off, switch off, heat, battery, "Hey Meta, start".
  The camera feed is the test video or the phone's own camera.

What the Session screen shows comes from the session's memory and is gone when the session ends. Nothing of a
session is kept on the phone. When the brain keeps a bench log on the Mac (the owner's setting there, see
[brain.md](brain.md#the-bench-log)), a line under the state says so: "The bench log is on: the Mac keeps what is
said and seen."

While the app is not in front, the screens are covered by a plain page with the app's name. The phone
takes a picture of an app's screen when the app leaves the front and shows it in the app switcher until
the app is in front again; without the cover, the last question and answer could stay in that picture
after the session had ended.

**A pairing link that opens the app** (a link that starts with `benchspotter://pair`) changes nothing by
itself. Anybody can make such a link, and a tap on one would send every question and picture to the address
in it. So the app asks first: it names the new address, the address it would replace, and what there is to
know about the new one. Only "Pair" saves it. While a session runs such a link is refused, with a notice.
Pasting the link on the Settings screen is the owner's own act and is kept at once.

## Trying the app with no glasses

- **In the simulator.** `ios/README.md` has the commands. With `--simulated-glasses --start
  --stand-in-brain` the app starts a session against simulated glasses and a stand-in guide that needs no
  brain.
- **On a phone, debug build.** Open the Simulated glasses screen and press "Use simulated glasses". Choose
  the phone's back camera as the feed. Start a session. Type what the glasses "hear", or switch on "Hear
  through this phone's microphone". With a pairing, the answers come from the real brain. Not tried.
  With that switch on, the listening is done by Meta's kit for simulated glasses, with Apple's older
  recogniser as the kit sets it up. This app cannot keep that recogniser on the phone, so your voice may be
  sent to Apple to be turned into text. Everywhere else in the app, speech becomes text on the glasses or
  on the phone.
- **The stand-in guide.** Sessions started from the First run screen talk to a stand-in on the phone. It
  says back what it was sent and whether a picture came. It needs no network and uses none of the owner's
  Claude plan. Such a session goes on when its check is over, camera and listening included, until "Stop
  the session" is pressed or the glasses are folded.

## What has not been proven

- Of this, only the install and the start have been done on a phone (2026-11-29). Nothing here has run with real glasses.
- The Bluetooth voice route, the open microphone, interruptions and the locked phone are written from
  Apple's and Meta's documentation and have only been compiled.
- The iPhone's new recognisers ran on a Mac, with a made-up voice. The older one has only been compiled.
- The sound that rides on the camera stream has only been tested with sound made by a test.
- Whether "Hey Meta, start" can start a session with the phone locked is README question U8.
