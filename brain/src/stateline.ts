// The state line. Claude starts every reply with one line that is never spoken:
//
//   @@ walk=<id|none> step=<n>/<total> expect=<none|yesno|reading|choice> look=<yes|no>
//
// This file reads that line, takes it out of the text as the text arrives, and remembers where the wearer is.
// The reader is forgiving on purpose: a line that is missing keeps the last state, and a line that starts with
// "@@" is never passed on as words, however badly it is written.

import { EXPECTS, NO_WALK, isId } from './protocol.ts';
import type { BenchRecord, Expect, Meta, Verdict, WalkPlace } from './protocol.ts';

const MAX_STEPS = 999;

function cleanValue(raw: string): string {
  return raw.replace(/^[<"'`[(]+/, '').replace(/[>"'`\]),.;]+$/, '');
}

function wholeNumber(text: string | undefined): number | null {
  if (text === undefined || !/^\d{1,4}$/.test(text)) return null;
  const n = Number(text);
  return n <= MAX_STEPS ? n : null;
}

/**
 * Makes an id out of a walk name that is not one ("procedures/no-sound", a name with an apostrophe, a name of
 * 70 characters): lower case, every run of other characters one hyphen, at most 64 characters. Empty when
 * nothing is left.
 */
function cleanId(raw: string): string {
  const id = raw.toLowerCase().replace(/[^a-z0-9._-]+/g, '-').replace(/-{2,}/g, '-').slice(0, 64).replace(/^-+|-+$/g, '');
  return id === 'none' ? '' : id;
}

const KNOWN_PARTS = ['walk', 'step', 'expect', 'look'] as const;

/**
 * Finds the parts of a line that starts with "@@". `rest` is what follows the last of the four known parts on
 * the same line. Null when the line is not a state line at all.
 */
function scan(line: string): { parts: Map<string, string>; rest: string } | null {
  const text = line.replace(/^[\s`*>-]+/, '').replace(/[\s`*]+$/, '');
  if (!text.startsWith('@@')) return null;

  const parts = new Map<string, string>();
  let end = 0;
  for (const match of text.matchAll(/([A-Za-z]+)\s*[=:]\s*(\S+)/g)) {
    const key = match[1].toLowerCase();
    if (parts.has(key)) continue;
    let value = cleanValue(match[2]);
    let stop = match.index + match[0].length;
    if (key === 'step' && !value.includes('/')) {
      // "step=1 of 8" is the spoken form of "step=1/8".
      const spelled = /^\s+of\s+<?(\d{1,4})>?/i.exec(text.slice(stop));
      if (spelled) {
        value = `${value}/${spelled[1]}`;
        stop += spelled[0].length;
      }
    }
    parts.set(key, value);
    if ((KNOWN_PARTS as readonly string[]).includes(key)) end = Math.max(end, stop);
  }
  if (!KNOWN_PARTS.some((key) => parts.has(key))) return null;
  return { parts, rest: text.slice(end) };
}

/**
 * Reads one state line. Returns null when the line is not a state line at all (no "@@", or no part we know).
 * A walk or a step that is missing or unreadable takes the last state's value when the walk is the same, and a
 * safe default otherwise. `expect` and `look` that are missing or unreadable are "none" and "no".
 */
export function parseStateLine(line: string, last: Meta = NO_WALK): Meta | null {
  const found = scan(line);
  if (!found) return null;
  const { parts } = found;

  let walk = last.walk;
  const rawWalk = parts.get('walk');
  if (rawWalk !== undefined) {
    const lowered = rawWalk.toLowerCase();
    if (lowered === 'none' || lowered === 'null' || lowered === '-' || lowered === '') walk = 'none';
    else if (isId(rawWalk)) walk = rawWalk;
    // A name that is not an id would otherwise leave the walkthrough switched off for its whole length. With a
    // walkthrough already on, the last id stands: the model is then most likely writing the same one badly.
    else if (last.walk === 'none') walk = cleanId(rawWalk) || 'none';
  }

  // "yes/no", "yes-no", "yes_no" and "y/n" are all the yes-or-no wait.
  const squeezed = (parts.get('expect') ?? '').toLowerCase().replace(/[^a-z]/g, '');
  const rawExpect = squeezed === 'yn' ? 'yesno' : squeezed;
  const expect: Expect = (EXPECTS as readonly string[]).includes(rawExpect) ? (rawExpect as Expect) : 'none';
  const look = /^(yes|true|1|y)$/i.test(parts.get('look') ?? '');

  if (walk === 'none') return { walk, step: 0, total: 0, expect, look };

  const sameWalk = walk === last.walk;
  let step = sameWalk ? last.step : 1;
  let total = sameWalk ? last.total : 0;
  const rawStep = parts.get('step');
  if (rawStep !== undefined) {
    const [first, second] = rawStep.split('/');
    const n = wholeNumber(first);
    const m = wholeNumber(second);
    if (n !== null) step = n;
    if (m !== null) total = m;
  }
  if (total < step) total = step;
  return { walk, step, total, expect, look };
}

/**
 * The words that follow the state line on its own line, when the line break after it was forgotten:
 * "@@ walk=none step=0/0 expect=none look=no The fuse is F1." Two words or more count as words; a well-formed
 * line has none.
 */
export function wordsAfterStateLine(line: string): string {
  const rest = (scan(line)?.rest ?? '').replace(/^[\s`*>|,;:.)\]-]+/, '');
  return rest.split(/\s+/).filter(Boolean).length >= 2 ? rest : '';
}

// The record line. When the bench log is on, the guide marks what the wearer settled on a line of its own,
// right after the state line, which is never spoken either:
//
//   @@ record item=<name> verdict=<works|fixed|fix|parts> <what, in a few words>

const RECORD_START = /^@@\s*(?:record|note)\b[\s:]*/i;

/** The ways a model writes a state. Squeezed to letters first: "needs-parts" and "Needs parts" are "needsparts". */
const VERDICT_SPELLINGS: Readonly<Record<string, Verdict>> = Object.freeze({
  works: 'works',
  working: 'works',
  ok: 'works',
  okay: 'works',
  good: 'works',
  passed: 'works',
  fixed: 'fixed',
  repaired: 'fixed',
  fix: 'fix',
  needsfix: 'fix',
  needsafix: 'fix',
  broken: 'fix',
  faulty: 'fix',
  parts: 'parts',
  part: 'parts',
  needsparts: 'parts',
  needspart: 'parts',
});

const MAX_ITEM_CHARS = 40;
const MAX_RECORD_CHARS = 300;

/** An item's name as the sheet keeps it: letters, digits and . _ # / -, every other run one hyphen. */
function cleanItem(raw: string): string {
  return raw
    .replace(/[^A-Za-z0-9._#/-]+/g, '-')
    .replace(/-{2,}/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, MAX_ITEM_CHARS);
}

/**
 * Splits a line the stripper took out into a state line and a record line, for when the model wrote both on one
 * line: "@@ walk=none step=0/0 expect=none look=no @@ record item=U1 verdict=works". Either part may be empty.
 */
export function splitRecord(line: string): { state: string; record: string } {
  const text = line.replace(/^[\s`*>-]+/, '');
  if (RECORD_START.test(text)) return { state: '', record: text };
  const at = text.search(/@@\s*(?:record|note)\b|\brecord\s+(?:item|verdict)\s*[=:]/i);
  if (at <= 0) return { state: line, record: '' };
  const record = text.slice(at);
  return { state: text.slice(0, at), record: record.startsWith('@@') ? record : `@@ ${record}` };
}

/**
 * Reads one record line. Item and verdict may come in either order, and either may be left out. Null when the
 * line is not a record line, or records nothing. A verdict with no item is kept as a note only: the sheet has no
 * row to put it in.
 */
export function parseRecordLine(line: string): BenchRecord | null {
  let text = line.replace(/^[\s`*>-]+/, '').replace(/[\s`*]+$/, '');
  const start = RECORD_START.exec(text);
  if (!start) return null;
  text = text.slice(start[0].length);
  let item = '';
  let verdict: Verdict | undefined;
  for (;;) {
    const part = /^(item|verdict|state)\s*[=:]\s*(?:"([^"]*)"|(\S+))[\s,;]*/i.exec(text);
    if (!part) break;
    const value = cleanValue(part[2] ?? part[3]);
    // "item=none" is how a model writes a note about no one item.
    if (part[1].toLowerCase() === 'item') item = /^(none|null|n\/?a|-)?$/i.test(value) ? '' : cleanItem(value);
    else verdict = VERDICT_SPELLINGS[value.toLowerCase().replace(/[^a-z]/g, '')];
    text = text.slice(part[0].length);
  }
  const words = text
    .replace(/^[\s:,;.\u2013\u2014-]+/, '')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, MAX_RECORD_CHARS)
    .trim();
  if (!item && !words) return null;
  const record: BenchRecord = { item, text: words };
  if (item && verdict) record.verdict = verdict;
  return record;
}

/**
 * The wait that stands. The guide asked something at a step, and the wearer then said something that does not
 * answer it: a side question, "look", "tell me more", "where was I". When the reply stays on that step and its
 * state line waits for nothing, what the guide was waiting for before is still what it is waiting for. Without
 * this the app would stop listening for the wearer's bare "yes" after any question in the middle of a check.
 */
export function keepWait(now: Meta, before: Meta): Meta {
  if (now.expect !== 'none' || before.expect === 'none') return now;
  if (now.walk === 'none' || now.walk !== before.walk || now.step !== before.step) return now;
  return { ...now, expect: before.expect };
}

/**
 * The safety net for a reply that ends with a question while its state line waits for nothing. The app listens
 * for a bare answer only while something is waited for, so the wearer's "yes" would go unheard. Such a reply
 * waits for a choice, the widest kind: the app then takes yes, no and the words the guide offered.
 */
export function waitForQuestion(meta: Meta, spoken: string): Meta {
  if (meta.expect !== 'none') return meta;
  if (!/\?["'\u201d\u2019)\]]*\s*$/.test(spoken)) return meta;
  return { ...meta, expect: 'choice' };
}

export type Piece = { state: string } | { text: string };

/**
 * Takes state lines out of text that arrives in pieces of any size.
 * A state line is any line whose first characters, after spaces, back-ticks, asterisks, ">" or "-", are "@@".
 * Nothing that could still turn out to be a state line is handed on before it is known.
 */
export class StateLineStripper {
  private lineStart = true;
  private held = '';
  private inState = false;
  private state = '';
  private spoke = false;
  private lastChar = '';
  private breakBefore = false;

  /** Feed the next piece of text. Returns state lines and speakable text, in the order they came. */
  push(chunk: string): Piece[] {
    const out: Piece[] = [];
    let text = '';
    const flushText = () => {
      if (text) {
        this.emit(out, text);
        text = '';
      }
    };

    for (const c of chunk) {
      if (this.inState) {
        if (c === '\n') {
          flushText();
          out.push({ state: this.state });
          this.inState = false;
          this.state = '';
          this.lineStart = true;
        } else {
          this.state += c;
        }
        continue;
      }
      if (this.lineStart) {
        const holdsAt = this.held.endsWith('@');
        if (c === '@') {
          if (holdsAt) {
            this.inState = true;
            this.state = '@@';
            this.held = '';
            this.lineStart = false;
          } else {
            this.held += c;
          }
          continue;
        }
        if (!holdsAt && (c === ' ' || c === '\t' || c === '\r' || c === '`' || c === '*' || c === '>' || c === '-')) {
          this.held += c;
          continue;
        }
        if (c === '\n' && this.held.includes('`') && !/[^\s`]/.test(this.held)) {
          // A line of back-ticks alone is a fence around the state line, not words.
          this.held = '';
          continue;
        }
        text += this.held + c;
        this.held = '';
        this.lineStart = c === '\n';
        continue;
      }
      text += c;
      if (c === '\n') this.lineStart = true;
    }
    flushText();
    return out;
  }

  /**
   * A new block of text begins (after a look-up, for example). It starts on a fresh line, and whatever was
   * held back from the block before is settled first.
   */
  boundary(): Piece[] {
    const out = this.end();
    this.lineStart = true;
    if (this.spoke) this.breakBefore = true;
    return out;
  }

  /** The text has ended. A state line that was cut short is still read and never spoken. */
  end(): Piece[] {
    const out: Piece[] = [];
    if (this.inState) {
      out.push({ state: this.state });
    } else if (this.held.replace(/`/g, '').trim()) {
      this.emit(out, this.held);
    }
    this.inState = false;
    this.state = '';
    this.held = '';
    return out;
  }

  private emit(out: Piece[], raw: string): void {
    let text = raw;
    if (!this.spoke) {
      text = text.replace(/^\s+/, '');
      if (!text) return;
    }
    if (this.breakBefore) {
      this.breakBefore = false;
      if (!/\s/.test(this.lastChar) && !/^\s/.test(text)) text = `\n${text}`;
    }
    this.spoke = true;
    this.lastChar = text[text.length - 1];
    const previous = out[out.length - 1];
    if (previous && 'text' in previous) previous.text += text;
    else out.push({ text });
  }
}

function place(meta: Meta): WalkPlace {
  return { walk: meta.walk, step: meta.step, total: meta.total };
}

/**
 * Where the wearer is, and the walkthrough they were in before. In memory only.
 * It is what a new conversation is told when the old one is lost.
 */
export class WalkMemory {
  current: Meta = NO_WALK;
  /** The newest walkthrough first. At most two. */
  recent: WalkPlace[] = [];

  update(meta: Meta): void {
    this.current = meta;
    if (meta.walk === 'none') return;
    this.recent = [place(meta), ...this.recent.filter((p) => p.walk !== meta.walk)].slice(0, 2);
  }

  /** A walkthrough that was finished is not one the wearer left: it is not told to a new conversation. */
  forget(walk: string): void {
    this.recent = this.recent.filter((p) => p.walk !== walk);
  }

  /** Takes a place handed over by the app, after the brain itself was restarted. */
  restore(where: WalkPlace): void {
    if (where.walk === 'none') return;
    this.update({ walk: where.walk, step: where.step, total: Math.max(where.total, where.step), expect: 'none', look: false });
  }

  /** True when there is something a new conversation has to be told. */
  hasPlace(): boolean {
    return this.recent.length > 0;
  }

  /**
   * The line that goes in front of the wearer's words in a new conversation.
   * `[resume …]` is the walkthrough in progress; `[left …]` is one the wearer left and may come back to.
   */
  resumePrefix(): string {
    const parts: string[] = [];
    for (const p of this.recent) {
      const tag = p.walk === this.current.walk ? 'resume' : 'left';
      parts.push(`[${tag} walk=${p.walk} step=${p.step}/${p.total}]`);
    }
    return parts.length ? `${parts.join(' ')} ` : '';
  }
}
