// The desk client: talk to the brain from a terminal, with no phone and no glasses.
//
//   npm run ask                            type what you would say
//   npm run ask -- --say                   and hear the answers through the Mac's speaker
//   bin/spotter --once "question" [--image file]      one question; the events are printed as JSON lines

import { spawn } from 'node:child_process';
import type { ChildProcess } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { parseArgs } from 'node:util';
import { COMMANDS, DETAILS, KINDS, LIMITS, NO_WALK } from '../protocol.ts';
import type { Command, Detail, Kind, Meta, WalkPlace } from '../protocol.ts';
import { brainUrl, loadSettings, settingsPath, tokenPath } from '../settings.ts';
import { readToken } from '../token.ts';
import { BrainClient, Refused } from './client.ts';
import type { AskRequest, ServerEvent } from './client.ts';

/** What the wearer may say for each command. Typed in the desk client, these do the same. */
export const WORDS: Record<Command, readonly string[]> = {
  next: ['next', 'next step', 'done', 'okay', 'ok'],
  back: ['go back', 'back'],
  where: ['where was i', 'where am i'],
  more: ['tell me more', 'more'],
  look: ['look'],
  leave: ['leave this walk', 'leave the walk'],
};
const AGAIN = ['say that again', 'again', 'repeat that'];
const GOODBYE = ['goodbye', 'end session'];

/** Commands that only mean something inside a walkthrough. Outside one the words go as a plain question. */
const WALK_ONLY: readonly Command[] = ['next', 'back', 'where', 'leave'];

export type Classified =
  | { what: 'again' }
  | { what: 'goodbye' }
  | { what: 'ask'; kind: Kind; command?: Command; text: string };

function normalise(line: string): string {
  return line.toLowerCase().replace(/[.,!?;:]/g, ' ').replace(/\s+/g, ' ').trim();
}

/**
 * Decides what a typed line is, the way the app decides what a spoken one is.
 * `inWalk` is null when it is not known (the one-question form): the walkthrough words then count as commands.
 */
export function classify(line: string, meta: Meta, inWalk: boolean | null = meta.walk !== 'none'): Classified {
  const words = normalise(line);
  if (AGAIN.includes(words)) return { what: 'again' };
  if (GOODBYE.includes(words)) return { what: 'goodbye' };
  for (const command of COMMANDS) {
    if (!WORDS[command].includes(words)) continue;
    if (WALK_ONLY.includes(command) && inWalk === false) break;
    return { what: 'ask', kind: 'command', command, text: line.trim() };
  }
  return { what: 'ask', kind: meta.expect !== 'none' ? 'reply' : 'question', text: line.trim() };
}

/** The prompt shows the walkthrough, the step, and what the guide is waiting for. */
export function promptFor(meta: Meta): string {
  const waiting = { none: '', yesno: 'yes or no?', reading: 'a reading?', choice: 'which one?' }[meta.expect];
  const walk = meta.walk === 'none' ? '' : `${meta.walk} ${meta.step}/${meta.total}`;
  const inside = [walk, waiting].filter(Boolean).join(', ');
  return inside ? `[${inside}] > ` : '> ';
}

/**
 * A path as a Mac terminal writes it when a file is dragged in or the name is completed: in one pair of
 * quotes, or with a backslash in front of each space, or starting with "~/".
 */
export function typedPath(text: string, home: string = process.env.HOME || homedir()): string {
  let path = text.trim();
  const quoted = /^(['"])(.*)\1$/.exec(path);
  if (quoted) path = quoted[2];
  else path = path.replace(/\\(.)/g, '$1');
  if (path === '~') return home;
  return path.startsWith('~/') ? join(home, path.slice(2)) : path;
}

/** Reads a picture file for sending. Only JPEG, at most 4 MB. Throws a clear sentence. */
export function readPicture(file: string): string {
  let bytes: Buffer;
  try {
    bytes = readFileSync(file);
  } catch {
    throw new Error(`The picture could not be read: ${file}`);
  }
  if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8 || bytes[2] !== 0xff) {
    throw new Error('The picture has to be a JPEG file.');
  }
  if (bytes.length > LIMITS.imageBytes) throw new Error('The picture is larger than four megabytes.');
  return bytes.toString('base64');
}

const HELP = `Bench Spotter desk client

  spotter                         type what you would say; the answer is printed as it arrives
  spotter --say                   and spoken with the Mac's "say"
  spotter --once "question" [--image file.jpg] [--command next] [--kind reply] [--detail long]
                                  one message; the events are printed as JSON lines
  --url <address>                 the brain's address (default: from the settings)
  --session <id>                  use this session id; with --once the session is then left running
  --end                           with --once and --session: end the session afterwards
  --config <file>                 the settings file (default: SPOTTER_CONFIG or ~/.config/bench-spotter/brain.json)

While typing:
  /look <file.jpg>                attach a picture to the next line
  next, done, okay                the next step            go back        the step before
  where was i                     the current step again   tell me more   the longer answer
  look                            what the guide sees      leave this walk
  say that again                  repeats the last answer here; nothing is sent
  goodbye, /quit, Ctrl-D          end the session          Ctrl-C         stop the answer`;

interface Options {
  url?: string;
  session?: string;
  say: boolean;
  once?: string;
  image?: string;
  command?: string;
  kind?: string;
  detail?: string;
  config?: string;
  end: boolean;
}

function connect(options: Options): BrainClient {
  const file = options.config ?? settingsPath();
  const token = readToken(tokenPath(file));
  if (!token) throw new Error(`There is no token file beside ${file}. Start the brain once (npm start) to make it.`);
  // Only the address is needed here, so the lighter checks will do.
  const url = options.url ?? brainUrl(loadSettings({ file, overrides: { brain: 'fake' } }));
  return new BrainClient(url, token);
}

function explain(error: unknown): string {
  if (error instanceof Refused) return error.say;
  const cause = (error as { cause?: { code?: string; errors?: Array<{ code?: string }> } })?.cause;
  const codes = [cause?.code, ...(cause?.errors ?? []).map((inner) => inner.code)];
  if (codes.includes('ECONNREFUSED')) return 'The brain is not running at that address. Start it with "npm start".';
  if ((error as Error)?.message === 'fetch failed') return 'The brain could not be reached at that address.';
  return (error as Error)?.message ?? 'Something went wrong.';
}

/** The one-question form, for scripts. Prints each event as one JSON line. Returns the exit code. */
async function once(options: Options, print: (line: string) => void): Promise<number> {
  const client = connect(options);
  const session = options.session ?? randomUUID();
  const text = options.once ?? '';

  let kind: Kind;
  let command: Command | undefined;
  if (options.command !== undefined) {
    if (!(COMMANDS as readonly string[]).includes(options.command)) throw new Error(`--command must be one of: ${COMMANDS.join(', ')}.`);
    kind = 'command';
    command = options.command as Command;
  } else {
    const found = classify(text, NO_WALK, null);
    kind = found.what === 'ask' ? found.kind : 'question';
    command = found.what === 'ask' ? found.command : undefined;
  }
  if (options.kind !== undefined) {
    if (!(KINDS as readonly string[]).includes(options.kind)) throw new Error(`--kind must be one of: ${KINDS.join(', ')}.`);
    kind = options.kind as Kind;
    if (kind !== 'command') command = undefined;
  }
  if (options.detail !== undefined && !(DETAILS as readonly string[]).includes(options.detail)) {
    throw new Error(`--detail must be one of: ${DETAILS.join(', ')}.`);
  }
  const request: AskRequest = { session, text, kind, command, detail: (options.detail as Detail | undefined) ?? 'short' };
  if (options.image) request.image = readPicture(options.image);

  let code = 1;
  try {
    await client.start(session);
    for await (const event of client.ask(request)) {
      print(JSON.stringify(event));
      if (event.event === 'done') code = 0;
    }
  } catch (error) {
    if (!(error instanceof Refused)) throw error;
    print(JSON.stringify({ event: 'error', data: { code: error.code, say: error.say }, status: error.status }));
  } finally {
    if (!options.session || options.end) await client.end(session).catch(() => {});
  }
  return code;
}

/** Speaks sentences one after another with the Mac's "say". A new answer or Ctrl-C stops it. */
class Speaker {
  private waiting: string[] = [];
  private pending = '';
  private current: ChildProcess | null = null;

  add(text: string): void {
    this.pending += text;
    const parts = this.pending.split(/(?<=[.!?])\s+/);
    this.pending = parts.pop() ?? '';
    this.waiting.push(...parts.filter((part) => part.trim()));
    this.next();
  }

  flush(): void {
    if (this.pending.trim()) this.waiting.push(this.pending);
    this.pending = '';
    this.next();
  }

  stop(): void {
    this.waiting = [];
    this.pending = '';
    this.current?.kill();
    this.current = null;
  }

  private next(): void {
    if (this.current || !this.waiting.length) return;
    const sentence = this.waiting.shift() as string;
    const child = spawn('say', [], { stdio: ['pipe', 'ignore', 'ignore'] });
    this.current = child;
    const after = () => {
      if (this.current === child) this.current = null;
      this.next();
    };
    child.on('error', after);
    child.on('close', after);
    child.stdin?.on('error', () => {});
    child.stdin?.end(sentence);
  }
}

async function interactive(options: Options): Promise<number> {
  const client = connect(options);
  const session = options.session ?? randomUUID();
  const speaker = options.say ? new Speaker() : null;
  let meta: Meta = NO_WALK;
  let lastAnswer = '';
  let picture: string | undefined;
  let answering: AbortController | null = null;

  const place = (): WalkPlace | undefined => (meta.walk === 'none' ? undefined : { walk: meta.walk, step: meta.step, total: meta.total });

  try {
    const started = await client.start(session, place());
    console.log(`The brain is ready (${started.brain}, ${started.model}). Type what you would say. /help shows the words.`);
  } catch (error) {
    console.error(explain(error));
    return 1;
  }

  const rl = createInterface({ input: process.stdin, output: process.stdout });
  rl.on('SIGINT', () => {
    if (answering) {
      answering.abort();
      speaker?.stop();
    } else {
      rl.close();
    }
  });

  const send = async (request: AskRequest) => {
    answering = new AbortController();
    speaker?.stop();
    let answer = '';
    try {
      for await (const event of client.ask(request, answering.signal)) {
        switch (event.event) {
          case 'meta':
            meta = event.data;
            break;
          case 'working':
            process.stdout.write('  (looking it up)\n');
            break;
          case 'text':
            if (!answer) process.stdout.write('  ');
            answer += event.data.text;
            process.stdout.write(event.data.text.replace(/\n/g, '\n  '));
            speaker?.add(event.data.text);
            break;
          case 'done':
            if (answer) process.stdout.write('\n');
            if (event.data.interrupted) process.stdout.write('  (stopped)\n');
            else if (event.data.firstTextMs !== null) process.stdout.write(`  (first words after ${event.data.firstTextMs} ms)\n`);
            speaker?.flush();
            break;
          case 'error':
            if (answer) process.stdout.write('\n');
            process.stdout.write(`  ${event.data.say} (${event.data.code})\n`);
            speaker?.add(`${event.data.say} `);
            speaker?.flush();
            break;
        }
      }
    } catch (error) {
      if (answer) process.stdout.write('\n');
      if (answering.signal.aborted) process.stdout.write('  (stopped)\n');
      else process.stdout.write(`  ${explain(error)}\n`);
    } finally {
      answering = null;
      if (answer) lastAnswer = answer;
    }
  };

  // When the lines come from a file or a pipe, the input can end while an answer is still arriving.
  let inputEnded = false;
  rl.on('close', () => {
    inputEnded = true;
  });
  const prompt = () => {
    if (inputEnded) return;
    rl.setPrompt(promptFor(meta));
    rl.prompt();
  };

  prompt();
  for await (const raw of rl) {
    const line = raw.trim();
    if (line === '/quit' || line === '/end') break;
    if (line === '/help') {
      console.log(HELP);
    } else if (line.startsWith('/look')) {
      const file = line.slice('/look'.length).trim();
      try {
        if (!file) throw new Error('Name a picture file: /look <file.jpg>');
        picture = readPicture(typedPath(file));
        console.log('  The picture goes with your next line.');
      } catch (error) {
        console.log(`  ${(error as Error).message}`);
      }
    } else if (line.startsWith('/')) {
      console.log('  Unknown. /help shows the words.');
    } else if (line) {
      const found = classify(line, meta);
      if (found.what === 'goodbye') break;
      if (found.what === 'again') {
        console.log(lastAnswer ? `  ${lastAnswer.replace(/\n/g, '\n  ')}` : '  There is no answer to repeat yet.');
        if (lastAnswer) {
          speaker?.stop();
          speaker?.add(`${lastAnswer} `);
          speaker?.flush();
        }
      } else {
        const request: AskRequest = { session, text: found.text, kind: found.kind, command: found.command, detail: 'short', resume: place() };
        if (picture) request.image = picture;
        picture = undefined;
        await send(request);
      }
    }
    prompt();
  }

  speaker?.stop();
  await client.end(session).catch(() => {});
  console.log('The session is ended.');
  return 0;
}

export async function main(argv: string[] = process.argv.slice(2)): Promise<number> {
  let options: Options;
  try {
    const { values } = parseArgs({
      args: argv,
      options: {
        url: { type: 'string' },
        session: { type: 'string' },
        say: { type: 'boolean', default: false },
        once: { type: 'string' },
        image: { type: 'string' },
        command: { type: 'string' },
        kind: { type: 'string' },
        detail: { type: 'string' },
        config: { type: 'string' },
        end: { type: 'boolean', default: false },
        help: { type: 'boolean', short: 'h', default: false },
      },
    });
    if (values.help) {
      console.log(HELP);
      return 0;
    }
    options = values as Options;
  } catch (error) {
    console.error(`${(error as Error).message}\n\n${HELP}`);
    return 2;
  }
  try {
    if (options.once !== undefined || options.command !== undefined) return await once(options, (line) => console.log(line));
    if (options.image) throw new Error('--image goes with --once. While typing, use /look <file.jpg>.');
    return await interactive(options);
  } catch (error) {
    console.error(explain(error));
    return 1;
  }
}
