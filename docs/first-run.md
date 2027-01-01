# The first run on glasses

The first thing to do with real glasses. It answers the questions in the README's "Not known yet" that
decide which settings are right, using the app's own First run screen. Allow an hour and a half; most of
that is one check that runs by itself.

Nothing in the app has been tried on glasses. Every answer you find here is new.

## What it answers

| README question | Check on the First run screen | It decides |
|---|---|---|
| U1 | Lock test | Whether a session lives in a pocket, for each hearing set-up. |
| U2 | Reach the brain while the camera runs | Which address the brain needs. |
| U3 | Small print | The picture way, and whether "read that" is needed. |
| U4 | Battery and heat | The frame rate of the camera stream. (The app keeps the stream on for the whole session; it has no camera that is started for each question.) |
| U5 | How the recogniser writes | The hearing set-up, and the key word's spellings. |
| U6 | Own voice | Whether an answer can be stopped by voice. |
| U9 | Taps and buttons | Whether there is a way to say "next" without speaking. |

U7 (how fast an answer starts) and U10 (how long the reply window should be) are read off the Session
screen in the first real sessions. U8 (starting by voice with the phone locked) needs Meta's Developer
Center first. U11 is the first long session.

## Before you start

- [setup.md](setup.md) is done: the app is on the phone, registered with the Meta AI app, the camera and the
  microphone are allowed, and the Settings screen says the brain "Answers". The Session screen shows no card
  "Before the first session" then, or only lines that are not known yet.
- The glasses are charged and on your head. The phone is charged.
- Something with small print is on the bench: a label, a chip.
- Under Settings, Advanced, the hearing set-up is `glasses` and the picture way is `frame`. These are the
  defaults.
- On the Settings screen, press "Play the six tones" once, to learn them.

The checks start a session by themselves when none runs. That session talks to a stand-in guide on the
phone, not to the brain: the checks need neither the Mac nor Claude and use none of the Claude plan. Only
the check for U2 calls the real brain, and only to ask how it is.

**A session that a check started goes on when the check is over.** The camera stream stays up and the
glasses keep listening until you press "Stop the session" at the top of the First run screen, fold the
glasses, or tap and hold the temple. The last step below is to do that.

If a session does not start, one sentence says why, aloud and on the screen.

If the session starts and you hear the low buzz and "I cannot hear you. Check the hearing set-up in the
app." in place of the two rising notes, no recogniser could start. The reason is at the top of the First
run screen ("Did not start: ...") and on the Session screen under Details, and the checks that need hearing
(lock test, how the recogniser writes, own voice) stop at once with that reason. With the `glasses` set-up
this means that the glasses' own speech recognition is not open to this app: press "Stop the session", set
the hearing set-up to `stream` and go on. Write that down too; it is half of the answer to U9.

## The steps

The order is not the order of the numbers: U2 goes first because it needs a figure from before the camera
starts, and U4 is started early because it takes an hour.

### 1. Reach the brain while the camera runs (U2)

Do this one first, with no session running. The brain has to be running on the Mac.

1. First run screen, "Reach the brain while the camera runs", Start.
2. Wait about a minute. The phone asks the brain how it is three times, then starts a session with the
   camera, then asks every five seconds for a minute.
3. The first time, the phone may ask "Pair the camera link?" with a code. Press **Pair** and follow the
   phone's own pairing window (it may ask for the code). This keeps the phone on your Wi-Fi while the camera
   runs. "Use the glasses' hotspot" skips it for now; the check then measures the hotspot way.

Read in the result: how many of the calls were answered before and with the camera, how long they took,
which networks the phone was on (Wi-Fi, mobile, or "a tunnel", which is what a private network app such
as a VPN puts up), how often the network changed, and the camera link: `wifiAware` or `hotspot` as set, then
`paired`, `not-asked` (paired before, or the kit did not ask), `hotspot (owner)`, `hotspot (timed-out)` or
`failed`. If it was paired or not asked, run the check once more and see that it is not asked again.

- All answered, with and without the camera: the brain's address is good as it is.
- Answered without the camera and not with it: the phone left your Wi-Fi for the glasses' own. If the
  camera link says `hotspot`, try pairing it (step 3) first. Otherwise reach the brain over a private
  network that also works over the mobile network ([setup.md](setup.md), step 8), pair again, and repeat
  this check.

### 2. Battery and heat (U4), started now

1. "Battery and heat", Start. It runs for an hour by itself and reads the glasses' battery and heat, and
   the phone's battery, every minute.
2. Go on with the other checks meanwhile. Press Stop on this one when you have seen enough; it writes its
   result for the time it ran.

Read in the result: the size and the frames a second the stream was really asked for, the battery at the
start and the end, the warmest state seen, and how many camera frames arrived. If the glasses lose more
charge in an hour than you can live with, lower "Frames a second" on the Glasses page of Settings to 2 and
run the check again another day. The new rate is not in use until the app has been closed fully: swipe it
away in the app switcher and open it again. Tapping its icon again is not enough. When the saved setting
is not the one in use, the result says so; do not write such a result into the README.

### 3. Lock test (U1)

1. "Lock test", Start.
2. Lock the phone and put it in a pocket.
3. For two minutes, say something now and then. Anything will do: without the key word the guide does not
   answer, and the check only counts.
4. When you hear the two rising notes, take the phone out and unlock it.

Read in the result: how many camera frames and pieces of text arrived while the app was off screen, and the
longest stop of the app's own clock. A "piece of text" is one thing the recogniser sent: words it has
heard so far, or the finished version of them. The app looks at the time once a second during the check;
a longer gap between two looks is a "stop of the clock", and means that the phone had put the app to sleep.

- Frames and text kept arriving, and the clock never stopped for more than a second or two: this set-up
  lives in a pocket.
- The clock stopped for many seconds: the phone put the app to sleep. Switch on "Keep the app awake with
  silence" under Settings, Advanced, stop the session, and run the check again.
- Frames arrived and no text did: the listening did not survive the lock. Try the next hearing set-up.

### 4. Small print (U3)

1. Look at the small print from where you would work.
2. "Small print", Start. Hold still for a few seconds.

A frame of the stream and a still appear under the check, each as it would be sent to the brain, one pixel
of the picture to one point of the screen; drag to look around. Read in the result how large each is and
how long it took. For the still the result gives two sizes: as it came from the glasses (that is the answer
to "how large is the still"), and as it is sent after the phone made it smaller.

- You can read the print in the frame: keep the picture way `frame`.
- Only in the still: set the picture way to `still`.
- In neither: switch on "Read that takes a full photo" under Settings, Advanced, and run the check again. It
  then takes the full photo too. Expect the camera stream to stop for a few seconds each time.

### 5. How the recogniser writes (U5)

1. "How the recogniser writes", Start.
2. In the next minute, say the key word and a question, ten times. Use the part names and numbers you
   would really use.

Each finished piece of text appears under the check as the recogniser wrote it, with a tick when the key
word was found in it. Read in the result how often the key word was found, and how long the finished text
took to come after the last word.

- The key word is written the same wrong way again and again: add that spelling under "Other spellings" on
  the Settings screen.
- It is written a different way every time: try another key word, or the next hearing set-up.
- Part names come out wrong and the hearing set-up is `stream` or `headset`: add them under "Words worth
  expecting" (Settings, Advanced, Hearing), and try the `dictation` recogniser, which uses them.

### 6. Own voice (U6)

1. "Own voice", Start. The guide reads a passage of about half a minute.
2. Listen to the first sentences without speaking.
3. Then say the key word and "stop".

Read in the result: how many words the recogniser wrote while the guide was reading and how many of them
were the guide's own, whether the guide acted on any of them, and whether the "stop" got through.

- The guide acted on its own voice: raise "Deaf after the guide spoke" and "Drop its own words for".
- The "stop" did not get through: an answer can only be stopped with a double tap. Check that with the next
  step.

### 7. Taps and buttons (U9)

1. "Taps and buttons", Start.
2. In the next minute: double tap the temple. Press the capture button once, hold it, press it twice. Tap
   the temple once, and once more. Each of these is counted. The single taps pause and resume the session;
   you hear the tone for it.

Read in the result which of them arrived.

### 8. The other hearing set-ups

Steps 3, 5 and 6 depend on the hearing set-up. For each other set-up you want to compare:

1. "Stop the session" at the top of the First run screen.
2. Settings, Advanced, Hearing: choose `stream`, or `headset`. For those two, press "Prepare the iPhone's speech recognition"
   once, on Wi-Fi.
3. Do steps 3, 5 and 6 again.

With `headset` the session has to be started with the app open. That is expected; note in U1 whether it
then lives on in the pocket.

### 9. Stop the session

Press "Stop the session" at the top of the First run screen, or fold the glasses. Until then the camera
stream runs and the glasses listen, and the pictures of the small print check stay on the screen. The
written results stay on the screen until the app is closed; the pictures and the text shown under the
checks are dropped with the session.

## Writing the answers down

1. At the bottom of the First run screen, "Copy the results". The text holds the numbers and the settings
   in use. It holds no words that were heard, no pictures, no names and no addresses.
2. Send it to the Mac: the clipboard is shared between your own devices.
3. In the [README](../README.md), under "Not known yet", put the answer **in place of** each question, with
   the date and how it was tested. For example, in place of the U1 row (the numbers here are made up):

   > U1. With the phone locked in a pocket, `glasses` keeps running: 812 frames and 9 pieces of text in
   > 104 locked seconds, no stop of the clock. `headset` does too, once started on screen. `stream` was not
   > compared. (2026-12-03, First run screen, two minutes each.)

4. Where an answer changes a default, change the default in the code as well
   (`ios/Packages/SpotterCore/Sources/SpotterCore/SpotterSettings.swift`, `GlassesConfig.swift`,
   `SettingsStore.swift`), so that the next phone starts from what is known.

The pictures and the text shown on the First run screen are dropped when the session ends. Nothing from the
checks is kept on the phone.

## After the first run

The README's "State" table says what "proven" means for each part: a bench session with the phone in a
pocket (the README gives its length), the three example walkthroughs, ten questions in a row. Those are
done with the real brain, from the Session screen. The Session screen shows for each answer how long it
took to begin (U7).
