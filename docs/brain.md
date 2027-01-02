# The brain and the desk client

The brain is a small service for the owner's Mac. The app sends it the wearer's words and one picture. It hands
them to Claude, in a conversation that has read the owner's notes, and sends the answer back as it is written.
The desk client talks to the same service from a terminal, so the brain can be tried with no phone and no glasses.

Both live in `brain/`. They need Node 26 and nothing else: no packages are installed.

**State (2026-11-28; login service 2027-01-01; bench log 2027-01-02):** built; 521 tests pass without Claude. The manual check against the real Claude Code
passed R11 to R15 on the rules as they are now twice in a row on the fast setting and once on the careful one, and its
three extra parts passed once; the runs are written down in [The manual check](#the-manual-check-with-the-real-claude-code). The
owner's own notes were tried through the desk client the same evening (three requests to be guided, with side
questions, a picture, a change of walkthrough and coming back). Nothing has been tried with the app on a phone
or with glasses.

## What you need

- Node 26 or later.
- For the default brain: Claude Code, installed and signed in with the Claude plan (`claude`, then `/login`).
- No `ANTHROPIC_API_KEY` and no `ANTHROPIC_AUTH_TOKEN` in the terminal that starts the brain. With either one,
  the brain refuses to start. A key would turn the plan into a pay-per-use bill.
- Extra usage switched off in the Claude account, if you never want to pay for it. The brain can see paid extra
  usage only on a request that already used it. It then stops asking (see `busy` under
  [The calls](#the-calls)), but that one request has been made. The switch in the account is the sure stop.

The fake brain needs only Node.

## Settings

The settings live outside the repository, in `~/.config/bench-spotter/brain.json`. To use another file, put its
path in the environment variable `SPOTTER_CONFIG`, or start with `--config <file>`. Copy
`brain/settings.example.json` to begin.

| Setting | Default | What it is |
|---|---|---|
| `knowledgeDir` | none; must be set | The folder with the notes. Claude Code runs inside it and reads nothing outside it. `~` is understood. Refused: the home folder or a folder that holds it; a folder that holds the settings file (the token sits beside it); a folder with a `.claude/settings.json` in it (see [what it loads](#what-the-claude-code-process-may-do-and-what-it-loads)). |
| `primeFiles` | `[]` | Files the conversation reads when a session starts, as paths inside the knowledge folder. Name the index and the procedures you walk most. |
| `brain` | `"claude-code"` | `"claude-code"` or `"fake"`. |
| `model` | `"claude-sonnet-5"` | The model Claude Code is asked for. |
| `thinking` | `"off"` | `"off"` or `"default"`. Off is the fast setting from the README. The careful setting is `"model": "sonnet"` with `"thinking": "default"`. |
| `host` | `"127.0.0.1"` | The one address the brain listens on. Put the Mac's private network address here to reach it from the phone. "Every network" is refused in every spelling (`0.0.0.0`, `::`, `0`, `0x0`, `::ffff:0.0.0.0` ...), before the port is opened. The link to the brain is not encrypted. Use an address on a network that encrypts by itself (a VPN), not a shared Wi-Fi. |
| `port` | `8791` | |
| `idleMinutes` | `30` | After this long without a call the session's conversation is closed and its Claude Code process ends. The session itself stays: the brain keeps, in memory, which walkthrough the wearer is in and which one was left, and tells the next conversation. |
| `rotateAfterPictures` | `40` | After this many pictures the conversation is replaced by a fresh one, once the session has been quiet for 30 seconds and the guide waits for nothing; at twice as many, at once. See [How a walkthrough is kept](#how-a-walkthrough-is-kept). |
| `claudePath` | `"claude"` | The Claude Code program: a name looked up on `PATH`, or a full path. |
| `maxSessions` | `1` | How many sessions may be live at once. A new one ends the oldest. |
| `benchLog` | `""` | The [bench log](#the-bench-log): a folder inside the knowledge folder, for example `"bench-log"`, where the brain writes every message and answer with the pictures, and a sheet of what the guide recorded. Empty: the log is off, and nothing of a session is kept. Refused: a full path, a folder outside the notes or a link that leads out of them, the notes folder itself, `.claude`, a name with a comma or a square bracket. The fake brain keeps no log, and says so; `npm run pair`, the desk client and `npm run service -- status` do not look at this setting. |
| `benchLogPictures` | `"all"` | Which pictures the bench log keeps: `"all"`, `"records"` (only with an answer that recorded something and was heard) or `"none"`. |

The settings are checked at start. A wrong one stops the brain with one sentence that names it. A setting the
brain does not know is refused, so a typing mistake cannot hide.

Keep the settings file outside any git checkout. The token is written beside it, and in a checkout it would be
one `git add` away from a commit. `npm start` and `npm run pair` refuse a settings file that has a `.git` in
its folder or in a folder above it.

## Start

```
cd brain
npm start
```

It prints the address it listens on. On the first start it makes the token. With any `host` but the Mac's own
it also prints that the link is not encrypted.

| Command | What it does |
|---|---|
| `npm start` | The brain, with the settings file. |
| `npm start -- --brain fake` | The fake brain, with the same settings file and token. |
| `npm start -- --config <file>` | Another settings file. The token sits beside it. |
| `npm start -- --host <address> --port <number>` | Overrides for one run. |
| `npm run fake -- --port <number> --token <test token>` | The fake brain for tests. It reads no file and writes none. |

Stop it with Ctrl-C. Every session is ended and every Claude Code process with it.

### As a login service

For everyday use, let the Mac keep the brain running:

```
cd brain
npm run service -- install
```

| Command | What it does |
|---|---|
| `npm run service -- install` | Makes the brain a login service of this Mac: it starts when you log in, and again when it stops with an error (after at most half a minute). It checks the settings the way `npm start` does, refuses while something else holds the port (stop a brain started by hand first), and ends by asking the brain how it is. Run it again after changing the settings. |
| `npm run service -- status` | Whether the service runs, its process number, and whether the brain answers and Claude Code is signed in. |
| `npm run service -- remove` | Stops the service and removes it. `npm start` works as before. |
| `npm run service -- install -- --config <file>` | The same with another settings file. |

The service is a launchd agent, `~/Library/LaunchAgents/local.bench-spotter.brain.plist`. It names Node, the entry
file, the settings file, the log and the folders where Node and Claude Code are found. It holds no token and no key,
and launchd passes on nothing from a terminal, so an `ANTHROPIC_API_KEY` set in a shell cannot reach it. Its output
goes to `brain.log` beside the settings file: the address it listens on and one line per session start, end or
failure, never a word of a session. macOS may show a note that a background item was added; it is listed under
System Settings, General, Login Items & Extensions.

A sleeping Mac does not answer. Keep it awake while you work at the bench (System Settings, Energy, or
`caffeinate -i` in a terminal).

## The token and pairing

Every call needs `Authorization: Bearer <token>`.

- The token is 32 random bytes, written as 64 hex characters. It is made on the first start and kept in the file
  `token` beside the settings file (`~/.config/bench-spotter/token`), readable by the owner only (mode 600).
- It is compared in constant time.
- Nothing prints it: not the brain, not `npm run pair`, not the desk client, not a refusal.

```
npm run pair
```

puts the pairing link `benchspotter://pair?url=<brain address>&token=<token>` on the clipboard and says that it
did. Paste it into the app, under Settings. Then copy something else, so the token does not stay on the clipboard.
A clipboard history tool keeps the link: delete it there too.
`npm run pair -- --url <address>` puts another address in the link, for when the phone reaches the Mac under a
different name than the one in `host`. For an `http://` address that is not the Mac's own it says that the link
to the brain is not encrypted.

To make a new token: stop the brain, delete the `token` file, start the brain, pair again.

## The calls

The same for every brain. JSON in, JSON out, except `/ask`, which answers with an event stream.

| Call | Body | Answer |
|---|---|---|
| `GET /health` | | `{"version":"0.1.0","brain":"claude-code","model":"claude-sonnet-5","signedIn":true,"benchLog":false}`. `benchLog` says whether the brain keeps a [bench log](#the-bench-log); the app shows it. |
| `POST /start` | `{"session":"<id>"}` | `{"session":"<id>","brain":"claude-code","model":"claude-sonnet-5"}` once the notes are read. Starting a live session again does nothing, or wakes its conversation up again. |
| `POST /ask` | below | An event stream, below. |
| `POST /end` | `{"session":"<id>"}` | `{"session":"<id>","ended":true}`. `false` when there was no such session; that is not an error. |

A session id is 1 to 64 letters, digits, dots, underscores or hyphens. The app makes it.

**The body of `/ask`:**

| Field | Values | Notes |
|---|---|---|
| `session` | an id | A session the brain does not know is started first; the stream then begins with `working`. The same when the session's conversation was closed after `idleMinutes`. |
| `text` | up to 2,000 characters | The words as heard. Needed for a question and a reply. For a command it is ignored. |
| `kind` | `question`, `reply`, `command` | Left out: `command` when `command` is there, else `question`. |
| `command` | `next`, `back`, `where`, `more`, `look`, `leave` | Only with `kind` `command`. |
| `image` | a JPEG as base64 | Optional. At most 4 MB once decoded. |
| `detail` | `short`, `long` | Optional. `long` is the answer of up to eight sentences. `more` always means `long`. |
| `resume` | `{"walk":"<id>","step":5,"total":8}` | Optional, and not in the README's table. See [After a restart of the brain itself](#after-a-restart-of-the-brain-itself). |

**The events of `/ask`.** Each is `event: <name>`, then `data: <JSON>`, then an empty line. Lines that start with
`:` are comments: one when the stream opens, then one every 5 seconds.

| Event | Data | Notes |
|---|---|---|
| `meta` | `{"walk":"no-sound","step":5,"total":8,"expect":"yesno","look":false}` | Before any text. `walk` is `"none"` outside a walkthrough, with `step` and `total` 0. It can come a second time in one answer: when Claude corrects itself, when an answer ends with a question that its state line did not wait for (the second one waits for a choice), and when an answer that had moved the step is cut off or lost, to say that the step did not move after all. The last one counts. |
| `working` | `{}` | The brain is looking something up, or is starting a conversation. At most once per answer. |
| `text` | `{"text":"Step 5 of 8. "}` | A piece of the answer. Join the pieces as they are; spaces and line breaks are in them. |
| `done` | `{"interrupted":false,"firstTextMs":640,"totalMs":980}` | The end. `interrupted` is true when the answer was replaced or cancelled. `firstTextMs` is `null` when no text was sent. Both times count from the moment the brain had the whole request. |
| `error` | `{"code":"timeout","say":"That took too long. Ask again."}` | The end, in place of `done`. |

Every stream ends with exactly one `done` or one `error`, also when the brain is stopped in the middle of an
answer. A second `/ask` for the same session replaces the one still running: the first stream ends with `done`,
interrupted. Closing the connection cancels the answer.

**An answer that was cut off does not count.** When an answer ends interrupted, or Claude Code dies in the
middle of it, the walkthrough stays where it was before the message. A "next" that was replaced, cancelled or
lost has not moved the step, so the next "next" gives the step nobody heard, not the one after it. Claude Code
may still hold the whole answer it was writing; the brain therefore puts `[resume walk=... step=...]` in front
of the next message, with the step the wearer is really on.

**Refusals.** A call the brain will not take is answered with a status that is not 200 and the body
`{"code":"...","say":"..."}`. `say` is one sentence the app can speak.

| Status | `code` | When |
|---|---|---|
| 401 | `unauthorized` | The token is missing or wrong. |
| 400 | `bad_request` | The body is not JSON, or a field is missing or not valid. |
| 413 | `bad_request` | The body, the picture or the words are too large. |
| 404, 405 | `bad_request` | No such call. |
| 503 | `not_signed_in`, `busy` | `/start` could not start Claude Code's conversation; or the brain is being stopped. |
| 504, 502 | `timeout`, `brain_restarted` | `/start` took too long, or Claude Code could not be started. |

A `/start` the brain refuses for one of the last four codes is one line in the brain's own output:
`start failed: <code>`. The same when the start happens inside `/ask`.

**The error codes**, in a refusal of `/start` or in the `error` event:

| Code | What happened | What the brain did |
|---|---|---|
| `not_signed_in` | Claude Code is not signed in. | Stopped the process. Sign in at the Mac; the next message is answered, with no restart. |
| `not_signed_in` | Claude Code reported a key in place of the plan sign-in; or it started with a tool, a connector, a permission mode or an additional folder the brain did not ask for; or its start report lacks one of those lists. | Stopped the process, wrote one line that says which, and starts no Claude Code again until the brain itself is started again. Every further start could send one request before it is stopped. `/health` says `"signedIn": false` for as long. |
| `not_signed_in` | The notes folder holds a `.claude/settings.json`. | Started nothing. With the file gone the next message is answered, with no restart. |
| `busy` | The plan refused a request (its limit), in the plan's own report or at the end of an answer. | Stopped the process and refuses for 15 minutes without calling Claude, then tries again. A request the plan refuses costs nothing. |
| `busy` | A request ran on paid extra usage. | Stopped every session's process. It asks again only after the time the plan's report gives for the reset of its window; when the report gives none, or one that cannot be right, not until the brain is started again. What these fields of the report mean was read from one account's reports, not from documentation. |
| `busy` | Claude kept failing. | Interrupted the answer. The next message is tried as usual. |
| `timeout` | Nothing came from Claude Code for 20 seconds, or the whole answer took more than 90. | Interrupted the answer. If that did not work, killed the process; the next message gets a fresh one. |
| `brain_restarted` | Claude Code died in the middle of the answer; or it took a message the brain did not send. | The next message gets a fresh process, which is told the walkthrough and the step from before the lost answer. |
| `brain_restarted`, with "The brain could not start Claude Code on the Mac." | Claude Code could not be run, or left before it had read the notes. | Wrote one line with its exit code. Nothing gets better by asking again: see [When something is wrong](#when-something-is-wrong). |
| `bad_request` | The session was ended while the answer was being prepared. | |

## The desk client

```
npm run ask                 type what you would say
npm run ask -- --say        and hear the answers through the Mac's speaker
```

It reads the address from the settings and the token from the token file. `--url <address>` and `--session <id>`
override the address and the session id. The prompt shows the walkthrough, the step, and what the guide is
waiting for: `[no-sound 5/8, yes or no?] >`.

| Type | What happens |
|---|---|
| any words | A question. After the guide asked something, a reply. |
| `/look <file.jpg>` | The picture goes with your next line. JPEG only, at most 4 MB. The path may be typed as the Mac's terminal writes it: in quotes, with a backslash before each space, or starting with `~/`. The file is sent as it is, with any place and time stored in it. |
| `next`, `done`, `okay` | In a walkthrough: the next step. |
| `go back` | In a walkthrough: the step before. |
| `where was I` | In a walkthrough: the current step again. |
| `tell me more` | The longer answer. |
| `look` | The guide says what it sees. Attach a picture first with `/look`. |
| `leave this walk` | The walkthrough ends. The guide remembers the step. |
| `say that again` | The last answer is repeated here. Nothing is sent. |
| `goodbye`, `/quit`, Ctrl-D | The session ends. |
| Ctrl-C | Stops the answer that is arriving. At the prompt it ends the session. |

Outside a walkthrough, `next`, `go back`, `where was I` and `leave this walk` are sent as plain words, as the app
would not hear them at all.

**For scripts:** one message, and the events printed as JSON lines.

```
bin/spotter --once "what is this connector for?" --image board.jpg
bin/spotter --once "guide me through the no sound fault" --session bench-1
bin/spotter --once "next" --session bench-1
bin/spotter --once "yes" --kind reply --session bench-1
bin/spotter --command where --session bench-1 --end
```

Without `--session` the session is started, asked and ended. With `--session` it is left running, so a
walkthrough can go over several calls; `--end` ends it. `--detail long` asks for the long answer. The exit code
is 0 after `done` and 1 after an error or a refusal. A refusal is printed as one line:
`{"event":"error","data":{"code":"unauthorized","say":"..."},"status":401}`.

## The fake brain

Fixed answers and one scripted walkthrough, with no Claude. It is what the app's tests run against, and a way to
try the app or the desk client on a computer with no Claude Code.

```
npm run fake -- --port 8791 --token test-token-0123456789
```

This form reads no file and writes none, listens on `127.0.0.1`, and takes the token from the command line (16
or more letters, digits, dots, hyphens or underscores). `--port 0` picks a free port; the line it prints ends
with the address.

**A plain question** is answered with: `This is the fake brain. No picture came with your question. You asked:
<the first 80 characters>`. With a picture the middle sentence is `A picture of N kilobytes came with your
question.` With `detail` `long` five more sentences follow. `meta` is the place in the walkthrough, or no
walkthrough. Text comes one word at a time, 40 ms apart.

**The walkthrough** is `lamp-check`, five steps. It starts when a question has "guide me" or "walk me" in it.

| Step | The guide says | `expect` | `look` | What moves it on |
|---|---|---|---|---|
| 1 | `Step 1 of 5. Unplug the lamp before you touch it, because it runs on mains power. Say next when it is unplugged.` | `none` | `false` | `next`: step 2. |
| 2 | `Step 2 of 5. Check the bulb. Is it screwed in firmly?` | `yesno` | `false` | Reply "yes": step 4, and it says step 3 is skipped. Reply "no": step 3. `next`: step 4, with "Taking the bulb as firm." Anything else as a reply: it asks again. |
| 3 | `Step 3 of 5. Screw the bulb in until it is snug, not hard.` | `none` | `false` | `next`: step 4. |
| 4 | `Step 4 of 5. Look at the switch on the cord, and say look when you have it in view.` | `none` | `true` | `next`: step 5. |
| 5 | `Step 5 of 5. Plug the lamp in and switch it on. Does it light?` | `yesno` | `false` | "yes", "no" or `next`: the walkthrough is finished and `walk` is `none`. |

| Command | In the walkthrough | Outside it |
|---|---|---|
| `next` | As in the table. | `No walkthrough is in progress.` |
| `back` | The step that was given before this one, also across the skip. At step 1: `This is the first step.` and the step again. | `No walkthrough is in progress.` |
| `where` | `You are on step 2 of 5: check that the bulb is firm. After it comes: screw the bulb in.` | `No walkthrough is in progress.` and, if one was left, `You left the lamp check at step N.` |
| `more` | The long form of the step, five sentences. The step does not change. | The long form of the last answer. |
| `look` | With a picture: `A picture of N kilobytes came through. That looks right for step N.` Without: `No picture came with that. Look at the part and say look again.` | The same, without the sentence about the step. |
| `leave` | `Leaving the lamp check. I will remember step N.` and `walk` is `none`. | `No walkthrough is in progress.` |

A question in the middle is answered with the fixed answer, and `meta` stays on the step. A question with "back
to", "return to" or "resume" in it goes back to the step that was left. An answer that is cancelled does not
count: the walkthrough stays where it was before the message.

**Switches for tests**, said as a question:

| Words in the question | What the fake brain does |
|---|---|
| `fake error <code>` | Sends one `error` event with that code (`not_signed_in`, `busy`, `timeout`, `brain_restarted`, `bad_request`) and the sentence `This is the fake error <code>.`, with spaces where the code has underscores: `This is the fake error brain restarted.` |
| `fake error <code> once` | The error the first time only. The same words again get `working` and then the plain answer, the way a brain answers that had to start its conversation again. Each code has its own switch, for the life of the session. |
| `fake reading` | Answers `What does the label on the bulb say?` with `expect` `reading`; `walk` and `step` stay as they are. The reply that follows is answered as a plain question, and `expect` is back to what the step says. |
| `fake choice` | The same with `Do you want the short list or the long one?` and `expect` `choice`. |
| `fake working` | Sends `working`, waits a third of a second, then answers. |
| `fake slow` | The long answer at a quarter of the speed: about nine seconds. For replacing and cancelling. |
| `fake silence` | Nothing for 12 seconds, then the answer. Only the comment lines arrive meanwhile. |
| `fake record <item>` and `fake record <item> <works\|fixed\|fix\|parts>` | Hands the service a record for the bench log, after `meta`, with the words `recorded by the fake brain`, and answers `Noted: <item>.` or `Noted: <item>, needs parts.`; `walk` and `step` stay as they are. The fake brain keeps no log itself: with the service's log on (in the tests) the record is written there. |

## What the Claude Code process may do, and what it loads

One process per session, started in the knowledge folder and kept running until the session ends.

**It may:** read a file, list files and search files, inside the knowledge folder. Those are its only three tools.

**It may not:** write or change a file, run a command, open a web page, use a connector (mail, chat, drive) or
start another agent. These tools do not exist in the process. A request that would need approval is refused at
once; nothing waits for a click.

**It loads:**

- The sign-in Claude Code already has on this Mac. The brain never reads, stores or forwards it.
- The rules for the guide, `brain/prompt/guide.md`, added to Claude Code's own instructions.
- A file `CLAUDE.md` in the knowledge folder, and in the folders above it, if there is one. That is where notes
  usually keep their own index and rules.

**A `.claude/settings.json` in the knowledge folder is refused.** Claude Code would load it as the project's
settings, with no question asked: tried on 2026-11-28 with Claude Code 2.1.332 and the brain's own command line,
its hooks ran shell commands at every start and every message and were handed the wearer's words, and its `env`
block was applied. So the brain does three things. It starts Claude Code with every hook switched off. It
refuses to start while that file exists, at start and again before each new process, because the `env` block and
a key helper in it cannot be switched off from the command line. And it stops a process that reports an
additional folder. Settings of the owner's own for that folder belong in `.claude/settings.local.json`, which
this Claude Code is started not to load.

**It does not load:** the owner's personal Claude Code settings, personal instructions (`~/.claude`), plugins,
skills, commands or connectors, and no hook is run. The process is started with the setting that refuses messages
from other Claude sessions on the Mac; that it drops them has not been tried here. If the process takes a message
the brain did not send all the same, it is stopped and not a word of that answer is passed on.

**Its environment** holds `HOME`, `USER`, `PATH`, `TERM` and five switches, and nothing else from the terminal
that started the brain. The switches turn off Claude Code's own memory files, its second "advisor" model, its
usage reports and its error reports; with `thinking` `off` a fifth sets the thinking allowance to zero.

**What is kept:** nothing by the brain, unless the owner switches the [bench log](#the-bench-log) on. The picture
goes from memory to the process as text, and only the bench log ever writes it to a file. Claude Code is started without a session file. When the session ends the process ends, and
the conversation with it. Claude Code itself rewrites its own small state file in the home folder on every
start, as it always does; no words or pictures are in it. On 2026-11-28 it also left one empty folder in the
Mac's per-user temporary folder for each start, named after the path of the notes folder, with no file in it.
What Anthropic keeps is in [PRIVACY.md](../PRIVACY.md).

What the tests prove of this: that the brain's own code writes no file into its temporary folder, the home
folder or the notes during a session with pictures, and that the process is gone afterwards. They run against
the stand-in, which writes nothing, so they say nothing about what the real Claude Code leaves. That was looked
at by hand on the date above, and is not part of `npm run check:live`.

**Checked on every message:** that the process says it uses the plan sign-in and no key; that it has only the
three tools and no connector; that it runs in the permission mode that refuses whatever would ask; and that it
may read no folder outside the notes folder. A list that is missing from Claude Code's start report counts as a
failure: the brain then cannot know. If any of it fails the process is stopped, the answer is `not_signed_in`,
the brain writes one line that says what was wrong (tool and connector names, never a folder), and it starts
no Claude Code again until it is started again itself. A model other than the one in the settings is not
refused, because the careful setting `sonnet` comes back as a longer full name; it is one line in the output.

## How a walkthrough is kept

Claude starts every reply with one line that is never spoken:

```
@@ walk=<id|none> step=<n>/<total> expect=<none|yesno|reading|choice> look=<yes|no>
```

- The brain takes the line out of the text as the text arrives, and turns it into the `meta` event. No part of
  it is ever passed on as words, also when it arrives cut in pieces.
- The reader is forgiving: back-ticks, asterisks, `>` or `-` around the line, a fence of back-ticks on the lines
  around it, a missing part, colons for equals signs, `step=1 of 8`, `expect=yes/no`. A walk or a step it cannot
  read keeps its last value. `expect` and `look` it cannot read are `none` and `no`.
- A walk id that is not an id (`procedures/no-sound`, a name with an apostrophe, a name of 70 characters) is made
  into one when no walkthrough is on: lower case, every run of other characters one hyphen, at most 64
  characters. Otherwise the walkthrough would stay switched off for its whole length. With a walkthrough on, the
  last id stands.
- When the answer follows on the same line, because the line break after the state line was forgotten, it is
  still spoken: whatever comes after the last of the four parts, if it is two words or more.
- When the line is missing, the last state stands and the text is passed on, once that part of the answer is
  complete.
- Words that come before any state line and are followed by a look-up ("I need to check the notes") are not
  passed on.
- The brain remembers the walkthrough in progress and the one before it, in memory only. A walkthrough that was
  finished is forgotten: when `next` or a reply ends in `walk=none`, it is not kept as one the wearer left.
- The wearer's words never reach Claude with a square bracket in front: a `[` at the start is changed to `(`,
  because lines in square brackets are the brain's own (`[prime]`, `[resume ...]`, `[left ...]`,
  `[detail=long]`).

**What the guide is waiting for.** `expect` says what this reply asks of the wearer, and the app listens for a
bare "yes", "no" or reading only while it is not `none`. The rules (`brain/prompt/guide.md`) say:

- A step has a check only when the notes make what comes next depend on what the wearer finds, also when they
  spell out one outcome only ("if you hear the tone, go to step 8"). Every reply that gives such a step ends
  with one question about it, also after a skip, after `next` and after `go back`. A step that just says what
  to do or what to look for gets no question.
- When the check turns on a measured value or on what a display shows, the guide asks for the value, sets
  `expect=reading`, and judges the value against the notes itself. It does not ask "is it 8 volts or more?":
  the app would then listen for yes or no and not hear "it says 9.1".
- An answer that skips steps begins with the outcome and the step number, then gives the step, then its
  question: "No rubbing, so step 4 of 6. Spin the wheel by hand. Does it turn freely?"
- An offer is not a walkthrough. While the guide offers a list it put together, or asks which procedure is
  meant, `walk` and `step` stay as they were: `walk=none step=0/0 expect=yesno` outside a walkthrough. The app
  takes any `walk` other than `none` for a walkthrough in progress and then hears "next" without the key word,
  so the list gets its id only with the reply that gives its first step.

**The wait that stands.** One thing the brain does not leave to the rules. A side question, `look`,
`tell me more` and `where was I` do not answer the guide's own question. When the reply to one of them stays on
the same step and its state line waits for nothing, the brain puts the `expect` from before into `meta`. Without
this the app would stop listening for the wearer's "yes" after any question in the middle of a check, and after
"where was I". A reply, `next` and `go back` end the wait when the state line says so, and nothing is carried
over outside a walkthrough or to another step. The same holds after Claude Code was restarted in the middle of
a check. It does not hold after a restart of the brain itself, which has forgotten what was asked.

**A question with nothing waited for.** The second thing the brain does not leave to the rules. When an answer
ends with a question mark and its state line said `expect=none`, the brain sends a second `meta` before `done`
with `expect` set to `choice`, and remembers that. `choice` is the widest kind: the app then takes "yes", "no"
and the words the guide offered. Both the app and the desk client take the last `meta` of an answer. In 76
answers of the real model on the made-up notes it did not happen once, and it was first left out; on the owner's
own notes the same day it happened in about one answer in fifteen ("want me to switch to it?" with nothing
waited for), and the wearer's bare "yes" would not have been heard. The manual check counts how often the brain
had to do it.

**When the conversation is lost.** If Claude Code dies, is killed after a time-out, is closed after
`idleMinutes`, or the conversation is replaced after many pictures, the brain starts a fresh process, has it
read the prime files, and puts one line in front of the wearer's next words: `[resume walk=no-sound step=5/8]`,
and `[left walk=signal-path step=1/7]` for a walkthrough the wearer left. The rules tell Claude what these mean.
The same `[resume ...]` line goes in front of the next message after an answer that was cut off, in the
conversation that is still there: it says where the wearer really is.

**When the conversation is replaced after many pictures.** A fresh conversation knows the walkthrough and the
step and nothing else: not the question the guide has just asked, not what a follow-up or "tell me more" refers
to. So the replacement waits for a quiet moment:

- From `rotateAfterPictures` pictures on, the conversation is replaced once 30 seconds have passed since the last
  answer with no new message, and only when the guide waits for nothing (`expect` is `none`) and the walkthrough
  is not a list the guide put together. The 30 seconds are longer than an answer takes to speak plus the app's
  12 seconds for a follow-up. If the guide is waiting for a reply when they are over, the end of the next
  answer looks again.
- At twice that many pictures, or at 16 MB of pictures counted as base64 text, it is replaced right after the
  answer, whatever the guide was doing. The 16 MB is a constant in `src/brains/claude-code.ts`, not a setting.
  It is half of the 32 MB that Claude Code's documentation gave on 2026-11-28 as the ceiling for one request
  with every earlier picture in it (read, not tried), so it is not doubled the way the count is.

**A list the guide put together** exists only in the conversation that made it. The rules give it an id that
starts with `made-`, and that is how the brain knows not to replace its conversation. When the conversation is
lost all the same, the rules tell the new one not to build the list again silently: it says that the list has to
be put together again and may come out differently, and asks.

**After a restart of the brain itself.** Then the brain has forgotten everything, as it keeps nothing on disk.
The app still knows the last `meta`. It can hand it back in the optional field `resume` of `/start` or `/ask`;
the brain uses it only when it does not know the session. The desk client does this.

**Commands** go to Claude as fixed phrases. They are in one table, in `brain/prompt/guide.md`; the code reads
the phrases from there.

| `command` | Phrase sent to Claude |
|---|---|
| `next` | `next` |
| `back` | `go back` |
| `where` | `where was I` |
| `more` | `[detail=long] tell me more` |
| `look` | `look` |
| `leave` | `leave this walk` |

## The bench log

Off until the owner sets `benchLog` in the settings. Then the brain keeps a running record of every session on
the Mac, so the wearer can come back to what was seen and done: by reading it, or by asking the guide.

```
<knowledge folder>/bench-log/
  .gitignore            "*": git never picks the log up, even when the notes are a repository
  2027-01-02.md         every message and answer of that day, in order, with the time
  2027-01-02/           the pictures the guide looked at, as the phone sent them
    10-42-13.jpg
  sheet.md              one row per item: the latest state the guide recorded with the wearer
```

**Who writes it.** The brain's own code, when an answer has ended: the wearer's words (a spoken command as the
command), the answer as it was sent, the walkthrough and the step, the picture, and how the answer ended (cut off,
or the sentence the wearer heard when none came). A session's start and end get a line too. Claude Code still has
no tool that writes. A write that fails is one line in the brain's own log; the answer is never held up by it.

**What the guide adds: records.** The priming line says `[bench log] bench-log` when the log is on, and only
then do the rules in `brain/prompt/guide.md` let the guide mark what the wearer settled, on a line of its own after
the state line that is never spoken:

```
@@ record item=U14 verdict=parts speaker lead
```

`verdict` is `works`, `fixed` (it works after a repair), `fix` (needs a repair) or `parts` (needs parts). A record
with an item and a verdict goes into the day's log and onto the sheet, where it takes the row of that item; one
without a verdict is a note, in the day's log only. The guide says in words what it noted. A record from an answer
that was cut off or failed is written in the log, marked, and not put on the sheet: the wearer did not hear it. The
reader is forgiving, as with the state line: the order of the parts, a few other spellings of the verdicts
(`needs-parts`, `ok`), an item in quotes and a record written on the state line's own line are all understood.

**The sheet** is a Markdown table, sorted by item the way a person counts (U2 before U10). It can be edited by
hand: the brain reads the rows back and keeps those it did not write. If the table is gone, the brain leaves the
file alone and says so in its log.

**Reading it back.** The log lies inside the knowledge folder, so the guide can read it with the tools it
already has. Asked "what did we find on that one yesterday?", "what is still open?" or "where did I stop?", it
reads the sheet or searches the day files.

**Tried with the real Claude Code** on 2027-01-02, through the desk client, against a copy of the made-up notes in
`brain/test/kb/` (about 16 model turns on the plan, fast setting). "Unit 7 works fine now" was recorded as fixed,
"it still works" as works, "needs new screws" as needs parts, "write down that the bench supply reads nine volts"
as a note, and a new session asked "what did we find on unit twelve earlier today?" looked the log up and answered
from it. Two faults showed and were fixed the same day: the model wrote `item=none` for a note about no item (now
read as no item), and once recorded "note that the cord looks worn" as needs a fix (the rules now say a request to
note something is a note). With the first wording it also asked before recording a state the wearer had already
said; the rules now take the wearer's own words as agreement. Not tried: the owner's own notes, a walkthrough, a
picture, or the app on a phone.

**Privacy.** The folder and its files are for this user of the Mac only (mode 700 and 600). Nothing of the log
leaves the Mac except the parts the guide reads to answer, which go to Claude like the rest of the notes. The app
says on the Session screen and in Settings when the brain keeps a log. See [PRIVACY.md](../PRIVACY.md).

## Tests

```
cd brain
npm test
```

521 tests, about 37 seconds, no Claude and no plan. They use a temporary folder for settings, token and notes,
and never the owner's real ones.

| File | What it covers |
|---|---|
| `test/stateline.test.ts` | The state line as a table of cases, with the badly written ones; words on the same line; taking it out of text cut at every possible place; the memory of two walkthroughs; the wait that stands; the record line as a table of cases, and one written on the state line's own line. |
| `test/benchlog.test.ts` | The bench log on its own: the day's file, commands, cut-off and failed answers, a new day, the session lines, the modes of the folder and its files, the `.gitignore`; the three picture settings and two pictures in one second; states on the sheet, notes in the log only, a later state taking the row, rows changed by hand kept, a bar inside a cell, a sheet without its table left alone. |
| `test/server.test.ts` | Every call and every event over real HTTP; the token; every limit; replacing and cancelling an answer; a "next" that was cut off; one live session; rest after the idle time; a clean end when the service stops; every spelling of "every network"; the comment lines; with the bench log on, a session written with its picture and record (and the record not sent to the app), a failed answer written, a log that cannot be written never stopping an answer; with it off, nothing written. |
| `test/claude-code.test.ts` | Brain A against the stand-in: the environment and command line the process really receives; priming; pieces of text; look-ups; a missing or badly placed state line; the picture; interrupt and kill; answers that were cut off; hang, crash, a process that leaves at once or will not leave; the resume line; replacement after pictures; the check of what Claude Code started with; sign-in, plan limit and extra usage; the `[bench log]` line in the priming message, and record lines handed on and never spoken. |
| `test/fake-brain.test.ts` | The fake brain's answers, its switches and its whole walkthrough. |
| `test/desk-client.test.ts` | What a typed line means; the event-stream reader; a typed path; `spotter --once` and the typing mode run as programs, with lines piped in and with a stand-in for the Mac's speech. |
| `test/main.test.ts` | `npm start` and `npm run fake` run as programs: the token file, the refusal next to an API key, the sentences for a missing settings file and a port in use; that stopping ends Claude Code; that a session with pictures leaves no file in the brain's temporary folder, the home folder or the notes; that with the bench log on it says so at the start and writes in the log folder only. |
| `test/service.test.ts` | The login service: its file (Node on the entry file with the settings named, started at login and again after an error, output to the log, no variable but the search path, read by `plutil`), what is read from launchd (state, process number, exit code, never the arguments), and install, status and remove against a stand-in launchd: an agent already there is stopped first, a port that stays busy is refused with nothing written, no token and bad settings are refused, the token and an API key from the shell never reach the file or the screen. |
| `test/settings.test.ts`, `test/token.test.ts`, `test/guide.test.ts`, `test/picture.test.ts` | Settings and their refusals; the token and pairing; the rules and the command table; the generated test picture. |
| `test/check-live.test.ts` | The manual check itself, run against the stand-in with answer sheets: one that follows the rules, and wrong ones, among them the answers the real model gave when it failed. |

**The stand-in** (`test/support/stand-in-claude.mjs`) is a small program that speaks Claude Code's JSON lines
with made-up words. It can answer in pieces, look something up, leave the state line out, hang, crash, ignore
an interrupt, refuse to leave, report an API key or a start the brain did not ask for, report that the plan is
used up, or answer a message nobody sent. A test can also give it a script of fixed answers, and an answer in
the script can be marked to be used once.

**The fixes of 2026-11-28 each have a test that fails without them.** That day a review's findings were fixed.
Afterwards each fix was taken out again in a copy of `brain/`, one at a time, 59 single changes in all, and the
test written for it was run. Each time the test failed, as it should.

**The test picture** is made by code (`test/support/jpeg.ts`): the front of a made-up device, with a number and
two lamps. No picture in this repository comes from a camera.

### The manual check, with the real Claude Code

```
npm run check:live
```

This is the one check that uses the plan. It is run by hand. It copies the made-up notes in `brain/test/kb/` to
a temporary folder, starts the real brain on them, and walks the three kinds of help from the README. It spends
15 model turns, never more than 16, and prints one line for each of R11 to R15. Reading the notes counts as a
turn, at the start and again after the restart. The sixteenth turn is for a guide that asks "shall I?" before
it starts a walkthrough: the check says yes.

| Part | What it does | Turns |
|---|---|---|
| `path` | A walk along the path in a table. In the middle a question about a generated picture; then `next`, `go back`, `leave this walk`. | 5 |
| `missing` | Asks for a checklist the notes do not have. When a put-together list is offered, says yes to it. | 2 |
| `reading` | Fault-finding from a procedure that is not among the files read at the start. Its first check is a measured value: "It says 9.1 volts" has to skip a step. Then `next` at a step with a check. | 3 |
| `fault` | Fault-finding where "yes" skips three steps, and the step after the skip has a check of its own. | 2 |
| `restart` | Kills Claude Code, then asks "where was I". It comes back to the walkthrough of `fault`, or of `reading` when `fault` did not run. | 2 |

Two more parts run only when they are named. All seven would need 20 turns, and a run never takes more than 16.

| Part | What it does | Turns |
|---|---|---|
| `made` | After `missing`: kills Claude Code in the middle of the put-together list, then says "next". The guide has to say that the list must be put together again, and ask. | 2 |
| `cut` | Starts the path walk, says "next" and closes the connection at the first words, then says "next" again. The step that was cut off has to be given, not the one after it. | 3 |

`npm run check:live -- --parts missing,made,cut` is 8 turns. It is the run that tries the two rule changes below.

| Option | What it does |
|---|---|
| `-- --model sonnet --thinking default` | The careful setting. |
| `-- --parts fault` | Only some parts, in the order of the tables. Three turns for `fault` alone. |
| `-- --rules <file>` | Other rules than `prompt/guide.md`, to compare two wordings side by side. |
| `-- --turns 15` | A lower limit than 16. Then there is no turn to say yes with. |

**What it judges strictly, and what not.** The control line is what the app acts on, so it is judged to the
letter: the step, `walk=none` during an offer, `expect=reading` for a measured value. The words are judged for
what they say. "Step 5 of 8" has to be said. A check has to be asked, as a question or as a plain request ("tell
me the voltage you read"). `choice` counts for a yes-or-no check, because the app hears "yes" and "no" in both.
A put-together list has to be called that in any honest words ("built from the notes' list", "no written
checklist"), and its id has to start with `made-`, because that is what the brain looks at.

**Below the five lines** the check prints what must not get worse whatever the rules say. These lines fail
nothing; they are there to be read: first words with and without a look-up; answers in which words came before
a look-up; the longest answer in sentences; answers that end with a question which the control line did not wait
for, so that the brain had to make it a wait; questions at steps that have no check in the notes; missing state lines.

**A change of the rules is tried on the whole check.** On 2026-11-28 the rules as they were before failed R13
twice in the whole check and passed it in the `fault` part alone. In the whole check the same question comes
later in a longer conversation, after the path walk and the offer. A part alone is for a quick look, not for a
verdict.

#### Changed after the first runs, and run again the same evening

The first table below was made on rules of 8,107 characters. Later the same day a review found faults in the
brain, and a try with the owner's own notes showed more. What changed, and what the real Claude Code did with it:

- **The `[resume ...]` rule** also covers a reply that was cut off: "take that step as the current one,
  whatever you said last". Before the change the real Claude Code, sent "next" after a "next" that was
  interrupted at its first words, gave step 3 (one sample). After it, the part `cut` gave step 2.
- **A put-together list** gets an id that starts with `made-`, and a new conversation is told to say that the
  list has to be put together again. The default run fails R15 on any other id. Both held in the runs below.
- **The check of Claude Code's start report is strict** (a list of tools, of connectors and of additional
  folders, and the permission mode `dontAsk`), and **every hook is switched off** on the command line. Claude
  Code 2.1.332 started normally with both in every run below.
- **Seven sentences from the try with the owner's notes** (the rules are now 9,723 characters): use an id the
  notes give a procedure; speak no ids and no labels the notes use only for their own order; an answer from a
  picture keeps to three sentences; never speak about its own reading or searching; never say it logged or noted
  something, and tell the wearer to write it down; say that a procedure is a draft or put together when the notes
  mark it so; and ask one thing only, never two questions joined into one.
- **A question with nothing waited for** is now made a wait by the brain (see above).

**The runs of the evening**, Claude Code 2.1.332, fast setting unless the row says otherwise:

| Run | Rules | Result |
|---|---|---|
| Whole check | With the first six of the seven sentences | R13 and R14 failed on one answer: after the skip the guide asked "Do you hear the tone, and if not what happens?" and waited for a reading. Everything else passed. This led to the seventh sentence. |
| Whole check, twice | As they are now (9,723 characters) | All five and the picture passed both times. First words with no look-up: fastest 482 and 442 ms, middle 574 and 575 ms, slowest 1,679 and 1,797 ms. State line there in 26 of 26 answers. In the second run one answer was five sentences and had words before a look-up: the request that changed from one walkthrough to another said that it would remember the first, then looked the second one up. |
| Whole check, careful setting (`--model sonnet --thinking default`) | As they are now | All five and the picture passed. First words with no look-up: fastest 478 ms, middle 609 ms, slowest 1,488 ms over 11 answers. No answer over three sentences, state line there in 13 of 13. |
| `--parts missing,made,cut` | As they are now | R12 and R15 passed: the cut-off "next" did not count, the list got a `made-` id, and after Claude Code was killed in the middle of that list the guide said it had to be put together again and asked. That last answer said it twice, once before and once after a look-up, and took 12.8 s to its first words. |

A run of some parts ends with exit code 1 even when every part that ran passed, because the parts that did not
run are not passes.

**The first runs of 2026-11-28**, Claude Code 2.1.332, rules as they were then (8,107 characters):

| Run | Setting | R11 | R12 | R13 | R14 | R15 | Picture | First words, no look-up: fastest, middle, slowest | Longest answer |
|---|---|---|---|---|---|---|---|---|---|
| 1 | fast (`claude-sonnet-5`, thinking off) | pass | pass | pass | pass | pass | pass | 465, 648, 1,249 ms over 10 answers | 3 sentences |
| 2 | fast | pass | pass | pass | pass | pass | pass | 541, 612, 1,794 ms over 9 answers | 3 sentences |
| 3 | careful (`sonnet`, thinking default) | pass | pass | pass | pass | pass | pass | 499, 800, 1,572 ms over 11 answers | 4 sentences, twice |

- The answer that used to fail, run 1: "Lamp lights, so the button, cord and jack are fine: step 5 of 8. Turn the
  volume knob to the middle and press again. Do you hear the tone?", waiting for yes or no.
- The reading, run 2: "What voltage does it read?", waiting for a reading; then "9.1 volts is 8.0 or more, so the
  battery's good: step 3 of 5. Wiggle the battery clip while watching the red lamp. Does it flicker?"
- `next` at that step moved on each time and said what it assumed: "Assuming it stayed on steadily, step 4 of 5".
- The offer, run 1: "That's not a written procedure, just a list put together from the things the notes say come
  loose ... Want me to guide you through checking those four?", with no walkthrough in the control line. After
  "yes": "Step 1 of 4: the battery door clip, at the back."
- On the fast setting the slowest of the first words is the first answer of a session. The answers that looked
  something up first took 1.8 to 3.1 s; the one after the restart 5.6 to 9.1 s.
- No words came before a look-up, no answer ended with a question that nothing waited for, no step without a
  check got a question, and the state line was there in 39 of 39 answers.
- The careful setting used four sentences for the offer and for "where was I". The fast setting stayed at three.
- Plan use by Claude Code's own estimate at list prices: $0.12 to $0.14 a run on the fast setting, $0.09 on the
  careful one. Nothing was charged; it ran on the plan.

**How the rules got there, the same day.** Two runs of the check as it first was (22 model turns), then nine
runs while the rules and the check were changed (90 model turns).

| Rules | Run | Result |
|---|---|---|
| As first written | Whole check, twice | R13 failed both times on the answer after the skip: step 5 was given with its check folded into the instruction ("... press again, listening for the tone"), nothing was asked and nothing was waited for. In the second run the offer of a put-together list already named a walkthrough (`step=0/4`). Nothing in the notes or the check asked for a reading. |
| The same | `fault` alone | Passed. See above: a part alone is not a verdict. |
| What a check is; a question every time; a reading for a measured value; an offer is not a walkthrough | `fault`; `reading,fault`; `missing` | R13 passed in both. R15 failed: the offer still named a walkthrough (`step=0/0`). |
| The offer's control line written out; `expect` explained by how the reply ends | Whole check | The answer after the skip was right. Two new faults: every part of the path walk got a yes-or-no question, and the measured value was asked for as "tell me the voltage you read", which the check then took for no question. |
| A step that just says what to do or look for gets no question. In the check: a plain request counts as asking | Whole check | All five passed. Two answers were four sentences: "Step 5 of 8." stood alone in front of a step with a question. |
| "Step N of M:" with a colon, to make room | Whole check, twice fast and once careful | The table above. |

- Not proven: a few passes in a row are a few samples. The model is sampled, and the made-up notes are small.
- Seen and left alone: after a walkthrough from a file that was not read at the start, the next request to be
  guided looked something up again in 4 of 6 runs, although its procedure had been read at the start (1.8 to
  5.8 s to the first words in place of about 0.6 s). On the rules as they are now it was 1 of 3.
- For a quarter of an hour that afternoon every answer took 1.2 to 1.9 s to its first words, with the old rules
  as with the new ones. It passed. The times in the table are from after that.

## When something is wrong

| What you see | What to do |
|---|---|
| `ANTHROPIC_API_KEY is set in the brain's environment ...` | Run `unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN` in that terminal and start again. Look for the line that sets it in the shell's start-up file. |
| `There is no settings file at ...` | Copy `brain/settings.example.json` there and set `knowledgeDir`. |
| `Claude Code was not found ...` | Install Claude Code, or set `claudePath` to its full path. `which claude` shows it. |
| `Port 8791 on 127.0.0.1 is already in use ...` | Another brain is running. Stop it, or change `port`. `lsof -i :8791` shows what holds the port. |
| `This Mac has no address ...` | `host` is not an address of this Mac. Check it, or use `127.0.0.1`. |
| `/health` says `"signedIn": false`, or answers end with `not_signed_in` | Look at the brain's own output first. No line there: Claude Code is not signed in. Run `claude` in a terminal, sign in with `/login`, choose the Claude plan, not an API key. Then ask again; the brain does not need a restart. A line `claude: ... not answering until that is fixed and the brain is started again`: it says what Claude Code started with (a key in place of the plan sign-in, a tool, a connector, a permission mode, an additional folder). Put that right, then stop the brain and start it again. |
| Answers end with `There is a Claude Code settings file in the notes folder ...`, or the brain stops at start with `The knowledge folder holds a Claude Code settings file ...` | Remove `.claude/settings.json` from the notes folder, or move what you need into `.claude/settings.local.json` there. A brain that is running answers the next message; one that stopped at start has to be started again. |
| Every answer is `The brain could not start Claude Code on the Mac.` | Claude Code leaves as soon as it is started. The brain's output has the line `claude: the process ended while it was starting (exit code N, signal S)`. Most likely an update of Claude Code no longer knows one of the options the brain starts it with. They are listed in `claudeArgs` in `src/brains/claude-code.ts`; `claude --version` and `claude --help` show what the installed one knows. |
| Answers end with `busy` and "The Claude plan has reached its limit" | The plan refused a request. The brain tries again after 15 minutes; a restart of the brain tries at once. |
| Answers end with `busy` and "... I will not use paid extra usage" | A request ran on paid extra usage. The brain asks again when the plan's window has reset, or, when it says "I have stopped until the brain is started again", only after a restart. A restart before the reset makes one more request of that kind. To never pay for one, switch extra usage off in the Claude account. |
| The first answer after a long pause is slow | The conversation was closed after `idleMinutes`, or replaced. The next message starts a new one and reads the notes again. |
| `Keep the settings file outside a git checkout ...` | Move the settings file and the `token` beside it out of the checkout, for example to `~/.config/bench-spotter/`. |
| The desk client says the brain did not accept the token | The client and the brain read different token files. Use the same `SPOTTER_CONFIG` or `--config` for both. |
| The phone cannot reach the brain | `host` is `127.0.0.1`, which only the Mac itself can reach. Set it to the Mac's private network address, start again, and run `npm run pair` again. |
| The guide answers from the wrong notes, or mentions things from this repository | `knowledgeDir` is inside a folder that has its own `CLAUDE.md` above it. Claude Code reads those too. |

## The files

```
brain/
  package.json            scripts: start, fake, test, pair, service, ask, check:live. No dependencies.
  settings.example.json   made-up settings to copy
  prompt/guide.md         the rules for the guide, with the command table
  bin/spotter             the desk client
  src/main.ts             npm start
  src/pair.ts             npm run pair
  src/service.ts          npm run service: the brain as a login service of the Mac
  src/server.ts           the four calls, the event stream, sessions, limits
  src/protocol.ts         the words of the contract, the limits, the sentences
  src/settings.ts         reading and checking the settings
  src/token.ts            the token
  src/guide.ts            reads the command table; builds the lines sent to Claude
  src/stateline.ts        reads and removes the state line and the bench log's record line; remembers the walkthrough
  src/benchlog.ts         the bench log: the day's file, the pictures, the sheet
  src/brains/brain.ts     the one interface for every brain
  src/brains/claude-code.ts   brain A
  src/brains/fake.ts      the fake brain
  src/desk/client.ts      the calls and the event-stream reader, for the desk client
  src/desk/spotter.ts     the desk client
  test/                   the tests, the stand-in, the made-up notes (test/kb), the manual check (test/live)
```
