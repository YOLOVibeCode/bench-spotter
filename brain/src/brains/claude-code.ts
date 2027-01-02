// Brain A: the owner's own Claude Code, run on the Mac inside the knowledge folder.
//
// One process per session, kept warm. The brain writes one JSON line per message to it and reads JSON lines
// back. The process gets three tools (read a file, list files, search files), no connectors, no session file,
// none of the owner's personal settings, and an environment that holds no API key.
//
// The brain never reads, stores or forwards a login. Claude Code finds its own.

import { execFile, spawn } from 'node:child_process';
import type { ChildProcessWithoutNullStreams } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { homedir } from 'node:os';
import { composeText, primeLine } from '../guide.ts';
import type { Phrases } from '../guide.ts';
import { BrainError, MADE_PREFIX, SAY } from '../protocol.ts';
import type { AskInput, BrainEvent, ErrorCode, Meta, WalkPlace } from '../protocol.ts';
import { notesSettingsFile } from '../settings.ts';
import type { Thinking } from '../settings.ts';
import { StateLineStripper, WalkMemory, keepWait, parseRecordLine, parseStateLine, splitRecord, waitForQuestion, wordsAfterStateLine } from '../stateline.ts';
import type { Piece } from '../stateline.ts';
import { EventQueue } from './brain.ts';
import type { Brain, Health } from './brain.ts';

type Env = Record<string, string | undefined>;

/** With one of these in its environment the brain refuses to start: it would turn the plan into a pay-per-use bill. */
export const FORBIDDEN_ENV = ['ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN'] as const;

/** The only tools the process may have. */
export const ALLOWED_TOOLS = ['Read', 'Glob', 'Grep'] as const;

/** A sentence that says which variable is in the way, or null when the environment is clean. */
export function apiKeyProblem(env: Env = process.env): string | null {
  const found = FORBIDDEN_ENV.filter((name) => env[name] !== undefined);
  if (!found.length) return null;
  return (
    `${found.join(' and ')} ${found.length > 1 ? 'are' : 'is'} set in the brain's environment. ` +
    'The brain uses the Claude plan you already pay for and refuses to start next to an API key. ' +
    `Run "unset ${found.join(' ')}" in this terminal and start the brain again.`
  );
}

/**
 * The whole environment of the Claude Code process. Nothing else is passed on, so no ANTHROPIC_* variable
 * can reach it. The four switches turn off auto-memory, the advisor model, usage reports and error reports.
 */
export function childEnv(own: Env, thinking: Thinking): Record<string, string> {
  const env: Record<string, string> = {
    HOME: own.HOME || homedir(),
    PATH: own.PATH || '/usr/bin:/bin',
    TERM: 'dumb',
    CLAUDE_CODE_DISABLE_AUTO_MEMORY: '1',
    CLAUDE_CODE_DISABLE_ADVISOR_TOOL: '1',
    DISABLE_TELEMETRY: '1',
    DISABLE_ERROR_REPORTING: '1',
  };
  if (own.USER) env.USER = own.USER;
  if (thinking === 'off') env.MAX_THINKING_TOKENS = '0';
  return env;
}

/** The command line of the Claude Code process. */
export function claudeArgs(options: { model: string; promptFile: string; home: string }): string[] {
  return [
    '-p',
    '--input-format', 'stream-json',
    '--output-format', 'stream-json',
    '--verbose',
    '--include-partial-messages',
    '--no-session-persistence', // no transcript on disk
    '--setting-sources', 'project', // none of the owner's personal settings, plugins or hooks
    '--strict-mcp-config', // no connectors at all: none are passed
    '--tools', ALLOWED_TOOLS.join(','), // read a file, list files, search files
    '--permission-mode', 'dontAsk', // anything that would ask is refused at once
    '--disable-slash-commands', // no skills, no commands
    '--settings',
    JSON.stringify({
      crossSessionInbound: 'refuse', // other Claude sessions on this Mac cannot message this one
      claudeMdExcludes: [`${options.home}/.claude/**`], // the owner's personal instructions stay out
      disableAllHooks: true, // no settings file, wherever it comes from, can make this process run a command
    }),
    '--model', options.model,
    '--append-system-prompt-file', options.promptFile, // the rules for the guide
  ];
}

export interface Timeouts {
  /** The process must take a message within this time, or it is not reading. */
  ackMs: number;
  /** The longest silence from the process while it answers. */
  stallMs: number;
  /** The longest whole answer. */
  turnMs: number;
  /** The longest reading of the notes when a session starts. */
  primeMs: number;
  /** How long an interrupted answer may take to end before the process is killed. */
  interruptMs: number;
  /** How long the process may take to leave before it is killed. */
  closeMs: number;
  /** After the plan refused a request, how long the brain refuses before it tries again. */
  cooldownMs: number;
  /** How long a session must be quiet before a conversation that is due for replacement is replaced. */
  restMs: number;
  /** How long an answer about the sign-in is reused. */
  healthCacheMs: number;
}

export const DEFAULT_TIMEOUTS: Timeouts = Object.freeze({
  ackMs: 5_000,
  stallMs: 20_000,
  turnMs: 90_000,
  primeMs: 90_000,
  interruptMs: 2_000,
  closeMs: 2_000,
  cooldownMs: 15 * 60_000,
  // Longer than an answer takes to speak plus the app's 12 seconds for a follow-up.
  restMs: 30_000,
  healthCacheMs: 60_000,
});

/** Base64 characters of pictures after which the conversation is replaced at once, whatever the count. */
const ROTATE_AFTER_PICTURE_CHARS = 16 * 1024 * 1024;

/** A reset time further away than this is not believed: the plan's longest window is seven days. */
const LONGEST_WINDOW_MS = 8 * 24 * 60 * 60_000;

/** A name from Claude Code's start report, made safe for one log line. */
function loggable(value: unknown): string {
  const name = typeof value === 'string' ? value : typeof (value as { name?: unknown })?.name === 'string' ? (value as { name: string }).name : '?';
  return name.replace(/[^A-Za-z0-9._:[\]-]/g, '?').slice(0, 40) || '?';
}

/**
 * Checks what Claude Code says it started with. Null when it is what the brain asked for; otherwise what is
 * wrong, in words for the log. A list that is missing is a failure too: the brain then cannot know.
 */
export function startProblem(event: Record<string, unknown>): { say: string; why: string } | null {
  if (!Array.isArray(event.tools)) return { say: SAY.unexpectedStart, why: 'the start report has no list of tools' };
  const extra = event.tools.filter((tool) => !(ALLOWED_TOOLS as readonly unknown[]).includes(tool));
  if (extra.length) return { say: SAY.unexpectedTools, why: `it started with tools the brain did not ask for (${extra.slice(0, 8).map(loggable).join(', ')})` };
  if (!Array.isArray(event.mcp_servers)) return { say: SAY.unexpectedStart, why: 'the start report has no list of connectors' };
  if (event.mcp_servers.length) return { say: SAY.unexpectedTools, why: `it started with a connector (${event.mcp_servers.slice(0, 8).map(loggable).join(', ')})` };
  if (event.permissionMode !== 'dontAsk') return { say: SAY.unexpectedStart, why: 'it did not start in the permission mode that refuses whatever would ask' };
  // The folders themselves are not logged: a path can be private.
  if (!Array.isArray(event.additional_directories)) return { say: SAY.unexpectedStart, why: 'the start report has no list of additional folders' };
  if (event.additional_directories.length) return { say: SAY.unexpectedStart, why: `it may read ${event.additional_directories.length} folder(s) outside the notes folder` };
  return null;
}

export interface ClaudeCodeOptions {
  knowledgeDir: string;
  primeFiles: string[];
  model: string;
  thinking: Thinking;
  /** Full path of the Claude Code program. */
  claudePath: string;
  rotateAfterPictures: number;
  /**
   * The bench log's folder inside the knowledge folder, or empty when the log is off. The priming line names it,
   * so the guide knows the log is on, marks what is settled with record lines, and can read the log back.
   */
  benchLog?: string;
  /** The rules for the guide, handed to Claude Code as a file. */
  promptFile: string;
  phrases: Phrases;
  /** The brain's own environment. Default: process.env. */
  env?: Env;
  timeouts?: Partial<Timeouts>;
  log?: (line: string) => void;
}

/** What one answer looks like from inside: text as written, markers, and one ending. */
type Raw =
  | { t: 'text'; text: string }
  | { t: 'block' }
  | { t: 'tool' }
  | { t: 'settled' }
  | { t: 'end'; interrupted: boolean }
  | { t: 'fail'; code: ErrorCode; say: string };

interface TurnHooks {
  /** The plan refused a request, or reported paid extra usage. Returns the sentence to answer with. */
  onLimit(extraUsage: boolean, resetsAt: unknown): string;
  /** Claude Code did not start the way the brain asked. No process is started again until the brain is. */
  onRefused(say: string, why: string): void;
  /** A start report that passed every check. */
  onStartOk(model: unknown): void;
  log(line: string): void;
}

/** One running Claude Code process. */
class ClaudeProcess {
  readonly child: ChildProcessWithoutNullStreams;
  readonly gone: Promise<void>;
  alive = true;
  /** Killed, but not gone yet. It takes no more messages. */
  doomed = false;
  failedToStart = false;
  pictures = 0;
  pictureChars = 0;
  turn: Turn | null = null;
  private closeMs: number;

  constructor(program: string, args: string[], cwd: string, env: Record<string, string>, closeMs: number) {
    this.closeMs = closeMs;
    this.child = spawn(program, args, { cwd, env, stdio: ['pipe', 'pipe', 'pipe'] });
    let markGone: () => void = () => {};
    this.gone = new Promise((resolve) => {
      markGone = resolve;
    });
    const onGone = () => {
      if (!this.alive) return;
      this.alive = false;
      this.turn?.processGone();
      markGone();
    };
    this.child.on('error', () => {
      this.failedToStart = true;
      onGone();
    });
    this.child.on('close', onGone);
    this.child.on('exit', () => {
      // "close" normally follows at once. If something keeps the pipes open, do not wait for it for ever.
      setTimeout(onGone, 500).unref();
    });
    this.child.stdin.on('error', () => {});
    this.child.stderr.resume(); // read and dropped: nothing the process says is kept

    let buffer = '';
    this.child.stdout.setEncoding('utf8');
    this.child.stdout.on('data', (chunk: string) => {
      buffer += chunk;
      for (let nl = buffer.indexOf('\n'); nl >= 0; nl = buffer.indexOf('\n')) {
        const line = buffer.slice(0, nl);
        buffer = buffer.slice(nl + 1);
        this.onLine(line);
      }
    });
  }

  get pid(): number | undefined {
    return this.child.pid;
  }

  /** True while the process can take a message. */
  get usable(): boolean {
    return this.alive && !this.doomed;
  }

  private onLine(line: string): void {
    if (!line.trim()) return;
    let event: unknown;
    try {
      event = JSON.parse(line);
    } catch {
      return;
    }
    if (event && typeof event === 'object') this.turn?.onEvent(event as Record<string, any>);
  }

  /** Writes one JSON line. Returns false when the process cannot take it. */
  write(message: unknown): boolean {
    if (!this.usable || this.child.stdin.destroyed || !this.child.stdin.writable) return false;
    this.child.stdin.write(`${JSON.stringify(message)}\n`);
    return true;
  }

  private goneWithin(ms: number): Promise<boolean> {
    return new Promise((resolve) => {
      const timer = setTimeout(() => resolve(false), ms);
      void this.gone.then(() => {
        clearTimeout(timer);
        resolve(true);
      });
    });
  }

  /** Ends the process: closes its input and waits; then insists. The conversation is gone with it. */
  async close(): Promise<void> {
    if (!this.alive) return;
    try {
      this.child.stdin.end();
    } catch {
      // already closed
    }
    if (await this.goneWithin(this.closeMs)) return;
    this.child.kill('SIGTERM');
    if (await this.goneWithin(this.closeMs)) return;
    this.child.kill('SIGKILL');
    await this.goneWithin(this.closeMs);
  }

  kill(): void {
    if (!this.alive) return;
    this.doomed = true;
    this.child.kill('SIGTERM');
    setTimeout(() => {
      if (this.alive) this.child.kill('SIGKILL');
    }, this.closeMs).unref();
  }
}

/** One message to the process and everything that comes back for it, with the time-outs that watch it. */
class Turn {
  readonly uuid = randomUUID();
  finished = false;
  /** Resolves when the answer has ended, one way or another. */
  readonly over: Promise<void>;
  costUsd: number | null = null;
  /** Called at the moment the answer ends, before whoever waits for `over` goes on. */
  onEnd: ((raw: Raw) => void) | null = null;
  private markOver: () => void = () => {};
  private queue = new EventQueue<Raw>();
  private acked = false;
  private sawText = false;
  private retries = 0;
  private stopping: 'cancel' | 'timeout' | 'busy' | null = null;
  private ackTimer: NodeJS.Timeout | undefined;
  private stallTimer: NodeJS.Timeout | undefined;
  private totalTimer: NodeJS.Timeout | undefined;
  private interruptTimer: NodeJS.Timeout | undefined;
  private proc: ClaudeProcess;
  private timeouts: Timeouts;
  private totalMs: number;
  private hooks: TurnHooks;

  constructor(proc: ClaudeProcess, timeouts: Timeouts, totalMs: number, hooks: TurnHooks) {
    this.proc = proc;
    this.timeouts = timeouts;
    this.totalMs = totalMs;
    this.hooks = hooks;
    this.over = new Promise((resolve) => {
      this.markOver = resolve;
    });
  }

  /** `content` is a string, or a list with one text block and one picture block. */
  start(content: unknown): void {
    this.proc.turn = this;
    const sent = this.proc.write({
      type: 'user',
      message: { role: 'user', content },
      parent_tool_use_id: null,
      uuid: this.uuid,
      client_composed: true, // deliver the words as written: no "@file", no "/command"
    });
    if (!sent) {
      this.processGone();
      return;
    }
    this.ackTimer = setTimeout(() => {
      // Not one line came back: the process is not reading.
      this.proc.kill();
      this.finish({ t: 'fail', code: 'timeout', say: SAY.timeout });
    }, this.timeouts.ackMs);
    this.totalTimer = setTimeout(() => this.stop('timeout'), this.totalMs);
  }

  async *events(): AsyncGenerator<Raw, void, void> {
    for (;;) {
      const raw = await this.queue.next();
      yield raw;
      if (raw.t === 'end' || raw.t === 'fail') return;
    }
  }

  /** Asks the process to stop this answer. If it does not, the process is killed. */
  stop(reason: 'cancel' | 'timeout' | 'busy'): void {
    if (this.finished || this.stopping) return;
    this.stopping = reason;
    clearTimeout(this.ackTimer);
    clearTimeout(this.stallTimer);
    clearTimeout(this.totalTimer);
    const sent = this.proc.write({ type: 'control_request', request_id: `int-${this.uuid}`, request: { subtype: 'interrupt' } });
    if (!sent) {
      this.finishStopped();
      return;
    }
    this.interruptTimer = setTimeout(() => {
      this.proc.kill();
      this.finishStopped();
    }, this.timeouts.interruptMs);
  }

  processGone(): void {
    if (this.finished) return;
    if (this.stopping) this.finishStopped();
    else this.finish({ t: 'fail', code: 'brain_restarted', say: this.proc.failedToStart ? SAY.cannotStart : SAY.restarted });
  }

  onEvent(event: Record<string, any>): void {
    if (this.finished) return;
    // The line that closes the answer before this one can still be on its way. It proves nothing about this one.
    const stale = event.type === 'command_lifecycle' && event.command_uuid !== this.uuid;
    if (stale && typeof event.command_uuid === 'string' && (event.state === 'queued' || event.state === 'started')) {
      // A message the brain did not send is being answered in this process. Its words are not the guide's.
      this.hooks.log('claude: the process took a message the brain did not send; it was stopped');
      this.proc.kill();
      this.finish({ t: 'fail', code: 'brain_restarted', say: SAY.restarted });
      return;
    }
    if (!this.acked && !stale) {
      this.acked = true;
      clearTimeout(this.ackTimer);
    }
    if (this.acked && !this.stopping) this.armStall();

    switch (event.type) {
      case 'system':
        this.onSystem(event);
        return;
      case 'rate_limit_event': {
        const info = event.rate_limit_info ?? {};
        if (info.isUsingOverage === true) this.limit(true, info.resetsAt);
        else if (info.status === 'rejected') this.limit(false, info.resetsAt);
        return;
      }
      case 'stream_event':
        this.onStream(event);
        return;
      case 'result':
        this.onResult(event);
        return;
      default:
        return;
    }
  }

  private onSystem(event: Record<string, any>): void {
    if (event.subtype === 'init') {
      // Anything but the plan sign-in could be a pay-per-use key. Stop before it is used.
      const problem = event.apiKeySource !== 'none' ? { say: SAY.apiKeyInUse, why: 'it is not using the plan sign-in' } : startProblem(event);
      if (problem) {
        this.hooks.onRefused(problem.say, problem.why);
        this.refuse('not_signed_in', problem.say);
        return;
      }
      this.hooks.onStartOk(event.model);
      return;
    }
    if (event.subtype === 'api_retry') {
      this.retries += 1;
      this.queue.push({ t: 'tool' });
      if (this.retries >= 3) this.stop('busy');
    }
  }

  private onStream(event: Record<string, any>): void {
    if (this.stopping || event.parent_tool_use_id) return;
    const e = event.event ?? {};
    if (e.type === 'message_start') {
      this.queue.push({ t: 'block' });
    } else if (e.type === 'content_block_start') {
      const kind = e.content_block?.type;
      if (kind === 'tool_use') this.queue.push({ t: 'tool' });
      else if (kind === 'text') this.queue.push({ t: 'block' });
    } else if (e.type === 'content_block_delta' && e.delta?.type === 'text_delta' && typeof e.delta.text === 'string') {
      this.sawText = true;
      this.queue.push({ t: 'text', text: e.delta.text });
    } else if (e.type === 'message_delta' && e.delta?.stop_reason && e.delta.stop_reason !== 'tool_use') {
      // This part of the answer ended, and not to look something up.
      this.queue.push({ t: 'settled' });
    }
  }

  private onResult(event: Record<string, any>): void {
    if (typeof event.user_message_uuid === 'string' && event.user_message_uuid !== this.uuid) return;
    if (typeof event.total_cost_usd === 'number') this.costUsd = event.total_cost_usd;
    if (this.stopping) {
      this.finishStopped();
      return;
    }
    if (event.terminal_reason === 'aborted_streaming') {
      this.finish({ t: 'end', interrupted: true });
      return;
    }
    if (event.is_error === true || (typeof event.subtype === 'string' && event.subtype !== 'success')) {
      const words = `${typeof event.result === 'string' ? event.result : ''} ${Array.isArray(event.errors) ? event.errors.join(' ') : ''}`;
      const status = event.api_error_status;
      if (/not logged in|\/login|authenticat|unauthori[sz]ed/i.test(words) || status === 401 || status === 403) {
        this.finish({ t: 'fail', code: 'not_signed_in', say: SAY.notSignedIn });
      } else if (/rate.?limit|usage limit|limit reached/i.test(words) || status === 429) {
        this.limit(false, undefined);
      } else {
        this.finish({ t: 'fail', code: 'busy', say: SAY.claudeBusy });
      }
      return;
    }
    // The whole answer can arrive at the end, with no pieces before it.
    if (!this.sawText && typeof event.result === 'string' && event.result.trim()) {
      this.queue.push({ t: 'block' });
      this.queue.push({ t: 'text', text: event.result });
    }
    this.finish({ t: 'end', interrupted: false });
  }

  /** Stops the process for good and ends the answer with an error. */
  private refuse(code: ErrorCode, say: string): void {
    this.proc.kill();
    this.finish({ t: 'fail', code, say });
  }

  /** The plan refused, or the request ran on paid extra usage: the brain stops asking for a while. */
  private limit(extraUsage: boolean, resetsAt: unknown): void {
    this.refuse('busy', this.hooks.onLimit(extraUsage, resetsAt));
  }

  private armStall(): void {
    clearTimeout(this.stallTimer);
    this.stallTimer = setTimeout(() => this.stop('timeout'), this.timeouts.stallMs);
  }

  private finishStopped(): void {
    if (this.stopping === 'timeout') this.finish({ t: 'fail', code: 'timeout', say: SAY.timeout });
    else if (this.stopping === 'busy') this.finish({ t: 'fail', code: 'busy', say: SAY.claudeBusy });
    else this.finish({ t: 'end', interrupted: true });
  }

  private finish(raw: Raw): void {
    if (this.finished) return;
    this.finished = true;
    clearTimeout(this.ackTimer);
    clearTimeout(this.stallTimer);
    clearTimeout(this.totalTimer);
    clearTimeout(this.interruptTimer);
    if (this.proc.turn === this) this.proc.turn = null;
    this.onEnd?.(raw);
    this.queue.push(raw);
    this.markOver();
  }
}

interface Session {
  id: string;
  proc: ClaudeProcess | null;
  ready: Promise<void>;
  readyState: 'none' | 'pending' | 'ok' | 'failed';
  memory: WalkMemory;
  /** The next message goes to a conversation that has not heard of the walkthrough yet. */
  needResume: boolean;
  turn: Turn | null;
  priming: Turn | null;
  /** A cancel came while the answer was still waiting for a process. */
  cancelWaiting: boolean;
  /** Runs when the session has been quiet long enough for a conversation that is due to be replaced. */
  rotateTimer: NodeJS.Timeout | undefined;
  ended: boolean;
  turns: number;
  processes: number;
  /** Claude Code's own estimate at list prices, for the processes that are gone and for the one that runs. */
  costBefore: number;
  costNow: number;
  /** Answers that came without a state line. */
  missingStateLines: number;
}

function sameMeta(a: Meta, b: Meta): boolean {
  return a.walk === b.walk && a.step === b.step && a.total === b.total && a.expect === b.expect && a.look === b.look;
}

export class ClaudeCodeBrain implements Brain {
  readonly name = 'claude-code' as const;
  private options: ClaudeCodeOptions;
  private env: Env;
  private timeouts: Timeouts;
  private sessions = new Map<string, Session>();
  private seenModel: string | null = null;
  private blockedUntil = 0;
  private blockedSay: string = SAY.planLimit;
  /** Set when Claude Code started with a key, or with something the brain did not ask for. It holds until a restart. */
  private refused: string | null = null;
  private started = 0;
  private healthAt = 0;
  private healthValue = false;
  private hooks: TurnHooks;
  private log: (line: string) => void;

  constructor(options: ClaudeCodeOptions) {
    this.options = options;
    this.env = options.env ?? process.env;
    const problem = apiKeyProblem(this.env);
    if (problem) throw new Error(problem);
    this.timeouts = { ...DEFAULT_TIMEOUTS, ...(options.timeouts ?? {}) };
    this.log = options.log ?? (() => {});
    this.hooks = {
      onLimit: (extraUsage, resetsAt) => {
        const now = Date.now();
        let until = now + this.timeouts.cooldownMs;
        let say: string = SAY.planLimit;
        if (!extraUsage) {
          // Trying again after a refused request costs nothing.
          this.log('claude: the plan is at its limit; not asking again for a while');
        } else {
          // Extra usage is seen only on a request that already used it, and every new try is such a request.
          // So: none before the plan's window resets, and none at all when the report does not say when.
          const resets = typeof resetsAt === 'number' ? resetsAt * 1000 : Number.NaN;
          if (resets > now && resets - now <= LONGEST_WINDOW_MS) {
            until = Math.max(until, resets);
            say = SAY.overage;
            this.log("claude: a request ran on paid extra usage; not asking again before the plan's window resets");
          } else {
            until = Number.POSITIVE_INFINITY;
            say = SAY.overageStopped;
            this.log('claude: a request ran on paid extra usage; not asking again until the brain is started again');
          }
          // No other session goes on answering meanwhile.
          for (const s of this.sessions.values()) s.proc?.kill();
        }
        if (until >= this.blockedUntil) {
          this.blockedUntil = until;
          this.blockedSay = say;
        }
        return this.blockedSay;
      },
      onRefused: (say, why) => {
        this.refused = say;
        this.log(`claude: ${why}; not answering until that is fixed and the brain is started again`);
      },
      onStartOk: (model) => {
        if (typeof model !== 'string' || model === this.seenModel) return;
        this.seenModel = model;
        // The careful setting "sonnet" reports a longer, full name. That is the model asked for.
        if (!model.includes(this.options.model)) this.log(`claude: answering with the model ${loggable(model)}, not the one in the settings`);
      },
      log: (line) => this.log(line),
    };
  }

  /** For the tests: how many Claude Code processes this brain has started. */
  get processesStarted(): number {
    return this.started;
  }

  /** The model Claude Code reported, or the one in the settings until it has. */
  get model(): string {
    return this.seenModel ?? this.options.model;
  }

  has(session: string): boolean {
    return this.sessions.has(session);
  }

  async start(session: string, resume?: WalkPlace): Promise<void> {
    let s = this.sessions.get(session);
    if (!s) {
      s = {
        id: session,
        proc: null,
        ready: Promise.resolve(),
        readyState: 'none',
        memory: new WalkMemory(),
        needResume: false,
        turn: null,
        priming: null,
        cancelWaiting: false,
        rotateTimer: undefined,
        ended: false,
        turns: 0,
        processes: 0,
        costBefore: 0,
        costNow: 0,
        missingStateLines: 0,
      };
      if (resume) s.memory.restore(resume);
      this.sessions.set(session, s);
    }
    try {
      await this.makeReady(s);
    } catch (error) {
      if (this.sessions.get(session) === s && !s.proc?.usable) this.sessions.delete(session);
      throw error;
    }
  }

  /** Makes sure the session has a live process that has read the notes. */
  private makeReady(s: Session): Promise<void> {
    if (s.readyState === 'pending') return s.ready;
    if (s.readyState === 'ok' && s.proc?.usable) return Promise.resolve();
    return this.freshProcess(s);
  }

  /** Starts a new process for the session and has it read the notes. The old process, if any, is ended first. */
  private freshProcess(s: Session): Promise<void> {
    s.readyState = 'pending';
    if (s.memory.hasPlace()) s.needResume = true;
    clearTimeout(s.rotateTimer);
    const run = async () => {
      if (this.refused) throw new BrainError('not_signed_in', this.refused);
      if (Date.now() < this.blockedUntil) throw new BrainError('busy', this.blockedSay);
      if (notesSettingsFile(this.options.knowledgeDir)) {
        // Claude Code would load it: its "env" block and its key helper cannot be switched off from here.
        this.log('claude: the notes folder holds .claude/settings.json; Claude Code is not started while it is there');
        throw new BrainError('not_signed_in', SAY.notesSettings);
      }
      if (s.proc?.alive) await s.proc.close();
      if (s.ended) throw new BrainError('bad_request', SAY.noSession);

      const home = this.env.HOME || homedir();
      const proc = new ClaudeProcess(
        this.options.claudePath,
        claudeArgs({ model: this.options.model, promptFile: this.options.promptFile, home }),
        this.options.knowledgeDir,
        childEnv(this.env, this.options.thinking),
        this.timeouts.closeMs,
      );
      s.proc = proc;
      s.processes += 1;
      this.started += 1;
      s.costBefore += s.costNow;
      s.costNow = 0;

      // Priming: the notes are read before the wearer speaks. The answer ("READY") is dropped.
      const turn = new Turn(proc, this.timeouts, this.timeouts.primeMs, this.hooks);
      s.priming = turn;
      turn.start(primeLine(this.options.primeFiles, this.options.benchLog ?? ''));
      try {
        for await (const raw of turn.events()) {
          if (raw.t === 'fail' && raw.code === 'brain_restarted' && !proc.doomed) {
            // It left by itself before it had read the notes: an option it no longer knows, a broken install.
            // "I lost my place, say that once more" would send the wearer round in circles.
            this.log(proc.failedToStart ? 'claude: the program could not be run' : `claude: the process ended while it was starting (exit code ${proc.child.exitCode}, signal ${proc.child.signalCode})`);
            throw new BrainError('brain_restarted', SAY.cannotStart);
          }
          if (raw.t === 'fail') throw new BrainError(raw.code, raw.say);
          if (raw.t === 'end' && raw.interrupted) throw new BrainError('brain_restarted', SAY.restarted);
        }
      } catch (error) {
        proc.kill();
        throw error;
      } finally {
        s.priming = null;
        if (turn.costUsd !== null) s.costNow = turn.costUsd;
      }
      if (s.ended) {
        await proc.close();
        throw new BrainError('bad_request', SAY.noSession);
      }
    };
    const ready = run().then(
      () => {
        s.readyState = 'ok';
      },
      (error) => {
        s.readyState = 'failed';
        throw error;
      },
    );
    ready.catch(() => {}); // a fresh process made in the background may fail with nobody waiting
    s.ready = ready;
    return ready;
  }

  async *ask(session: string, input: AskInput): AsyncGenerator<BrainEvent, void, void> {
    const s = this.sessions.get(session);
    if (!s) {
      yield { type: 'error', code: 'bad_request', say: SAY.noSession };
      return;
    }
    s.cancelWaiting = false;
    // The wearer is speaking again: a replacement of the conversation that was waiting for quiet waits on.
    clearTimeout(s.rotateTimer);
    if (s.turn && !s.turn.finished) {
      // The service cancels the old answer first and waits for it. This is the belt to its braces.
      s.turn.stop('cancel');
      await s.turn.over;
    }

    if (s.readyState !== 'ok' || !s.proc?.usable) yield { type: 'working' };
    try {
      await this.makeReady(s);
    } catch (error) {
      if (error instanceof BrainError) yield { type: 'error', code: error.code, say: error.say };
      else yield { type: 'error', code: 'brain_restarted', say: SAY.cannotStart };
      return;
    }
    if (s.ended || s.cancelWaiting || !s.proc) {
      s.cancelWaiting = false;
      yield { type: 'done', interrupted: true };
      return;
    }

    const proc = s.proc;
    const text = composeText(input, this.options.phrases, s.needResume ? s.memory.resumePrefix() : '');
    let content: unknown = text;
    if (input.image) {
      // The picture goes from memory to the process as base64. It is never written to disk.
      const data = input.image.toString('base64');
      content = [
        { type: 'text', text },
        { type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data } },
      ];
      proc.pictures += 1;
      proc.pictureChars += data.length;
    }

    const turn = new Turn(proc, this.timeouts, this.timeouts.turnMs, this.hooks);
    s.turn = turn;

    const stripper = new StateLineStripper();
    // What the guide was waiting for when this message came in. A question, "look", "tell me more" and
    // "where was I" do not answer it, so a reply that stays on the same step keeps that wait (see keepWait).
    const before = s.memory.current;
    const recentBefore = s.memory.recent;
    // An answer that did not reach the wearer whole does not count: the place goes back to where it was before
    // the message. Otherwise a "next" that was cut off would still have moved the step, and the next "next"
    // would skip a step nobody heard. It is put back the moment the answer ends, so that a message which was
    // waiting for that end already sees it.
    let cut = false;
    const putBack = () => {
      cut = true;
      s.memory.current = before;
      s.memory.recent = recentBefore;
    };
    turn.onEnd = (raw) => {
      if (raw.t === 'end' && raw.interrupted) {
        putBack();
        // Claude Code may still hold the whole answer. The next message says where the wearer really is.
        s.needResume = s.memory.hasPlace();
      } else if (raw.t === 'fail' && !proc.usable) {
        // The conversation is gone with the process: the fresh one is told the place from before.
        putBack();
      }
    };
    turn.start(content);
    const waitStands = input.kind === 'question' || input.command === 'where' || input.command === 'more' || input.command === 'look';
    let sentMeta: Meta | null = null;
    let sentWorking = false;
    let spoke = false;
    let said = '';
    let breakNext = false;
    let sawStateLine = false;
    // Words that came before any state line. Every reply should start with the line, so these are either a
    // reply that forgot it, or the model saying "let me check" before a look-up. They wait until it is known.
    let held = '';
    const out: BrainEvent[] = [];
    const speak = (words: string) => {
      let text = spoke ? words : words.replace(/^\s+/, '');
      if (!text) return;
      if (breakNext) {
        breakNext = false;
        if (!/^\s/.test(text)) text = `\n${text}`;
      }
      if (!sentMeta) {
        // The state line was missing: the last state stands.
        sentMeta = s.memory.current;
        out.push({ type: 'meta', meta: sentMeta });
      }
      spoke = true;
      said += text;
      out.push({ type: 'text', text });
    };
    const speakHeld = () => {
      const words = held;
      held = '';
      speak(words);
    };
    const take = (pieces: Piece[]) => {
      if (cut) return;
      for (const piece of pieces) {
        if ('state' in piece) {
          // A record line for the bench log, alone or written on the same line as the state line.
          const { state, record } = splitRecord(piece.state);
          const marked = record ? parseRecordLine(record) : null;
          if (marked) out.push({ type: 'record', record: marked });
          if (!state) continue;
          const read = parseStateLine(state, s.memory.current);
          if (!read) continue;
          const parsed = waitStands ? keepWait(read, before) : read;
          sawStateLine = true;
          s.memory.update(parsed);
          // "next" or a reply that ends in no walkthrough finished it. It was not left, and nobody comes back to it.
          if (before.walk !== 'none' && parsed.walk === 'none' && (input.command === 'next' || input.kind === 'reply')) s.memory.forget(before.walk);
          if (!sentMeta || !sameMeta(sentMeta, parsed)) {
            sentMeta = parsed;
            out.push({ type: 'meta', meta: parsed });
          }
          speakHeld();
          // The line break after the state line was forgotten: the answer is on the same line. It is still spoken.
          const sameLine = wordsAfterStateLine(state);
          if (sameLine) {
            speak(sameLine);
            breakNext = true;
          }
        } else if (sawStateLine) {
          speak(piece.text);
        } else {
          held += piece.text;
        }
      }
    };
    /** Whoever still reads a cut-off answer is told the place again: the last `meta` of an answer counts. */
    const metaBack = () => {
      if (sentMeta && !sameMeta(sentMeta, before)) {
        sentMeta = before;
        out.push({ type: 'meta', meta: before });
      }
    };

    try {
      for await (const raw of turn.events()) {
        switch (raw.t) {
          case 'tool':
            // Whatever was said before the look-up, with no state line, was not the answer. It is not spoken.
            held = '';
            if (!sentWorking && !spoke) {
              sentWorking = true;
              yield { type: 'working' };
            }
            break;
          case 'settled':
            if (!cut) speakHeld();
            break;
          case 'block':
            take(stripper.boundary());
            break;
          case 'text':
            take(stripper.push(raw.text));
            break;
          case 'end':
            if (raw.interrupted) {
              // A state line that was cut short is not read, and nothing more is spoken.
              stripper.end();
              held = '';
              metaBack();
            } else {
              take(stripper.end());
              speakHeld();
              s.needResume = false;
              if (!sawStateLine) s.missingStateLines += 1;
              if (!sentMeta) {
                sentMeta = s.memory.current;
                out.push({ type: 'meta', meta: sentMeta });
              }
              // A reply that ends with a question is waited for, whatever its state line said (see waitForQuestion).
              const asked = waitForQuestion(s.memory.current, said);
              if (asked !== s.memory.current) {
                s.memory.update(asked);
                sentMeta = asked;
                out.push({ type: 'meta', meta: asked });
              }
            }
            out.push({ type: 'done', interrupted: raw.interrupted });
            break;
          case 'fail':
            stripper.end();
            if (cut) metaBack();
            out.push({ type: 'error', code: raw.code, say: raw.say });
            break;
        }
        while (out.length) yield out.shift() as BrainEvent;
      }
    } finally {
      if (!turn.finished) {
        // Whoever read the answer went away in the middle of it.
        turn.onEnd = null;
        turn.stop('cancel');
        putBack();
        s.needResume = s.memory.hasPlace();
      }
      if (s.turn === turn) s.turn = null;
      s.turns += 1;
      if (turn.costUsd !== null) s.costNow = turn.costUsd;
      this.replaceWhenHeavy(s, proc);
    }
  }

  /**
   * Many pictures make a conversation heavy, so it is replaced by a fresh one that is told the walkthrough and
   * the step. A fresh conversation knows nothing else: not the question the guide has just asked, not what a
   * follow-up or "tell me more" refers to, not a list the guide put together. So past `rotateAfterPictures` the
   * replacement waits until the session has been quiet for `restMs` and the guide waits for nothing. At twice
   * that count, or at 16 MB of pictures, it is made at once, whatever the guide was doing.
   */
  private replaceWhenHeavy(s: Session, proc: ClaudeProcess): void {
    const current = () => !s.ended && s.proc === proc && s.readyState === 'ok' && proc.usable;
    const due = proc.pictures >= this.options.rotateAfterPictures;
    const atOnce = proc.pictures >= 2 * this.options.rotateAfterPictures || proc.pictureChars >= ROTATE_AFTER_PICTURE_CHARS;
    if (!(due || atOnce) || !current()) return;
    const replace = () => {
      this.log(`session: fresh conversation after ${proc.pictures} pictures`);
      void this.freshProcess(s);
    };
    if (atOnce) return replace();
    clearTimeout(s.rotateTimer);
    s.rotateTimer = setTimeout(() => {
      if (!current() || (s.turn && !s.turn.finished)) return;
      const place = s.memory.current;
      // Still waiting for a reply, or in the middle of a put-together list: the end of the next answer looks again.
      if (place.expect !== 'none' || place.walk.startsWith(MADE_PREFIX)) return;
      replace();
    }, this.timeouts.restMs);
    s.rotateTimer.unref();
  }

  /**
   * Closes the conversation of a session nobody has called for a while. The session itself stays, with what a
   * new conversation has to be told: the walkthrough in progress and the one that was left. The next message
   * starts a fresh process.
   */
  async rest(session: string): Promise<void> {
    const s = this.sessions.get(session);
    if (!s || s.ended || s.readyState === 'pending' || (s.turn && !s.turn.finished)) return;
    clearTimeout(s.rotateTimer);
    s.readyState = 'none';
    if (s.proc?.alive) await s.proc.close();
  }

  async cancel(session: string): Promise<void> {
    const s = this.sessions.get(session);
    if (!s) return;
    if (s.turn && !s.turn.finished) s.turn.stop('cancel');
    else s.cancelWaiting = true;
  }

  async end(session: string): Promise<void> {
    const s = this.sessions.get(session);
    if (!s) return;
    s.ended = true;
    this.sessions.delete(session);
    clearTimeout(s.rotateTimer);
    if (s.turn && !s.turn.finished) s.turn.stop('cancel');
    if (s.priming && !s.priming.finished) s.proc?.kill();
    await s.ready.catch(() => {});
    await s.proc?.close();
  }

  async shutdown(): Promise<void> {
    await Promise.all([...this.sessions.keys()].map((session) => this.end(session)));
  }

  /** Asks Claude Code whether it is signed in. No model is called, and nothing of the answer is kept or logged. */
  async health(): Promise<Health> {
    const now = Date.now();
    if (now - this.healthAt > this.timeouts.healthCacheMs) {
      this.healthValue = await this.signedIn();
      this.healthAt = Date.now();
    }
    return { signedIn: this.healthValue && !this.refused };
  }

  private signedIn(): Promise<boolean> {
    return new Promise((resolve) => {
      execFile(
        this.options.claudePath,
        ['auth', 'status'],
        { cwd: this.options.knowledgeDir, env: childEnv(this.env, this.options.thinking), timeout: 10_000, maxBuffer: 256 * 1024 },
        (error, stdout) => {
          if (error) return resolve(false);
          try {
            const status = JSON.parse(String(stdout)) as Record<string, unknown>;
            // Only these two fields are looked at. The rest names the account and is dropped here.
            resolve(status.loggedIn === true && status.authMethod === 'claude.ai');
          } catch {
            resolve(false);
          }
        },
      );
    });
  }

  /** For the tests and the manual check: what the brain holds for a session. Nothing here leaves the Mac. */
  inspect(session: string): { pid: number | undefined; alive: boolean; pictures: number; processes: number; turns: number; costUsd: number; missingStateLines: number; place: Meta } | null {
    const s = this.sessions.get(session);
    if (!s) return null;
    return {
      pid: s.proc?.pid,
      alive: s.proc?.alive ?? false,
      pictures: s.proc?.pictures ?? 0,
      processes: s.processes,
      turns: s.turns,
      costUsd: s.costBefore + s.costNow,
      missingStateLines: s.missingStateLines,
      place: s.memory.current,
    };
  }

  /** For the tests and the manual check: kills the session's process, as a crash would. */
  async killProcess(session: string): Promise<void> {
    const proc = this.sessions.get(session)?.proc;
    if (!proc?.alive) return;
    proc.doomed = true;
    proc.child.kill('SIGKILL');
    await proc.gone;
  }
}
