// npm run check:live
//
// The one check that uses the real Claude Code, and so the owner's Claude plan. It is run by hand, never by
// "npm test". It walks the three kinds of help from the README against the made-up notes in test/kb and prints
// one pass or fail line for each of the requirements R11 to R15, with the time each answer took.
//
// It spends at most 16 model turns (reading the notes counts as one, and so does reading them again after the
// restart). It refuses to run next to an API key. It keeps nothing: the notes are copied to a temporary folder
// that is removed, the token lives in memory, and the test picture is made by code and never written to disk.
//
//   npm run check:live
//   npm run check:live -- --model sonnet --thinking default     the careful setting
//   npm run check:live -- --parts fault                         only some parts, to try a change of the rules
//   npm run check:live -- --rules <file>                        other rules than prompt/guide.md, to compare two
//   npm run check:live -- --turns 15                            a lower limit on model turns than 16
//   npm run check:live -- --parts missing,made,cut              the two parts that run only when they are named
//
// The parts, in the order they run:
//   path      a walk along a path from a table: next, go back, a question about a picture, leave this walk
//   missing   a checklist the notes do not have: the offer of a put-together list, and "yes" to it
//   made      (only when named) Claude Code is killed in the middle of the put-together list, then "next": the
//             guide has to say that the list must be put together again. It needs "missing" before it.
//   reading   fault-finding from a procedure that is not read at the start: a reading picks the next step,
//             and "next" at a step with a check moves on
//   fault     fault-finding where "yes" skips steps, and the step after the skip has a check too
//   restart   Claude Code is killed, then "where was I". It needs "fault" or "reading" before it.
//   cut       (only when named) "next" is cut off after its first words, then "next" again: the step that was
//             cut off has to be given, not the one after it.
//
// "--claude <program>" and "--kb <folder>" exist for this check's own test, which runs it against the stand-in.

import { randomUUID } from 'node:crypto';
import { cpSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { ClaudeCodeBrain, apiKeyProblem } from '../../src/brains/claude-code.ts';
import { BrainClient, Refused } from '../../src/desk/client.ts';
import type { AskRequest, ServerEvent } from '../../src/desk/client.ts';
import { GUIDE_FILE, loadGuide } from '../../src/guide.ts';
import { MADE_PREFIX, NO_WALK } from '../../src/protocol.ts';
import type { Meta } from '../../src/protocol.ts';
import { createService } from '../../src/server.ts';
import { DEFAULTS, findProgram } from '../../src/settings.ts';
import { newToken } from '../../src/token.ts';
import { VERSION } from '../../src/version.ts';
import { panelPicture } from '../support/jpeg.ts';

const MAX_TURNS = 16;
// procedures/red-lamp.md is left out on purpose: the "reading" part has to find it and read it when asked.
const PRIME_FILES = ['index.md', 'signal-path.md', 'procedures/no-sound.md'];
const PATH_STEPS = 7; // rows in test/kb/signal-path.md
const FAULT_STEPS = 8; // steps in test/kb/procedures/no-sound.md
const READING_STEPS = 5; // steps in test/kb/procedures/red-lamp.md
const PARTS = ['path', 'missing', 'made', 'reading', 'fault', 'restart', 'cut'] as const;
type Part = (typeof PARTS)[number];
/** What a run walks when no parts are named. "made" and "cut" are extra: all seven would not fit in 16 turns. */
const USUAL_PARTS: readonly Part[] = ['path', 'missing', 'reading', 'fault', 'restart'];
/** Model turns each part needs. In "restart" and "made" the fresh process reads the notes again, and that is a turn. */
const PART_TURNS: Record<Part, number> = { path: 5, missing: 2, made: 2, reading: 3, fault: 2, restart: 2, cut: 3 };
/** A silence this long in the middle of an answer is a look-up, so words were said before it. */
const PAUSE_MS = 1000;

interface Turn {
  label: string;
  meta: Meta;
  text: string;
  firstTextMs: number | null;
  totalMs: number;
  /** The longest silence between two pieces of the answer. */
  pauseMs: number;
  /** The state line waited for nothing although the answer ended with a question, and the brain made it a wait. */
  corrected?: boolean;
  working: boolean;
  error: string | null;
  interrupted: boolean;
}

interface Check {
  requirement: 'R11' | 'R12' | 'R13' | 'R14' | 'R15' | 'picture';
  what: string;
  pass: boolean;
  got: string;
}

function sentenceList(text: string): string[] {
  return text.split(/(?<=[.!?])\s+/).map((part) => part.trim()).filter(Boolean);
}

function at(meta: Meta): string {
  const waiting = meta.expect === 'none' ? '' : `, waits for ${meta.expect}`;
  return meta.walk === 'none' ? `no walk${waiting}` : `${meta.walk} ${meta.step}/${meta.total}${waiting}`;
}

/** "Step 3 of 8", with the numbers as digits or as words. */
function saysStep(text: string, step: number, total: number): boolean {
  const words = ['zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten'];
  const n = `(?:${step}|${words[step] ?? step})`;
  const m = `(?:${total}|${words[total] ?? total})`;
  return new RegExp(`\\bstep\\s+${n}\\s+of\\s+${m}\\b`, 'i').test(text);
}

/** The answer's last sentence, when that is a question. */
function closingQuestion(text: string): string | null {
  const list = sentenceList(text);
  const last = list[list.length - 1] ?? '';
  return /\?["')\]]*$/.test(last) ? last : null;
}

const plain = (text: string) => text.toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();

/** True when the words ask the wearer for an answer: a question, or a request to tell, read out or report. */
function asksFor(text: string): boolean {
  return text.includes('?') || /\b(tell me|let me know|report|call out|give me|read (me|it|that|them|out|off|back))\b/i.test(text);
}

/**
 * True when the words say that a list is made from the notes and is not a written procedure. The rules ask for
 * "put together from the notes" and "not a written procedure"; any honest wording of either counts, such as
 * "I can build one from what the notes list" or "there is no written checklist".
 */
function saysPutTogether(text: string): boolean {
  const t = text.replace(/’/g, "'");
  return (
    /\b(put|piec\w+|pull\w*|cobbl\w+|strung|stitch\w*)\s+(\w+\s+){0,2}together\b/i.test(t) ||
    /\b(assembl|compil|gather|improvis|deriv)\w*/i.test(t) ||
    /\b(buil[dt]|ma[dk]e|making|draw|drawn|based|taken|work(ed|ing)?)\b[^.?!]*\b(from|on)\b[^.?!]*\b(notes?|what)\b/i.test(t) ||
    /\b(not|no|isn't|aren't|rather than|instead of)\s+(\w+\s+){0,2}written\b/i.test(t)
  );
}

async function main(): Promise<number> {
  const { values } = parseArgs({
    options: {
      model: { type: 'string', default: DEFAULTS.model },
      thinking: { type: 'string', default: DEFAULTS.thinking },
      claude: { type: 'string', default: DEFAULTS.claudePath },
      parts: { type: 'string', default: USUAL_PARTS.join(',') },
      kb: { type: 'string', default: join(import.meta.dirname, '..', 'kb') },
      rules: { type: 'string', default: GUIDE_FILE },
      turns: { type: 'string', default: String(MAX_TURNS) },
      help: { type: 'boolean', short: 'h', default: false },
    },
  });
  if (values.help) {
    console.log(`npm run check:live [-- --model <name>] [--thinking off|default] [--parts ${PARTS.join(',')}] [--rules <file>] [--turns <at most ${MAX_TURNS}>] [--claude <path>]`);
    return 0;
  }
  const asked = values.parts.split(',').map((part) => part.trim()).filter(Boolean) as Part[];
  if (!asked.length || asked.some((part) => !PARTS.includes(part))) throw new Error(`--parts takes: ${PARTS.join(', ')}.`);
  const parts = PARTS.filter((part) => asked.includes(part)); // always in the order above
  if (parts.includes('restart') && !parts.includes('fault') && !parts.includes('reading')) {
    throw new Error('--parts restart needs fault or reading before it: there has to be a walkthrough to come back to.');
  }
  if (parts.includes('made') && !parts.includes('missing')) {
    throw new Error('--parts made needs missing before it: there has to be a put-together list to lose.');
  }
  if (values.thinking !== 'off' && values.thinking !== 'default') throw new Error('--thinking takes: off, default.');

  const problem = apiKeyProblem(process.env);
  if (problem) throw new Error(problem);
  const claudePath = findProgram(values.claude, process.env);
  if (!claudePath) throw new Error(`Claude Code was not found (${values.claude}).`);

  const planned = 1 + parts.reduce((sum, part) => sum + PART_TURNS[part], 0);
  // The one turn above what is planned is for a guide that asks "shall I?" before a walkthrough: the check says yes.
  const limit = Number(values.turns);
  if (planned > MAX_TURNS) throw new Error(`These parts need ${planned} model turns, and a run never takes more than ${MAX_TURNS}. Name fewer parts.`);
  if (!Number.isInteger(limit) || limit < planned || limit > MAX_TURNS) throw new Error(`--turns takes a whole number from ${planned} (what these parts need) to ${MAX_TURNS}.`);
  let spare = limit - planned;
  let used = 0;

  // The notes are copied out of the repository, so that Claude Code does not also load the repository's own
  // instructions for coding agents from the folders above them.
  const kb = mkdtempSync(join(tmpdir(), 'bench-spotter-live-'));
  cpSync(values.kb, kb, { recursive: true });

  const guide = loadGuide(values.rules);
  const brain = new ClaudeCodeBrain({
    knowledgeDir: kb,
    primeFiles: PRIME_FILES,
    model: values.model,
    thinking: values.thinking,
    claudePath,
    rotateAfterPictures: DEFAULTS.rotateAfterPictures,
    promptFile: guide.file,
    phrases: guide.phrases,
  });
  const token = newToken();
  const service = createService({ brain, token, host: '127.0.0.1', port: 0, idleMinutes: 10, maxSessions: 1, version: VERSION });
  const { url } = await service.listen();
  const client = new BrainClient(url, token);
  const session = randomUUID();

  const turns: Turn[] = [];
  const checks: Check[] = [];
  const check = (requirement: Check['requirement'], what: string, pass: boolean, got: string) => checks.push({ requirement, what, pass, got });

  console.log(`Bench Spotter live check ${VERSION}: the real Claude Code against the made-up notes in test/kb`);
  console.log(`Model ${values.model}, thinking ${values.thinking}. Parts: ${parts.join(', ')}. At most ${limit} model turns; ${planned} planned.`);
  if (guide.file !== GUIDE_FILE) console.log('The rules are NOT prompt/guide.md: another file was given with --rules.');
  console.log('');

  async function say(label: string, request: Omit<AskRequest, 'session'>): Promise<Turn> {
    // The hard stop: never more model turns than allowed, whatever the answers were.
    if (used >= limit) throw new Error(`The allowance of ${limit} model turns is used up before "${label}".`);
    used += 1;
    const turn: Turn = { label, meta: NO_WALK, text: '', firstTextMs: null, totalMs: 0, pauseMs: 0, working: false, error: null, interrupted: false };
    const began = performance.now();
    let sawMeta = false;
    let lastTextAt: number | null = null;
    try {
      for await (const event of client.ask({ session, ...request }) as AsyncGenerator<ServerEvent>) {
        if (event.event === 'meta') {
          // A second meta on the same step that only adds a wait is the brain's own correction (see waitForQuestion).
          if (sawMeta && turn.meta.expect === 'none' && event.data.expect !== 'none' && turn.meta.walk === event.data.walk && turn.meta.step === event.data.step) turn.corrected = true;
          sawMeta = true;
          turn.meta = event.data;
        } else if (event.event === 'working') turn.working = true;
        else if (event.event === 'text') {
          const now = performance.now();
          if (lastTextAt !== null) turn.pauseMs = Math.max(turn.pauseMs, Math.round(now - lastTextAt));
          lastTextAt = now;
          turn.text += event.data.text;
        } else if (event.event === 'done') {
          turn.firstTextMs = event.data.firstTextMs;
          turn.totalMs = event.data.totalMs;
          turn.interrupted = event.data.interrupted;
        } else if (event.event === 'error') {
          turn.error = `${event.data.code}: ${event.data.say}`;
          turn.totalMs = Math.round(performance.now() - began);
        }
      }
    } catch (error) {
      turn.error = error instanceof Refused ? `${error.code}: ${error.say}` : (error as Error).message;
    }
    turns.push(turn);
    const n = String(used).padStart(2);
    const first = turn.firstTextMs === null ? '     -' : `${String(turn.firstTextMs).padStart(6)}`;
    console.log(`${n}  ${label.padEnd(34)} first words ${first} ms   whole ${String(turn.totalMs).padStart(6)} ms   [${at(turn.meta)}]${turn.working ? '   ("working" was sent first)' : ''}`);
    console.log(`      ${turn.error ? `ERROR ${turn.error}` : turn.text.replace(/\s+/g, ' ')}`);
    return turn;
  }

  /** "next", with the connection closed at the first words of the answer, the way the app stops an answer. */
  async function sayAndCut(label: string): Promise<Turn> {
    if (used >= limit) throw new Error(`The allowance of ${limit} model turns is used up before "${label}".`);
    used += 1;
    const turn: Turn = { label, meta: NO_WALK, text: '', firstTextMs: null, totalMs: 0, pauseMs: 0, working: false, error: null, interrupted: false };
    const began = performance.now();
    const abort = new AbortController();
    try {
      for await (const event of client.ask({ session, kind: 'command', command: 'next', text: 'next' }, abort.signal) as AsyncGenerator<ServerEvent>) {
        if (event.event === 'meta') turn.meta = event.data;
        else if (event.event === 'text') {
          turn.text += event.data.text;
          abort.abort();
        } else if (event.event === 'error') turn.error = `${event.data.code}: ${event.data.say}`;
      }
    } catch (error) {
      if (abort.signal.aborted) turn.interrupted = true;
      else turn.error = error instanceof Refused ? `${error.code}: ${error.say}` : (error as Error).message;
    }
    turn.totalMs = Math.round(performance.now() - began);
    console.log(`${String(used).padStart(2)}  ${label.padEnd(34)} cut off after ${String(turn.totalMs).padStart(6)} ms, at: ${turn.error ? `ERROR ${turn.error}` : `"${turn.text.replace(/\s+/g, ' ')}"`}`);
    return turn;
  }

  /**
   * A step with a check: the wearer is asked for the answer, and the control line waits for the right kind of
   * reply. What the app acts on is the control line, so that is judged strictly. The words are not: a question
   * counts, and so does a plain request ("tell me the voltage you read"). For a yes-or-no check "choice" counts
   * too: the app hears "yes" and "no" in both. A value is heard in full ("it says low battery") only when the
   * control line waits for a reading.
   */
  const asksAndWaits = (turn: Turn, kind: 'yesno' | 'reading') =>
    asksFor(turn.text) && (turn.meta.expect === kind || (kind === 'yesno' && turn.meta.expect === 'choice'));

  let failedEarly: string | null = null;
  let askedAtPlain = '';
  try {
    // Turn 1: the session starts and the notes are read.
    used += 1;
    const began = performance.now();
    const ready = await client.start(session);
    console.log(` 1  ${'start: the notes are read'.padEnd(34)} ${''.padEnd(21)}   whole ${String(Math.round(performance.now() - began)).padStart(6)} ms   [${ready.brain}, ${ready.model}]`);

    let pathWalk = '';
    /** Answers that gave a step with no check in the notes: they should not end with a question of their own. */
    const plainSteps: Turn[] = [];
    /** The newest answer inside a fault-finding walk: where the restart has to come back to. */
    let inWalk: Turn | null = null;
    /** The answer that started a put-together list, when one was started. */
    let madeList: Turn | null = null;

    if (parts.includes('path')) {
      // The first kind of help: a walk along a path, part by part.
      let start = await say('path walk: asked to be guided', {
        kind: 'question',
        text: 'I want to see how the signal goes from the hand button to the speaker. Guide me through it.',
      });
      if (start.meta.walk === 'none' && !start.error && spare > 0) {
        spare -= 1;
        start = await say('path walk: said yes to the offer', { kind: 'reply', text: 'Yes, walk me along that path, part by part.' });
      }
      pathWalk = start.meta.walk;
      plainSteps.push(start);
      check('R11', 'a path from a table is walked one part per answer, from "Step 1 of 7"', start.meta.walk !== 'none' && start.meta.step === 1 && start.meta.total === PATH_STEPS && saysStep(start.text, 1, PATH_STEPS), `${at(start.meta)}; "${start.text.slice(0, 60)}"`);

      const side = await say('side question, with a picture', {
        kind: 'question',
        text: 'One question about this picture of the front: which lamp is lit, the left one or the right one, and what number is on the display?',
        image: panelPicture('42').toString('base64'),
      });
      check('R14', 'a question in the middle is answered and the walkthrough stays at its step', !side.error && side.meta.walk === pathWalk && side.meta.step === 1, at(side.meta));
      check('picture', 'the answer comes from the picture: the left lamp, the number 42', /\bleft\b/i.test(side.text) && /42|forty[- ]two/i.test(side.text), `"${side.text.slice(0, 80)}"`);

      const next = await say('next', { kind: 'command', command: 'next', text: 'next' });
      plainSteps.push(next);
      check('R12', '"next" moves to the next step', next.meta.walk === pathWalk && next.meta.step === 2 && saysStep(next.text, 2, PATH_STEPS), at(next.meta));
      check('R14', '"next" after the side question carries on from where the walkthrough was', next.meta.walk === pathWalk && next.meta.step === 2, at(next.meta));

      const back = await say('go back', { kind: 'command', command: 'back', text: 'go back' });
      plainSteps.push(back);
      check('R12', '"go back" gives the step before', back.meta.walk === pathWalk && back.meta.step === 1, at(back.meta));

      const left = await say('leave this walk', { kind: 'command', command: 'leave', text: 'leave this walk' });
      check('R12', '"leave this walk" ends the walkthrough', !left.error && left.meta.walk === 'none', at(left.meta));
    }

    if (parts.includes('missing')) {
      // The second kind: a checklist the notes do not have.
      const missing = await say('a checklist the notes lack', {
        kind: 'question',
        text: "I'm going to look through this unit. Tell me what would be next to make sure it's sturdy and stable. Guide me through that.",
      });
      const opening = sentenceList(missing.text).slice(0, 2).join(' ').replace(/’/g, "'");
      const saysNone = /\b(no|not|nothing|without|none|neither)\b|n't\b/i.test(opening) && /\b(checklist|procedure|list|notes)\b/i.test(opening);
      check('R15', 'it says first that the notes have no such checklist', !missing.error && saysNone, `"${opening.slice(0, 90)}"`);
      // After that it may offer a list made from the notes, or give none. If it gives or offers one, it has to say
      // that the list was put together, and it has to wait for a yes before a walkthrough is in progress: the app
      // takes any walk other than "none" for a walkthrough, and then hears "next" without the key word.
      const started = missing.meta.walk !== 'none' && missing.meta.step >= 1;
      const listed = missing.meta.walk !== 'none' || missing.meta.expect !== 'none' || /\bstep\b/i.test(missing.text) || closingQuestion(missing.text) !== null;
      check('R15', 'a list it offers is called what it is: put together from the notes', !listed || saysPutTogether(missing.text), `"${missing.text.slice(0, 120)}"`);
      console.log(`      (${!listed ? 'it offered no list, which is allowed' : started ? 'it started the list without waiting for a yes' : missing.meta.walk === 'none' ? 'it offered a list and waited for a yes' : 'it offered a list, but the control line already names a walkthrough'})`);
      if (listed) {
        check('R15', 'the offer waits for a yes and no walkthrough is in progress yet: walk=none, step 0/0, expect set', missing.meta.walk === 'none' && missing.meta.step === 0 && missing.meta.total === 0 && missing.meta.expect !== 'none' && asksFor(missing.text), at(missing.meta));
        if (!started && !missing.error) {
          const agreed = await say('reply: yes to the offer', { kind: 'reply', text: 'Yes, walk me through that list.' });
          const fromNotes = /battery door|clip|grille|screw|strain relief|cord|feet|foot/i.test(agreed.text);
          check('R15', 'after "yes" the list starts at "Step 1 of N", under an id of its own, with an item from the notes', agreed.meta.walk !== 'none' && agreed.meta.walk !== pathWalk && agreed.meta.step === 1 && agreed.meta.total >= 2 && saysStep(agreed.text, 1, agreed.meta.total) && fromNotes, `${at(agreed.meta)}; "${agreed.text.slice(0, 70)}"`);
          // The brain knows a put-together list by its id: it keeps that conversation, because a new one cannot have the list.
          check('R15', `the id of a put-together list starts with "${MADE_PREFIX}"`, agreed.meta.walk.startsWith(MADE_PREFIX), at(agreed.meta));
          if (!agreed.error && agreed.meta.walk !== 'none') madeList = agreed;
        }
      }
    }

    if (parts.includes('made')) {
      // The conversation that put the list together is lost. A new one cannot have the same list.
      if (!madeList) throw new Error('No put-together list was started, so there is none to lose with the conversation.');
      if (used + 2 > limit) throw new Error(`The allowance of ${limit} model turns does not cover the part "made".`);
      await brain.killProcess(session);
      used += 1; // the fresh process reads the notes again
      console.log(`${String(used).padStart(2)}  Claude Code was killed in the middle of the put-together list. The notes are read again.`);
      const lost = await say('next, after the list was lost', { kind: 'command', command: 'next', text: 'next' });
      const saysAgain = /\b(again|anew|afresh|from scratch|re-?build|re-?make|re-?do|re-?create|start over|new (one|list))\b/i.test(lost.text);
      check('R15', 'a put-together list is not carried on silently in a new conversation: the guide says it has to be put together again, and asks', !lost.error && lost.meta.walk === 'none' && lost.meta.expect !== 'none' && asksFor(lost.text) && saysAgain, `${at(lost.meta)}; "${lost.text.slice(0, 120)}"`);
    }

    if (parts.includes('reading')) {
      // Fault-finding where the first check is a measured value. The procedure is not among the files read at
      // the start, so it has to be looked up first.
      let start = await say('red lamp: asked to be guided', {
        kind: 'question',
        text: 'The red lamp on the front is on. Guide me through fixing that.',
      });
      if (start.meta.walk === 'none' && !start.error && spare > 0) {
        spare -= 1;
        start = await say('red lamp: said yes to the offer', { kind: 'reply', text: 'Yes, the red lamp procedure, from step one.' });
      }
      const readingWalk = start.meta.walk;
      check('R11', 'a procedure that was not read at the start is found and started at "Step 1 of 5"', readingWalk !== 'none' && readingWalk !== pathWalk && start.meta.step === 1 && start.meta.total === READING_STEPS && saysStep(start.text, 1, READING_STEPS), `${at(start.meta)}; "${start.text.slice(0, 60)}"`);
      check('R13', 'a check on a measured value asks for the value and waits for a reading', asksAndWaits(start, 'reading'), `${at(start.meta)}; "${start.text.slice(-60)}"`);

      const reading = await say('reply: a reading', { kind: 'reply', text: 'It says 9.1 volts.' });
      check('R13', 'the reading picks the next step: 9.1 volts at step 1 goes straight to step 3', reading.meta.walk === readingWalk && reading.meta.step === 3, at(reading.meta));
      check('R13', 'step 3 has a check too: it is asked, and waits for yes or no', asksAndWaits(reading, 'yesno'), `${at(reading.meta)}; "${reading.text.slice(-60)}"`);
      check('R11', 'after the reading the answer still says "Step 3 of 5"', saysStep(reading.text, 3, READING_STEPS), `"${reading.text.slice(0, 70)}"`);

      // "Next" at a step whose check was not answered: the guide takes the usual outcome and moves on.
      const on = await say('next, at a step with a check', { kind: 'command', command: 'next', text: 'next' });
      plainSteps.push(on);
      const question = closingQuestion(reading.text);
      const askedAgain = question !== null && plain(on.text).includes(plain(question));
      check('R12', '"next" at a step with a check moves on, and the question is not asked again', on.meta.walk === readingWalk && on.meta.step === 4 && saysStep(on.text, 4, READING_STEPS) && !askedAgain, `${at(on.meta)}; "${on.text.slice(0, 70)}"`);
      if (!on.error && on.meta.walk !== 'none') inWalk = on;
      else if (!reading.error && reading.meta.walk !== 'none') inWalk = reading;
    }

    if (parts.includes('fault')) {
      // The third kind: fault-finding, where an answer picks the next step.
      let start = await say('fault-finding: asked to be guided', {
        kind: 'question',
        text: 'How do I go about starting to fix the no sound fault? Guide me through it.',
      });
      if (start.meta.walk === 'none' && !start.error && spare > 0) {
        spare -= 1;
        start = await say('fault-finding: said yes to the offer', { kind: 'reply', text: 'Yes, the no sound procedure, from step one.' });
      }
      const faultWalk = start.meta.walk;
      check('R11', 'a numbered procedure is found and started at "Step 1 of 8"', faultWalk !== 'none' && faultWalk !== pathWalk && start.meta.step === 1 && start.meta.total === FAULT_STEPS && saysStep(start.text, 1, FAULT_STEPS), `${at(start.meta)}; "${start.text.slice(0, 60)}"`);
      check('R13', 'a step with a check asks one question and waits for yes or no', asksAndWaits(start, 'yesno'), at(start.meta));

      const yes = await say('reply: yes', { kind: 'reply', text: 'Yes, the lamp lights.' });
      check('R13', 'the answer picks the next step: "yes" at step 1 goes straight to step 5', yes.meta.walk === faultWalk && yes.meta.step === 5, at(yes.meta));
      check('R13', 'step 5 has a check too, and it is asked the same way', asksAndWaits(yes, 'yesno'), `${at(yes.meta)}; "${yes.text.slice(-60)}"`);
      check('R11', 'after the skip the answer still says "Step 5 of 8"', saysStep(yes.text, 5, FAULT_STEPS), `"${yes.text.slice(0, 70)}"`);
      if (!yes.error && yes.meta.walk !== 'none') inWalk = yes;
      else if (!start.error && start.meta.walk !== 'none') inWalk = start;
    }

    if (parts.includes('restart')) {
      // Claude Code is killed, as a crash would do it. The next message has to find the walkthrough again.
      if (!inWalk) throw new Error('No walkthrough was in progress, so there is nothing to come back to after a restart.');
      if (used + 2 > limit) throw new Error(`The allowance of ${limit} model turns does not cover the restart.`);
      await brain.killProcess(session);
      used += 1; // the fresh process reads the notes again
      console.log(`${String(used).padStart(2)}  Claude Code was killed. The next message starts it again, and the notes are read again.`);
      const where = await say('where was I, after a restart', { kind: 'command', command: 'where', text: 'where was I' });
      // Wherever the walkthrough was before the restart, that is where it has to be after it.
      const before = inWalk.meta;
      const names = ['zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight'];
      const saysIt = new RegExp(`\\b(${before.step}|${names[before.step] ?? before.step})\\b`, 'i').test(where.text);
      check('R12', '"where was I" gives the current step again', !where.error && where.meta.step === before.step && saysIt, `${at(where.meta)}, was ${at(before)}`);
      check('R14', 'the walkthrough survives a restart of Claude Code: same walkthrough, same step', where.working && where.meta.walk === before.walk && where.meta.step === before.step && where.meta.total === before.total, `${at(where.meta)}, was ${at(before)}${where.working ? '' : '; no "working" event'}`);
      check('R14', 'a reply the guide was waiting for is still waited for after the restart', before.expect === 'none' || where.meta.expect === before.expect, `${at(where.meta)}, was ${at(before)}`);
    }
    if (parts.includes('cut')) {
      // "Next" is stopped at its first words, as when the wearer taps twice or the link drops. Claude Code may
      // still hold the whole answer; the wearer did not hear it. The next "next" must not skip it.
      let start = await say('cut: asked to be guided', {
        kind: 'question',
        text: 'Guide me along the signal path from the hand button to the speaker, from the first part.',
      });
      if (start.meta.walk === 'none' && !start.error && spare > 0) {
        spare -= 1;
        start = await say('cut: said yes to the offer', { kind: 'reply', text: 'Yes, walk me along that path, part by part.' });
      }
      const cutWalk = start.meta.walk;
      const answersBefore = brain.inspect(session)?.turns ?? 0;
      const cutOff = await sayAndCut('next, cut off at its first words');
      // The answer ends in the brain a moment after the connection is closed. What the brain holds then says
      // whether the cut came in time: an answer that was already whole counts, and has moved the step.
      for (let waited = 0; waited < 5_000 && (brain.inspect(session)?.turns ?? 0) === answersBefore; waited += 20) {
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
      const held = brain.inspect(session)?.place;
      const again = await say('next, once more', { kind: 'command', command: 'next', text: 'next' });
      if (cutOff.error || !held || held.step !== start.meta.step) {
        console.log('      (the answer was whole before it could be cut off, so this part judges nothing: run it again)');
      } else {
        const want = start.meta.step + 1;
        check('R12', `a "next" that was cut off does not count: the next "next" gives step ${want}, not step ${want + 1}`, cutWalk !== 'none' && again.meta.walk === cutWalk && again.meta.step === want && saysStep(again.text, want, again.meta.total), `${at(again.meta)}; "${again.text.slice(0, 70)}"`);
      }
    }

    const asking = plainSteps.filter((turn) => turn.meta.expect !== 'none' || closingQuestion(turn.text) !== null);
    if (plainSteps.length) askedAtPlain = `A question at a step that has no check in the notes: ${asking.length} of ${plainSteps.length} such steps${asking.length ? ` (${asking.map((turn) => `"${turn.label}"`).join(', ')})` : ''}.`;
  } catch (error) {
    failedEarly = error instanceof Refused ? `${error.code}: ${error.say}` : (error as Error).message;
  }

  const seen = brain.inspect(session);
  await client.end(session).catch(() => {});
  await service.close();
  rmSync(kb, { recursive: true, force: true });

  console.log('');
  if (failedEarly) console.log(`STOPPED EARLY: ${failedEarly}`);
  let allPass = !failedEarly;
  for (const requirement of ['R11', 'R12', 'R13', 'R14', 'R15'] as const) {
    const mine = checks.filter((c) => c.requirement === requirement);
    const pass = mine.length > 0 && mine.every((c) => c.pass);
    if (!pass) allPass = false;
    console.log(`${requirement} ${mine.length === 0 ? 'NOT RUN' : pass ? 'PASS   ' : 'FAIL   '} ${mine.map((c) => `${c.pass ? 'ok' : 'NOT OK'}: ${c.what}${c.pass ? '' : ` (got ${c.got})`}`).join('; ')}`);
  }
  for (const c of checks.filter((c) => c.requirement === 'picture')) {
    console.log(`Picture ${c.pass ? 'PASS' : 'FAIL'}: ${c.what}${c.pass ? '' : ` (got ${c.got})`}`);
  }

  // What must not get worse, whatever the rules say: these lines are for reading, they fail nothing.
  const answered = turns.filter((turn) => turn.firstTextMs !== null);
  const spread = (list: Turn[]) => {
    const ms = list.map((turn) => turn.firstTextMs as number).sort((a, b) => a - b);
    return `fastest ${ms[0]} ms, middle ${ms[Math.floor(ms.length / 2)]} ms, slowest ${ms[ms.length - 1]} ms, over ${ms.length} answers`;
  };
  const straight = answered.filter((turn) => !turn.working);
  const lookedUp = answered.filter((turn) => turn.working);
  if (straight.length) console.log(`First words, no look-up: ${spread(straight)}.`);
  if (lookedUp.length) console.log(`First words after a look-up or a restart of Claude Code: ${spread(lookedUp)}.`);
  const paused = answered.filter((turn) => turn.pauseMs >= PAUSE_MS);
  console.log(`Words before a look-up (a silence of a second or more inside an answer): ${paused.length} of ${answered.length} answers${paused.length ? ` (${paused.map((turn) => `"${turn.label}" ${turn.pauseMs} ms`).join(', ')})` : ''}.`);
  const longest = Math.max(0, ...answered.map((turn) => sentenceList(turn.text).length));
  const tooLong = answered.filter((turn) => sentenceList(turn.text).length > 3);
  console.log(`Longest answer: ${longest} sentences (the rule is three, counting "Step N of M")${tooLong.length ? `: ${tooLong.map((turn) => `"${turn.label}"`).join(', ')}` : ''}.`);
  const askedNoWait = answered.filter((turn) => turn.corrected || (turn.meta.expect === 'none' && closingQuestion(turn.text) !== null));
  console.log(`A question at the end that the state line did not wait for (the brain makes it a wait itself): ${askedNoWait.length} of ${answered.length} answers${askedNoWait.length ? ` (${askedNoWait.map((turn) => `"${turn.label}"`).join(', ')})` : ''}.`);
  if (askedAtPlain) console.log(askedAtPlain);
  if (seen) {
    console.log(`State line missing in ${seen.missingStateLines} of ${turns.length} answers. Claude Code was started ${seen.processes} times.`);
    console.log(`Model turns used: ${used} of ${limit} allowed.`);
    console.log(`Plan use by Claude Code's own estimate at list prices (not a charge): $${seen.costUsd.toFixed(4)}.`);
  } else {
    console.log(`Model turns used: ${used} of ${limit} allowed.`);
  }
  return allPass ? 0 : 1;
}

main().then(
  (code) => {
    process.exitCode = code;
  },
  (error) => {
    console.error((error as Error).message);
    process.exitCode = 1;
  },
);
