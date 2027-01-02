# Privacy: what Bench Spotter sends where, and what is kept

Bench Spotter is built for one person at their own bench: the person who wears the glasses is the person who runs
the app, the Mac and the Claude account. This page says what leaves each device, where it goes and what stays.
It describes the default setup (brain A). Facts about other companies' services are as read on 2026-11-28, with
the source beside each; check the source, because they change.

## What goes where

| From | To | What | When |
|---|---|---|---|
| Glasses | iPhone app | The camera stream, stills, and either speech as text or microphone sound, depending on the hearing set-up. | Only while a session runs. The wearer starts and ends it. |
| iPhone app | The brain on the owner's Mac | The words of a question or reply as text, one picture (JPEG, at most 1,280 pixels on the long side at the app's default setting) with most messages, and a session id. The desk client on the Mac sends a picture file as it is, with any place and time stored in it. | When the wearer asks, says "next", "look", or answers the guide; also at a double tap or a short press of the capture button. For 12 seconds after an answer, and for two minutes after the guide asked something, speech with no key word is taken as the wearer's, whoever spoke, and is sent with a picture. Over the owner's private network, when the owner pairs the phone with a private address: the app asks before it takes a pairing link and warns when the address is not private. The brain does not encrypt this link: use a network that encrypts by itself (a VPN), not a shared Wi-Fi. |
| The brain | Claude (Anthropic), through the owner's own Claude Code | The same words and picture, the rules for the guide, and the parts of the knowledge folder that Claude reads to answer. | With each message. |
| Claude | The brain, then the app, then the glasses | The answer as text. The app turns it into speech on the phone. | With each answer. |

No sound is sent to the brain or to Claude. Speech becomes text on the glasses (Meta's recognition) or on the
iPhone (Apple's recognition, on the device). One exception, in debug builds only: the switch "Hear through this
phone's microphone" on the Simulated glasses screen uses Meta's test kit with Apple's recogniser as that kit sets
it up, which may send the voice to Apple.

A still or a photo is made again from its pixels on the phone before it is sent, so nothing the glasses wrote
into the file beside the picture (place, time, device) leaves the phone.

## What is kept, and where

| Place | Kept | Not kept |
|---|---|---|
| Glasses | Nothing by this app. | |
| iPhone | Settings; the brain's address and token (in the Keychain). | Pictures, sound, questions, answers. The last question and answer are shown on the Session screen and are gone when the session ends. |
| Mac | The brain's settings and token, in `~/.config/bench-spotter/` or beside whatever settings file is used. Claude Code's own small state file in the home folder, rewritten at every start, and one empty folder per start in the Mac's per-user temporary folder, named after the path of the notes folder. Neither holds words or pictures (looked at by hand on 2026-11-28, Claude Code 2.1.332). Only when the owner switches on the bench log (setting `benchLog`, off by default): the words of every question and answer, the pictures as the setting `benchLogPictures` says (every one by default), and a sheet of what the guide recorded, in that folder inside the notes, readable by that user of the Mac only. See "The bench log" below. | Sound, ever. Without the bench log: pictures, questions, answers, the conversation. Claude Code is started with its session file switched off, and its usage reports and error reports switched off. While a session is open the brain holds in memory which walkthrough and step the wearer is on, also after the conversation was closed for being idle; nothing else, and nothing on disk. |
| Anthropic | What was sent to Claude is kept by Anthropic under the terms of the owner's plan. On the consumer plans that is 30 days, or 5 years when the account's setting "help improve Claude" is on, and then it may be used to train models. Source: https://code.claude.com/docs/en/data-usage | |
| Meta | The app switches off the kit's usage reporting (`Analytics` `OptOut` in its settings). Using the glasses and the Meta AI app is under Meta's own terms. | |

**Recommended:** switch "help improve Claude" off in the Claude account's privacy settings before using the guide,
because pictures from the glasses go to Claude. Meta's developer terms allow data from the glasses to be shared with
a service only to provide what the wearer asked for.

## What the camera may see

- The guide looks only when asked: at a question, at "look", at "next", at a reply. It does not watch.
- It is for the owner's own bench. Do not use it around people who have not agreed to a camera. The glasses'
  capture light must stay visible.
- The guide is told never to identify or describe people in a picture.

## The bench log

Off by default. The owner switches it on in the brain's settings on the Mac, and the app then says on the Session
screen and in Settings that "the Mac keeps what is said and seen". It keeps:

- every question or command and every answer, as text, with the time and the walkthrough step;
- the picture the guide was sent with each, as the phone sent it (the phone has already made it again from its
  pixels, so no place or time is stored in it); `benchLogPictures` can keep only the pictures of answers that
  recorded something, or none;
- a sheet with the latest state of each item the guide recorded with the wearer.

It stays on the Mac, in a folder inside the notes with a `.gitignore` that keeps git out. The guide may read it
when the wearer asks about an earlier session, and what it reads goes to Claude like any other note. It is never
sent anywhere else. The camera sees what the wearer looks at, so with the log on a picture of anyone in view is
kept: do not use it around people who have not agreed to it.

## Deleting

- **Phone:** in the app's Settings press "Forget the brain", then delete the app. Deleting the app alone leaves
  the brain's address and token in the phone's Keychain (iOS keeps them); the app removes such a left-over at its
  first start after it is installed again.
- **Mac:** stop the brain. Delete `~/.config/bench-spotter/`, and the `token` beside any other settings file you used. If you paired a phone, delete the pairing link from any clipboard history tool. With the bench log on, delete its folder inside the notes (a day's file and its folder of pictures can be deleted on their own), and set `benchLog` to `""` to stop it.
- **Anthropic:** what was sent through Claude Code is deleted on Anthropic's schedule above. The setting is in the
  Claude account's settings, under Privacy.

## If you run this for anyone but yourself

Then this page is not enough. The default brain is one person's own Claude Code with their own login, which is not
something to offer to other people; use the API brain with your own key and agreement, write your own privacy
policy, and read Meta's developer terms and acceptable use policy:
https://wearables.developer.meta.com/docs/develop/dat/acceptable-use/
