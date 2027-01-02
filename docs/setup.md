# Setup: from a clean Mac to the app on the phone

What it takes to build the iPhone app, put it on a phone, connect it to the glasses and pair it with the
brain. The brain's own setup is in [brain.md](brain.md). How the app is put together: [app.md](app.md).

**State (2026-11-29):** the app builds and runs in the iOS simulator. A signed build was made with automatic
signing, installed with `devicectl` on a real iPhone (iOS 27) and started there. Steps 2, 3 and 5 below are
corrected from that. Not yet done on a phone: pairing with the brain, a session, the glasses (steps 4 and 6 to 9
are still written from Apple's and Meta's documentation).

## What only the owner can do

These need the owner's accounts, phone or glasses. Nothing in this repository can do them.

| # | What | Where it is below |
|---|---|---|
| 1 | Update the glasses and the Meta AI app. Say which glasses they are (Ray-Ban Meta Gen 1 or Gen 2): the README asks for it, and some answers of the first run depend on it. | |
| 2 | Turn on developer mode in the Meta AI app. | [The Meta AI app](#4-the-meta-ai-app) |
| 3 | Turn on Developer Mode on the iPhone. | [The phone](#3-the-phone) |
| 4 | Join a paid Apple developer team, or have one: the Hotspot Configuration and Wi-Fi Aware capabilities need it. Put the team and an app identifier of your own in `ios/Config/Secrets.xcconfig`, and switch those capabilities on for the identifier. | [Signing](#2-signing) |
| 5 | Allow what the app asks for on the phone: Bluetooth, the local network, and, depending on the hearing set-up, the microphone and speech recognition. | [First start](#6-first-start-on-the-phone) |
| 6 | Register the app with the Meta AI app, and allow the camera and the microphone there. | [The glasses](#7-the-glasses) |
| 7 | Set up a private network between the phone and the Mac (a VPN app on both, such as Tailscale), unless the two will only ever meet on a Wi-Fi that nobody else uses. | [The brain](#8-pair-with-the-brain) |
| 8 | Start the brain on the Mac at an address the phone can reach, and pair. | [The brain](#8-pair-with-the-brain) |
| 9 | After a change on the Glasses page of Settings: close the app fully (swipe it away in the app switcher) and open it again. | [app.md](app.md#on-the-glasses-page-of-settings) |
| 10 | For "Hey Meta, start Bench Spotter": sign up at Meta's Wearables Developer Center, create a project, put a version on a testing channel and join it. | [Start by voice](#10-start-by-voice-later) |

## 1. The Mac

You need:

- **Xcode 26.4 or later**, from the App Store, opened once so that it installs its parts. An iOS simulator
  runtime is needed for the tests (Xcode, Settings, Components).
- **XcodeGen**. It makes the Xcode project from `ios/project.yml`; the project file itself is not in the
  repository. With Homebrew: `brew install xcodegen`.
- **Node 26 or later**, for the brain. See [brain.md](brain.md).

Nothing else. Meta's kit is fetched by Xcode the first time the project is built: `project.yml` names it by
address and exact version. Building therefore needs the internet once, and comes under Meta's developer
terms.

Check that everything is in place, with no phone and no glasses:

```
ios/scripts/core-test.sh     the app's logic, on the Mac. A few seconds.
ios/scripts/test.sh          the app and its tests, in a simulator. About three minutes.
```

## 2. Signing

A build for the simulator needs no team. A build for a phone does.

1. Copy `ios/Config/Secrets.example.xcconfig` to `ios/Config/Secrets.xcconfig`. That file is git-ignored.
2. Put in your team's ten-character identifier (`DEVELOPMENT_TEAM`) and an app identifier that belongs to
   you (`BENCH_SPOTTER_BUNDLE_ID`), such as `com.yourname.benchspotter`. Do not use the placeholder
   `com.example.benchspotter` on a phone.
3. The app needs three capabilities for the glasses' camera stream: **Hotspot Configuration**, **Access
   Wi-Fi Information** and, from Meta's kit 1.2.0, **Wi-Fi Aware** (subscribe only). They are in
   `ios/BenchSpotter/BenchSpotter.entitlements` already (that file is the list of what the app asks Apple for
   beyond what every app gets). With "Automatically manage signing" in Xcode they are switched on for your
   identifier when you first build for the phone. If Xcode refuses, switch them on by hand for the identifier
   at developer.apple.com, under Certificates, Identifiers & Profiles. They need a paid developer team.

   The file has a third entry: the app's own Keychain group, where the pairing with the brain is kept. It
   is the group an app has by default and needs no switch anywhere. Whether Meta's kit needs it to be
   named is not known. If the first build for a phone complains about it, take the entry out and say so
   here.

## 3. The phone

1. Connect the iPhone to the Mac with a cable and trust the Mac when the phone asks.
2. On the phone: Settings, Privacy & Security, **Developer Mode**, on. The phone restarts and asks once
   more. The switch only appears after the phone has been connected to a Mac with Xcode.
3. The app needs iOS 26 or later.

## 4. The Meta AI app

1. Update the glasses and the Meta AI app.
2. In the Meta AI app: Settings, App Info, tap the App version number five times, then switch **Developer
   Mode** on. An app that Meta has not reviewed can then register and use the glasses. Only one such app
   stays registered at a time.

## 5. Build to the phone

```
cd ios
xcodegen generate
open BenchSpotter.xcodeproj
```

In Xcode: choose the scheme `BenchSpotter` and your phone, look under Signing & Capabilities that your team
is chosen and no error is shown, and press Run.

From the command line (done on 2026-11-29):

```
xcrun devicectl list devices
xcodebuild build -project BenchSpotter.xcodeproj -scheme BenchSpotter \
    -destination 'platform=iOS,id=<the phone's 36-character UDID>' -derivedDataPath build/derived \
    -clonedSourcePackagesDirPath build/packages -packageCachePath build/package-cache \
    -allowProvisioningUpdates
xcrun devicectl device install app --device <the phone's identifier> \
    build/derived/Build/Products/Debug-iphoneos/BenchSpotter.app
xcrun devicectl device process launch --device <the phone's identifier> <your app identifier>
```

What went wrong on the way, so you can skip it:

- `xcodebuild` wants the phone's UDID in the destination, not the identifier that `devicectl list devices`
  shows first. Check that the row you pick is a phone: a simulator can show up in that list.
- "No profiles for ..." together with "Unable to log in with account": Xcode's Apple account login had
  expired. Xcode, Settings, Accounts, sign in again, then build again. With a paid team, automatic signing then
  made the development certificate and the profile by itself.
- Launch refused while the phone was locked. Unlock it and launch again.
- "Developer Mode disabled" in `devicectl`: step 3 above. The switch shows only after the phone has been
  connected to a Mac with Xcode.

Always pass the three path options. Without them `xcodebuild` writes into the Library folder of your home.

A debug build has the Simulated glasses screen. A release build has not.

## 6. First start on the phone

The phone asks for permissions as they are first needed. Say yes to:

| The phone asks for | When | Why |
|---|---|---|
| Bluetooth | At the first start. | The glasses. |
| The local network | When the camera stream first starts, or when the brain is first asked at an address on your Wi-Fi. | The glasses' camera stream; a brain on the same Wi-Fi. |
| The microphone | At the first session with the "headset" hearing set-up. | The glasses as a Bluetooth headset. |
| Speech recognition | Only when the older iPhone recogniser is used. | It is Apple's rule for that recogniser. The app keeps recognition on the phone. |

A debug build asks for the microphone and for speech recognition in one more place: the switch "Hear through
this phone's microphone" on the Simulated glasses screen. There the listening is done by Meta's kit for
simulated glasses, and this app cannot keep it on the phone: your voice may be sent to Apple to be turned
into text. See [app.md](app.md#trying-the-app-with-no-glasses).

Do the first "Check the brain" and the first session with the app on screen. A permission that is first
needed while the phone is locked can be refused without a question.

If you will use the "stream" or "headset" hearing set-up: under Settings, Advanced, Hearing, press
**Prepare the iPhone's speech recognition** once while on Wi-Fi. The phone fetches its language model then.

A better voice: in the phone's own settings, Accessibility, Read & Speak, Voices, English, fetch an
"enhanced" or "premium" voice. The app then uses it by itself.

## 7. The glasses

In the app: Settings, Glasses.

1. **Register with the Meta AI app.** The Meta AI app opens, asks, and sends you back.
2. **Allow the camera.** The same way.
3. **Allow the microphone.** Needed for the "glasses" and "stream" hearing set-ups.

The page shows what the app knows: registered, camera allowed, microphone allowed, glasses ready. These
steps cannot be done while a session runs, and a session never asks for them: it stops with one sentence
that says what is missing.

## 8. Pair with the brain

The phone has to reach the Mac. The brain listens on one address only (the line `host` in its settings
file, see [brain.md](brain.md)) and is never open to the internet.

**The link to the brain is not encrypted.** The brain speaks plain `http` (addresses that begin with
`http://`, not `https://`). Whoever can listen on the network between the phone and the Mac can read the
token, your words and the pictures from the glasses. So the network has to do the encrypting: use a private
network between your own devices (a VPN). Use the same Wi-Fi only when nobody else is on it.

| The phone reaches the Mac | Put in the brain's `host` | The app |
|---|---|---|
| Over a private network between your own devices, such as Tailscale. Set it up on the phone and on the Mac first. | The Mac's address on that private network. | Allowed for the addresses such networks use, the ones that begin with 100.64 to 100.127 (written 100.64.0.0/10), and for names ending in `ts.net`. The network encrypts. |
| On the same Wi-Fi | The Mac's address on that network. | Allowed. The phone asks for the local network. Nothing encrypts: not on a Wi-Fi that others use. |
| Under any other name or address, with plain `http` | | Refused by the phone. Use `https`, or one of the two above. |

The Settings screen says under "Paired with" when the link is not encrypted, and when the address is not
on a private network at all.

While the glasses stream their camera, the phone may be on a Wi-Fi network that the glasses themselves
host. The Mac is not on that network. A private network that also works over the mobile network is then the
way to the brain. From Meta's kit 1.2.0, on iOS 26.5 or later, the camera can come over Wi-Fi Aware instead,
and the phone stays on your Wi-Fi: the first time, the app shows a code and asks "Pair the camera link?".
Which of the two your glasses use is README question U2, and the First run screen checks it.

Then:

1. On the Mac, with `host` set as above, start the brain: `cd brain && npm start` to try it, or
   `npm run service -- install` to keep it running as a login service of the Mac (see
   [brain.md](brain.md#as-a-login-service)).
2. On the Mac, `npm run pair`. It puts the pairing link on the clipboard and does not print it. When the
   phone reaches the Mac under another address than `host`, use `npm run pair -- --url http://<address>:8791`.
3. Bring the link to the phone. With the same Apple account on both, the clipboard is shared: on the
   phone, in the app's Settings, press **Paste**. (The field under "Other ways to pair" takes a pasted link
   too, and shows it as dots.) Opening the link on the phone should work as well: the app takes links that start
   with `benchspotter://`, names the address in the link and asks "Pair with this brain?". Nothing is saved
   before you press "Pair", and a link that arrives while a session runs is refused. That way has only been
   tried from inside the app's tests. Never press "Pair" for a link you did not make yourself: from then
   on your questions and the pictures from the glasses go to the address in it.
4. Copy something else on the Mac, so the token does not stay on the clipboard.
5. Pairing asks the brain at once whether it answers: the line under "Paired with" says "Answers". Press
   **Check the brain** for the whole answer: which brain answered, with which model, how fast, and whether
   Claude Code on the Mac is signed in.

The address and token can also be typed, under "Other ways to pair". Either way they are kept in the phone's Keychain
and nowhere else, and the token is never shown.

To remove the pairing, press **Forget the brain** on the Settings screen. Deleting the app does not remove
it from the phone's Keychain: iOS keeps it. The app removes such a left-over itself at its first start after
it is put on the phone again.

### The bench log (optional)

To keep a running record of every session on the Mac, with a sheet of what was found, add to the brain's
settings file:

```json
"benchLog": "bench-log",
"benchLogPictures": "all"
```

`bench-log` is a folder inside the knowledge folder; the brain makes it. Start the brain again
(`npm run service -- install` runs it with the new settings). On the phone, **Check the brain**: the Settings
screen then says "Bench log: On", and the Session screen says that the Mac keeps what is said and seen. What is
kept, and how to delete it: [brain.md](brain.md#the-bench-log) and [PRIVACY.md](../PRIVACY.md#the-bench-log).

## 9. Try it

- **With no glasses**, in a debug build: the Simulated glasses screen, "Use simulated glasses", then Start
  on the Session screen. Type what the glasses "hear". This tries the app, the phone's sound and the way to
  the brain.
- **With glasses**: do [first-run.md](first-run.md) first. It answers the questions that decide which
  settings are right.

## 10. Start by voice (later)

"Hey Meta, start Bench Spotter" needs a project in Meta's Wearables Developer Center and a version of the
app on a testing release channel. On its own side the app is ready: it listens for the request whenever it
is registered and glasses are in reach, answers each request once, and starts a session. Whether it can do
so with the phone locked is README question U8. With the "headset" hearing set-up it cannot: a locked phone
does not open the microphone.

The steps, written from Meta's guide for starting by voice. None of them has been tried:

1. Sign up at the Wearables Developer Center (it asks for a managed Meta account) and create a project.
2. In the project, add the app's identifier: the one in `ios/Config/Secrets.xcconfig`.
3. Set the app's name. It is the word the glasses listen for after "Hey Meta, start", so it has to be clear
   when spoken. The README proposes "Bench Spotter". Meta says to leave "AI" out of the name.
4. Under the experimental capabilities, switch on starting by voice ("Voice Invocation").
5. Make a new version and put it on a testing release channel. A change of a capability does not reach a
   version that exists already.
6. Invite yourself to that channel as a tester, by email, with your ordinary Meta account (a managed
   account cannot be a tester).
7. In the Meta AI app on the phone: Settings, Release Channel, choose that channel.
8. Say "Hey Meta, start Bench Spotter". The Glasses page of Settings shows whether the app is listening for
   it, and the "Taps and buttons" check of the First run counts the requests.

**Not known:** whether a testing channel works with the app as it is built now. The app is built for
developer mode: it carries no project id from the Developer Center (in `ios/BenchSpotter/Info.plist` the
kit's `MetaAppID` is `0`, which means "none"), and there is no place yet to put one. If the channel turns
out to need the project's id and client token in the build, the app has to be changed first: two more lines
in `Secrets.xcconfig`, read by `Info.plist`. Meta's guides also describe a web link in place of the app's
own link for that case, which needs a web address of your own. Find this out before counting on the voice
start, and write here what you found.

## When something does not work

| What you see or hear | What to do |
|---|---|
| "The phone is not paired with the brain yet." | Step 8. |
| "The app is not registered with your glasses yet." | Step 7. Check that developer mode is on in the Meta AI app. |
| "I cannot find your glasses." | Switch them on, unfold them, put them on. Check that they are connected in the Meta AI app. |
| "The camera is not allowed yet." | Step 7. |
| "The glasses are not connected as a headset." | The "headset" set-up, and the phone's sound is not on the glasses. Choose them as the phone's sound device, or choose another hearing set-up. |
| "The headset set-up can only start with the app open on the phone." | Open the app and start there, or choose another hearing set-up. |
| "I cannot hear you. Check the hearing set-up in the app." (in place of the two rising notes, or later in a session) | No recogniser could start, or the one that listened gave up. The Session screen says why under "Details, for finding faults", and the First run screen at its top. Choose another hearing set-up (Settings, Advanced). |
| The error tone in the middle of a session, and "The glasses cannot listen for words here." on the Session screen | The glasses' recogniser could not be started again, after a pause or after the glasses came back. The app tries again every ten seconds. If it stays that way, choose another hearing set-up. |
| The error tone in the middle of a session, and "The iPhone's speech recognition stopped." on the Session screen | The app starts it again by itself. If it keeps happening, choose the other iPhone recogniser under Settings, Advanced. |
| "I cannot reach the brain." | Is the brain running? Is `host` an address the phone can reach? Press "Check the brain". |
| "Something other than the brain answered. Check the brain's address." | The address is another web server, or the phone is on a network that answers everything with its own sign-in page. |
| "The phone is not allowed to use the brain's address." | Plain `http` to an address the phone does not count as private. See the table in step 8. |
| "The brain did not accept the token." | Pair again. |
| "The answer was cut off." | The brain was stopped, or the connection broke, while it was answering. Ask again. In a walkthrough the step has not moved: "next" gives it again. |
| "I have no answer to that. Ask again." | The brain sent an answer with no words in it. Ask again. |
| "Pair with this brain?" when you did not ask to pair | A link that starts with `benchspotter://` opened the app. Press "Do not pair" unless you made that link yourself. |
| No sound at all | Is the phone's sound going to the glasses? The Session screen shows it under "Details, for finding faults" (fold it out), as "Sound goes": "to a Bluetooth device" is the glasses, "to the phone's own speaker" is not. |
| The session stops when the phone is locked | Run the lock test of the First run. Then try "Keep the app awake with silence" under Settings, Advanced. |
