// The brain's four calls over HTTP: POST /start, POST /ask, POST /end, GET /health.
// node:http only. Every call needs the token. Every refusal is a JSON body with a code and a sentence to speak.

import { createServer } from 'node:http';
import type { IncomingMessage, Server, ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import { BenchLogError } from './benchlog.ts';
import type { BenchLog, Outcome } from './benchlog.ts';
import type { Brain } from './brains/brain.ts';
import { BrainError, COMMANDS, DETAILS, KINDS, LIMITS, SAY, isId } from './protocol.ts';
import type { AskInput, BenchRecord, Command, Detail, ErrorCode, Kind, Meta, RefusalCode, WalkPlace } from './protocol.ts';
import { everyNetworkProblem } from './settings.ts';
import { bearer, sameToken } from './token.ts';

export interface ServiceOptions {
  brain: Brain;
  token: string;
  host: string;
  port: number;
  idleMinutes: number;
  maxSessions: number;
  version: string;
  /** Milliseconds between two keep-alive comment lines on an open answer. */
  pingMs?: number;
  /** The bench log, when the owner switched it on. Without it nothing of a session is kept. */
  benchLog?: BenchLog | null;
  log?: (line: string) => void;
}

export interface Service {
  server: Server;
  listen(): Promise<{ host: string; port: number; url: string }>;
  close(): Promise<void>;
  /** The sessions that are live, oldest first. */
  sessionIds(): string[];
}

class Refusal extends Error {
  status: number;
  code: RefusalCode;
  say: string;

  constructor(status: number, code: RefusalCode, say: string) {
    super(say);
    this.status = status;
    this.code = code;
    this.say = say;
  }
}

const bad = (say: string) => new Refusal(400, 'bad_request', say);
const tooLarge = (say: string) => new Refusal(413, 'bad_request', say);

const STATUS_FOR: Record<ErrorCode, number> = {
  bad_request: 400,
  not_signed_in: 503,
  busy: 503,
  timeout: 504,
  brain_restarted: 502,
};

function sendJson(res: ServerResponse, status: number, body: unknown): void {
  if (res.headersSent || res.destroyed) return;
  const text = JSON.stringify(body);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(text),
    'Cache-Control': 'no-store',
  });
  res.end(text);
}

/** Reads a request body up to a limit. A longer body is read to its end and thrown away, then refused. */
function readBody(req: IncomingMessage, limit: number): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const declared = Number(req.headers['content-length']);
    let over = Number.isFinite(declared) && declared > limit;
    const giveUpAt = Math.max(limit * 4, 1024 * 1024);
    let size = 0;
    let chunks: Buffer[] = [];
    let settled = false;
    req.on('data', (chunk: Buffer) => {
      size += chunk.length;
      if (size > limit) {
        over = true;
        chunks = [];
        if (size > giveUpAt) req.destroy();
        return;
      }
      if (!over) chunks.push(chunk);
    });
    req.on('end', () => {
      settled = true;
      if (over) reject(tooLarge(SAY.tooLarge));
      else resolve(Buffer.concat(chunks));
    });
    req.on('close', () => {
      if (!settled) reject(bad(SAY.badJson));
    });
    req.on('error', () => {
      if (!settled) reject(bad(SAY.badJson));
    });
  });
}

async function readJson(req: IncomingMessage, limit: number): Promise<Record<string, unknown>> {
  const body = await readBody(req, limit);
  let value: unknown;
  try {
    value = JSON.parse(body.toString('utf8'));
  } catch {
    throw bad(SAY.badJson);
  }
  if (value === null || typeof value !== 'object' || Array.isArray(value)) throw bad(SAY.badJson);
  return value as Record<string, unknown>;
}

function absent(value: unknown): boolean {
  return value === undefined || value === null || value === '';
}

function parseResume(value: unknown): WalkPlace | undefined {
  if (absent(value)) return undefined;
  const r = value as Record<string, unknown>;
  const whole = (n: unknown) => typeof n === 'number' && Number.isInteger(n) && n >= 0 && n <= 999;
  if (typeof r !== 'object' || !isId(r.walk) || !whole(r.step) || !whole(r.total)) throw bad(SAY.badResume);
  if (r.walk === 'none') return undefined;
  return { walk: r.walk, step: r.step as number, total: r.total as number };
}

/** Checks the picture: base64, at most 4 MB once decoded, and a JPEG. It stays in memory. */
function parseImage(value: unknown): Buffer | undefined {
  if (absent(value)) return undefined;
  if (typeof value !== 'string') throw bad(SAY.imageNotJpeg);
  const base64 = value.replace(/^data:image\/jpe?g;base64,/i, '').replace(/\s+/g, '');
  if (!base64) return undefined;
  if (!/^[A-Za-z0-9+/]*={0,2}$/.test(base64)) throw bad(SAY.imageNotJpeg);
  const padding = base64.endsWith('==') ? 2 : base64.endsWith('=') ? 1 : 0;
  if (Math.floor((base64.length * 3) / 4) - padding > LIMITS.imageBytes) throw tooLarge(SAY.imageTooLarge);
  const image = Buffer.from(base64, 'base64');
  if (image.length > LIMITS.imageBytes) throw tooLarge(SAY.imageTooLarge);
  if (image.length < 4 || image[0] !== 0xff || image[1] !== 0xd8 || image[2] !== 0xff) throw bad(SAY.imageNotJpeg);
  return image;
}

/** Checks one `/ask` body against the README's table. */
export function parseAsk(body: Record<string, unknown>): { session: string; input: AskInput; resume?: WalkPlace } {
  if (!isId(body.session)) throw bad(SAY.badSession);

  const kind = (absent(body.kind) ? (absent(body.command) ? 'question' : 'command') : body.kind) as Kind;
  if (!(KINDS as readonly unknown[]).includes(kind)) throw bad(SAY.badKind);

  let command: Command | undefined;
  if (kind === 'command') {
    if (!(COMMANDS as readonly unknown[]).includes(body.command)) throw bad(SAY.badCommand);
    command = body.command as Command;
  } else if (!absent(body.command)) {
    throw bad(SAY.badCommand);
  }

  if (!absent(body.text) && typeof body.text !== 'string') throw bad(SAY.textMissing);
  const text = typeof body.text === 'string' ? body.text.trim() : '';
  if (kind !== 'command' && !text) throw bad(SAY.textMissing);
  if (text.length > LIMITS.textChars) throw tooLarge(SAY.textTooLong);

  const detail = (absent(body.detail) ? 'short' : body.detail) as Detail;
  if (!(DETAILS as readonly unknown[]).includes(detail)) throw bad(SAY.badDetail);

  const image = parseImage(body.image);
  const resume = parseResume(body.resume);
  return { session: body.session, input: { text, kind, command, image, detail }, resume };
}

interface Entry {
  id: string;
  lastActive: number;
  /** Counts the asks. An ask that is no longer the newest gives way. */
  latest: number;
  /** The end of the answer that is running, so the next one waits its turn. */
  tail: Promise<void>;
  /** The ask that is being answered. */
  active: object | null;
  idleTimer: NodeJS.Timeout | undefined;
}

export function createService(options: ServiceOptions): Service {
  const { brain, token, version } = options;
  const log = options.log ?? (() => {});
  const pingMs = options.pingMs ?? 5_000;
  const idleMs = options.idleMinutes * 60_000;
  const sessions = new Map<string, Entry>();
  const benchLog = options.benchLog ?? null;
  /** One for each answer that is open: it resolves when that answer's stream has ended. */
  const answers = new Set<Promise<void>>();
  let chain: Promise<unknown> = Promise.resolve();
  let closing = false;

  /** Writes to the bench log, when it is on. A write that fails is told in the brain's log and never stops an answer. */
  function keep(write: (into: BenchLog) => void): void {
    if (!benchLog) return;
    try {
      write(benchLog);
    } catch (error) {
      const why = error instanceof BenchLogError ? error.message : ((error as NodeJS.ErrnoException).code ?? 'an error');
      log(`bench log: not written (${why})`);
    }
  }

  /** Starts and ends happen one at a time, so "one live session" cannot be raced. */
  function inTurn<T>(work: () => Promise<T>): Promise<T> {
    const result = chain.then(work, work);
    chain = result.catch(() => {});
    return result;
  }

  function touch(entry: Entry): void {
    entry.lastActive = Date.now();
    clearTimeout(entry.idleTimer);
    entry.idleTimer = setTimeout(() => {
      if (entry.active) return touch(entry);
      // The conversation is closed. The session stays: the brain keeps which walkthrough the wearer is in and
      // which one was left, and tells the next conversation.
      log('session resting: nobody called for a while, so its conversation is closed');
      void inTurn(() => brain.rest(entry.id)).catch(() => {});
    }, idleMs);
    entry.idleTimer.unref();
  }

  async function endSession(id: string): Promise<boolean> {
    const entry = sessions.get(id);
    if (entry) {
      sessions.delete(id);
      clearTimeout(entry.idleTimer);
    }
    const known = Boolean(entry) || brain.has(id);
    await brain.end(id);
    if (entry) keep((into) => into.session(new Date(), 'ended'));
    return known;
  }

  async function startSession(id: string, resume: WalkPlace | undefined): Promise<Entry> {
    let entry = sessions.get(id);
    try {
      // For a session that is already live this does nothing, or wakes its conversation up again.
      await brain.start(id, resume);
    } catch (error) {
      if (entry && !brain.has(id)) {
        sessions.delete(id);
        clearTimeout(entry.idleTimer);
      }
      throw error;
    }
    if (!entry) {
      // Only a session that could start takes the place of the oldest one. A start that fails ends nothing.
      while (sessions.size >= options.maxSessions) {
        const oldest = [...sessions.values()].sort((a, b) => a.lastActive - b.lastActive)[0];
        log('session ended: a new one took its place');
        await endSession(oldest.id);
      }
      entry = { id, lastActive: Date.now(), latest: 0, tail: Promise.resolve(), active: null, idleTimer: undefined };
      sessions.set(id, entry);
      log('session started');
      keep((into) => into.session(new Date(), 'started'));
    }
    touch(entry);
    return entry;
  }

  async function handleStart(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const body = await readJson(req, LIMITS.smallBodyBytes);
    if (!isId(body.session)) throw bad(SAY.badSession);
    const resume = parseResume(body.resume);
    const session = body.session;
    try {
      await inTurn(() => startSession(session, resume));
    } catch (error) {
      log(`start failed: ${error instanceof BrainError ? error.code : 'internal'}`);
      if (error instanceof BrainError) throw new Refusal(STATUS_FOR[error.code], error.code, error.say);
      throw error;
    }
    sendJson(res, 200, { session, brain: brain.name, model: brain.model });
  }

  async function handleEnd(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const body = await readJson(req, LIMITS.smallBodyBytes);
    if (!isId(body.session)) throw bad(SAY.badSession);
    const session = body.session;
    const ended = await inTurn(() => endSession(session));
    if (ended) log('session ended');
    sendJson(res, 200, { session, ended });
  }

  async function handleHealth(res: ServerResponse): Promise<void> {
    const health = await brain.health();
    sendJson(res, 200, { version, brain: brain.name, model: brain.model, signedIn: health.signedIn, benchLog: benchLog !== null });
  }

  async function handleAsk(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const { session, input, resume } = parseAsk(await readJson(req, LIMITS.askBodyBytes));
    const at = new Date();
    const startedAt = performance.now();
    // For the bench log: what the wearer heard, where they ended up, what the guide recorded, how it ended.
    let outcome: Outcome | null = null;
    let heard = '';
    let lastMeta: Meta | null = null;
    const records: BenchRecord[] = [];
    const elapsed = () => Math.round(performance.now() - startedAt);

    res.writeHead(200, {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-store',
      Connection: 'keep-alive',
      'X-Accel-Buffering': 'no',
    });
    res.socket?.setNoDelay(true);
    res.write(': open\n\n');
    const send = (event: string, data: unknown) => {
      if (!res.writableEnded && !res.destroyed) res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
    };
    const ping = setInterval(() => {
      if (!res.writableEnded && !res.destroyed) res.write(': ping\n\n');
    }, pingMs);

    const mine = {};
    let entry: Entry | undefined;
    let closed = false;
    let saidWorking = false;
    const working = () => {
      // At most once per answer, however many things take a moment.
      if (!saidWorking) send('working', {});
      saidWorking = true;
    };
    let markEnded: () => void = () => {};
    const ended = new Promise<void>((resolve) => {
      markEnded = resolve;
    });
    answers.add(ended);
    res.on('close', () => {
      // The answer is complete, or the app closed the connection: that cancels the answer.
      closed = true;
      clearInterval(ping);
      if (entry && entry.active === mine) void brain.cancel(session);
      answers.delete(ended);
      markEnded();
    });

    let release: () => void = () => {};
    try {
      entry = sessions.get(session);
      if (!entry) {
        // Not started, or the brain was restarted since: start it now, and say that it will take a moment.
        working();
        try {
          entry = await inTurn(() => startSession(session, resume));
        } catch (error) {
          log(`start failed: ${error instanceof BrainError ? error.code : 'internal'}`);
          if (error instanceof BrainError) send('error', { code: error.code, say: error.say });
          else send('error', { code: 'brain_restarted', say: SAY.internal });
          outcome = { kind: 'error', say: error instanceof BrainError ? error.say : SAY.internal };
          return;
        }
      }
      touch(entry);

      // One answer at a time for a session: this ask replaces the one that is running.
      const ticket = ++entry.latest;
      if (entry.active) void brain.cancel(session);
      const before = entry.tail;
      entry.tail = new Promise((resolve) => {
        release = resolve;
      });
      await before;
      if (closed || ticket !== entry.latest || sessions.get(session) !== entry) {
        send('done', { interrupted: true, firstTextMs: null, totalMs: elapsed() });
        outcome = { kind: 'cut' };
        return;
      }

      entry.active = mine;
      let firstTextMs: number | null = null;
      let ended = false;
      for await (const event of brain.ask(session, input)) {
        switch (event.type) {
          case 'meta':
            lastMeta = event.meta;
            send('meta', event.meta);
            break;
          case 'record':
            // For the bench log only. The app is not sent it: the guide says in words what it noted.
            records.push(event.record);
            break;
          case 'working':
            working();
            break;
          case 'text':
            if (firstTextMs === null) firstTextMs = elapsed();
            heard += event.text;
            send('text', { text: event.text });
            break;
          case 'done':
            ended = true;
            outcome = event.interrupted ? { kind: 'cut' } : { kind: 'done' };
            send('done', { interrupted: event.interrupted, firstTextMs, totalMs: elapsed() });
            break;
          case 'error':
            ended = true;
            outcome = { kind: 'error', say: event.say };
            log(`answer failed: ${event.code}`);
            send('error', { code: event.code, say: event.say });
            break;
        }
      }
      if (!ended) {
        outcome = { kind: 'error', say: SAY.internal };
        send('error', { code: 'brain_restarted', say: SAY.internal });
      }
    } catch (error) {
      log(`answer failed: ${error instanceof BrainError ? error.code : 'internal'}`);
      if (error instanceof BrainError) send('error', { code: error.code, say: error.say });
      else send('error', { code: 'brain_restarted', say: SAY.internal });
      outcome = { kind: 'error', say: error instanceof BrainError ? error.say : SAY.internal };
    } finally {
      clearInterval(ping);
      if (entry) {
        if (entry.active === mine) entry.active = null;
        if (sessions.get(session) === entry) touch(entry);
      }
      release();
      if (!res.writableEnded) res.end();
      // After the answer has gone: writing the log never holds the wearer up.
      const how = outcome;
      if (how) keep((into) => into.exchange({ at, input, answer: heard, meta: lastMeta, records, outcome: how }));
    }
  }

  async function handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const given = bearer(req.headers.authorization);
    if (!given || !sameToken(given, token)) {
      req.resume();
      throw new Refusal(401, 'unauthorized', SAY.unauthorized);
    }
    if (closing) throw new Refusal(503, 'busy', SAY.claudeBusy);
    const path = new URL(req.url ?? '/', 'http://brain').pathname;
    const route = `${req.method} ${path}`;
    switch (route) {
      case 'GET /health':
        req.resume();
        return handleHealth(res);
      case 'POST /start':
        return handleStart(req, res);
      case 'POST /ask':
        return handleAsk(req, res);
      case 'POST /end':
        return handleEnd(req, res);
      default:
        req.resume();
        throw new Refusal(['/health', '/start', '/ask', '/end'].includes(path) ? 405 : 404, 'bad_request', SAY.notFound);
    }
  }

  const server = createServer((req, res) => {
    handle(req, res).catch((error) => {
      if (error instanceof Refusal) {
        sendJson(res, error.status, { code: error.code, say: error.say });
      } else {
        log('a call failed inside the brain');
        sendJson(res, 500, { code: 'brain_restarted', say: SAY.internal });
      }
      if (!res.writableEnded && res.headersSent) res.end();
    });
  });
  server.requestTimeout = 30_000;
  server.headersTimeout = 10_000;

  return {
    server,
    sessionIds: () => [...sessions.values()].sort((a, b) => a.lastActive - b.lastActive).map((entry) => entry.id),
    listen: async () => {
      // Before anything is opened: every spelling of "every network" is refused, also the ones that are only
      // an address once they are looked up.
      const everyNetwork = await everyNetworkProblem(options.host);
      if (everyNetwork) throw new Error(everyNetwork);
      return new Promise((resolve, reject) => {
        server.once('error', (error: NodeJS.ErrnoException) => {
          if (error.code === 'EADDRINUSE') {
            reject(new Error(`Port ${options.port} on ${options.host} is already in use. Another brain may be running: stop it, or change "port" in the settings.`));
          } else if (error.code === 'EADDRNOTAVAIL') {
            reject(new Error(`This Mac has no address ${options.host}. Check "host" in the settings.`));
          } else {
            reject(new Error(`The brain could not listen on ${options.host}:${options.port} (${error.code ?? 'error'}).`));
          }
        });
        // Only the address in the settings: never every network.
        server.listen(options.port, options.host, () => {
          const address = server.address() as AddressInfo;
          if (address.address === '0.0.0.0' || address.address === '::') {
            // The check above should have caught it. Whatever the reason: not one call is answered like this.
            server.close();
            server.closeAllConnections();
            reject(new Error(`The setting "host" is ${JSON.stringify(options.host)}, which means every network. Name one address of this Mac, so the brain is never open to the internet.`));
            return;
          }
          const host = address.family === 'IPv6' ? `[${address.address}]` : address.address;
          resolve({ host: address.address, port: address.port, url: `http://${host}:${address.port}` });
        });
      });
    },
    close: async () => {
      closing = true;
      for (const entry of sessions.values()) clearTimeout(entry.idleTimer);
      sessions.clear();
      await brain.shutdown();
      // An answer that was open ends with its "done" or "error" before the connections are closed. Ending the
      // sessions has stopped it; one second is for an answer that does not end.
      let giveUp: NodeJS.Timeout | undefined;
      await Promise.race([
        Promise.allSettled([...answers]),
        new Promise<void>((resolve) => {
          giveUp = setTimeout(resolve, 1_000);
        }),
      ]);
      clearTimeout(giveUp);
      await new Promise<void>((resolve) => {
        server.close(() => resolve());
        server.closeAllConnections();
      });
    },
  };
}
