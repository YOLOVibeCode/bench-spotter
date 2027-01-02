// The words of the contract between the app (or the desk client) and the brain.
// The README's two tables, "Calls" and "Events on /ask", are the source. Keep this file in step with them.

export const COMMANDS = ['next', 'back', 'where', 'more', 'look', 'leave'] as const;
export type Command = (typeof COMMANDS)[number];

export const KINDS = ['question', 'reply', 'command'] as const;
export type Kind = (typeof KINDS)[number];

export const DETAILS = ['short', 'long'] as const;
export type Detail = (typeof DETAILS)[number];

export const EXPECTS = ['none', 'yesno', 'reading', 'choice'] as const;
export type Expect = (typeof EXPECTS)[number];

/** The codes of the `error` event, as the README names them. */
export type ErrorCode = 'not_signed_in' | 'busy' | 'timeout' | 'brain_restarted' | 'bad_request';

/** A refusal over HTTP adds one code: the token was missing or wrong. */
export type RefusalCode = ErrorCode | 'unauthorized';

/** Where the wearer is. `walk` is "none" outside a walkthrough, and then `step` and `total` are 0. */
export interface Meta {
  walk: string;
  step: number;
  total: number;
  expect: Expect;
  look: boolean;
}

/** A place in a walkthrough: enough to find it again in a new conversation. */
export interface WalkPlace {
  walk: string;
  step: number;
  total: number;
}

export const NO_WALK: Meta = Object.freeze({ walk: 'none', step: 0, total: 0, expect: 'none', look: false });

/**
 * The rules give a list the guide put together itself an id that starts with this. Such a list exists only in
 * the conversation that made it, so the brain does not replace that conversation in the middle of one.
 */
export const MADE_PREFIX = 'made-';

/** One `/ask`, after the brain has checked it. The picture is kept in memory only. */
export interface AskInput {
  text: string;
  kind: Kind;
  command?: Command;
  image?: Buffer;
  detail: Detail;
}

/** The states an item on the bench can be recorded in. */
export const VERDICTS = ['works', 'fixed', 'fix', 'parts'] as const;
export type Verdict = (typeof VERDICTS)[number];

/** How the bench log and its sheet write each state. */
export const VERDICT_WORDS: Readonly<Record<Verdict, string>> = Object.freeze({
  works: 'Works',
  fixed: 'Fixed',
  fix: 'Needs a fix',
  parts: 'Needs parts',
});

/**
 * Something the guide marked for the bench log with a record line: the state of one item, or a note. `item` is
 * empty for a note about no one item; `verdict` is missing for a note.
 */
export interface BenchRecord {
  item: string;
  verdict?: Verdict;
  text: string;
}

/** What a brain hands back while it answers. The service adds the timings to `done`. */
export type BrainEvent =
  | { type: 'meta'; meta: Meta }
  | { type: 'record'; record: BenchRecord }
  | { type: 'working' }
  | { type: 'text'; text: string }
  | { type: 'done'; interrupted: boolean }
  | { type: 'error'; code: ErrorCode; say: string };

export const LIMITS = Object.freeze({
  /** Largest body of `/ask`: a 4 MB picture as base64, plus the words. */
  askBodyBytes: 6 * 1024 * 1024,
  /** Largest body of `/start` and `/end`. */
  smallBodyBytes: 16 * 1024,
  /** Largest picture, after base64 is undone. */
  imageBytes: 4 * 1024 * 1024,
  /** Longest question or reply, in characters. */
  textChars: 2000,
});

const ID = /^[A-Za-z0-9._-]{1,64}$/;

/** Session ids and walk ids: letters, digits, dot, underscore, hyphen; at most 64 characters. */
export function isId(value: unknown): value is string {
  return typeof value === 'string' && ID.test(value);
}

/** One sentence the app can speak, for each thing that can go wrong. */
export const SAY = Object.freeze({
  unauthorized: 'The brain did not accept the token. Pair the app with the brain again.',
  notFound: 'The brain has no such call.',
  badJson: 'The brain could not read that request.',
  tooLarge: 'That request is too large for the brain.',
  imageTooLarge: 'That picture is too large. The limit is four megabytes.',
  imageNotJpeg: 'The picture has to be a JPEG.',
  textTooLong: 'That question is too long.',
  textMissing: 'There were no words in that request.',
  badSession: 'The session id is missing or not valid.',
  badKind: 'The kind has to be question, reply or command.',
  badCommand: 'The command has to be next, back, where, more, look or leave.',
  badDetail: 'The detail has to be short or long.',
  badResume: 'The place to resume from is not valid.',
  noSession: 'That session has not been started.',
  notSignedIn: 'Claude Code on the Mac is not signed in. Sign in there, then try again.',
  apiKeyInUse: 'Claude Code on the Mac is not using the plan sign-in. I will not answer until that is fixed.',
  unexpectedTools: 'Claude Code started with tools I did not ask for, so I stopped it. Check the brain on the Mac.',
  unexpectedStart: 'Claude Code did not start the way I asked, so I stopped it. Check the brain on the Mac.',
  notesSettings: 'There is a Claude Code settings file in the notes folder, so I will not start. Check the brain on the Mac.',
  planLimit: 'The Claude plan has reached its limit. Try again later.',
  overage: 'The Claude plan allowance is used up, and I will not use paid extra usage. Try again later.',
  overageStopped: 'The Claude plan allowance is used up, and I will not use paid extra usage. I have stopped until the brain is started again.',
  claudeBusy: 'Claude could not answer just now. Try again in a moment.',
  timeout: 'That took too long. Ask again.',
  restarted: 'I lost my place and had to start again. Say that once more.',
  cannotStart: 'The brain could not start Claude Code on the Mac.',
  internal: 'Something went wrong in the brain. Ask again.',
});

/** A failure that carries a code and a sentence to speak. Brains throw it from `start`. */
export class BrainError extends Error {
  code: ErrorCode;
  say: string;

  constructor(code: ErrorCode, say: string) {
    super(`${code}: ${say}`);
    this.name = 'BrainError';
    this.code = code;
    this.say = say;
  }
}
