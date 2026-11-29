// Shared by the tests. Everything a test writes goes into a temporary folder; nothing touches the owner's
// real settings, token or notes, and no test calls Claude.

import { mkdirSync, mkdtempSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, relative } from 'node:path';
import type { Brain } from '../../src/brains/brain.ts';
import { ClaudeCodeBrain } from '../../src/brains/claude-code.ts';
import type { ClaudeCodeOptions, Timeouts } from '../../src/brains/claude-code.ts';
import { FakeBrain } from '../../src/brains/fake.ts';
import { BrainClient } from '../../src/desk/client.ts';
import type { AskRequest, ServerEvent } from '../../src/desk/client.ts';
import { GUIDE_FILE, loadGuide } from '../../src/guide.ts';
import { createService } from '../../src/server.ts';
import type { Service, ServiceOptions } from '../../src/server.ts';

export const STAND_IN = join(import.meta.dirname, 'stand-in-claude.mjs');
export const BRAIN_DIR = join(import.meta.dirname, '..', '..');
export const TEST_TOKEN = 'test-token-0123456789abcdef';

const made: string[] = [];

/** A fresh temporary folder. `cleanUp()` removes them all. */
export function tempDir(name: string): string {
  const dir = mkdtempSync(join(tmpdir(), `bench-spotter-${name}-`));
  made.push(dir);
  return dir;
}

export function cleanUp(): void {
  for (const dir of made.splice(0)) rmSync(dir, { recursive: true, force: true });
}

/** A made-up knowledge folder for the stand-in, with an optional scenario for it. */
export function knowledgeDir(scenario?: Record<string, unknown>): string {
  const dir = tempDir('kb');
  writeFileSync(join(dir, 'index.md'), '# Made-up notes\n\nThe lamp walk is in walks/lamp.md.\n');
  mkdirSync(join(dir, 'walks'));
  writeFileSync(join(dir, 'walks', 'lamp.md'), '# Lamp walk\n\n1. Do the first thing.\n2. Is the lamp on?\n3. Fix the lamp.\n4. Do the last thing.\n');
  if (scenario) writeFileSync(join(dir, 'standin.json'), JSON.stringify(scenario));
  return dir;
}

/**
 * Short time-outs, so a test of a hang takes a second or less. The first line from a new process is given a
 * whole second: many test files run at once, and a stand-in that starts slowly is not what any test is about.
 */
export const QUICK: Timeouts = {
  ackMs: 1_000,
  stallMs: 400,
  turnMs: 3_000,
  primeMs: 3_000,
  interruptMs: 300,
  closeMs: 500,
  cooldownMs: 60_000,
  restMs: 150,
  healthCacheMs: 0,
};

export function claudeBrain(overrides: Partial<ClaudeCodeOptions> = {}, scenario?: Record<string, unknown>): ClaudeCodeBrain {
  const guide = loadGuide();
  return new ClaudeCodeBrain({
    knowledgeDir: overrides.knowledgeDir ?? knowledgeDir(scenario),
    primeFiles: ['index.md', 'walks/lamp.md'],
    model: 'claude-sonnet-5',
    thinking: 'off',
    claudePath: STAND_IN,
    rotateAfterPictures: 40,
    promptFile: GUIDE_FILE,
    phrases: guide.phrases,
    env: { HOME: tempDir('home'), USER: 'tester', PATH: process.env.PATH },
    timeouts: QUICK,
    ...overrides,
  });
}

export interface Running {
  service: Service;
  url: string;
  client: BrainClient;
  brain: Brain;
  logs: string[];
}

/** Starts the service on a free port of this computer, with the fake brain unless another is given. */
export async function startService(options: Partial<ServiceOptions> = {}): Promise<Running> {
  const brain = options.brain ?? new FakeBrain({ delayMs: 2 });
  const logs: string[] = [];
  const service = createService({
    brain,
    token: TEST_TOKEN,
    host: '127.0.0.1',
    port: 0,
    idleMinutes: 30,
    maxSessions: 1,
    version: '0.0.0-test',
    log: (line) => logs.push(line),
    ...options,
  });
  const at = await service.listen();
  return { service, url: at.url, client: new BrainClient(at.url, TEST_TOKEN), brain, logs };
}

export async function collect<T>(events: AsyncIterable<T>): Promise<T[]> {
  const all: T[] = [];
  for await (const event of events) all.push(event);
  return all;
}

/** One `/ask` through the client; returns every event. */
export function ask(client: BrainClient, request: Partial<AskRequest> & { session: string }): Promise<ServerEvent[]> {
  return collect(client.ask({ text: '', kind: request.command ? 'command' : 'question', ...request }));
}

/** The spoken text of an answer: its `text` events joined. */
export function spoken(events: Array<{ event?: string; type?: string; data?: unknown; text?: string }>): string {
  return events
    .map((event) => {
      if (event.event === 'text') return (event.data as { text: string }).text;
      if (event.type === 'text') return event.text ?? '';
      return '';
    })
    .join('');
}

export function metaOf(events: ServerEvent[]): ServerEvent & { event: 'meta' } {
  const metas = events.filter((event) => event.event === 'meta');
  return metas[metas.length - 1] as ServerEvent & { event: 'meta' };
}

/** A raw call, for the cases the client would not make. */
export function raw(url: string, path: string, init: { method?: string; token?: string | null; body?: string; headers?: Record<string, string> } = {}): Promise<Response> {
  const headers: Record<string, string> = { ...(init.headers ?? {}) };
  if (init.token !== null) headers.Authorization = `Bearer ${init.token ?? TEST_TOKEN}`;
  if (init.body !== undefined && !headers['Content-Type']) headers['Content-Type'] = 'application/json';
  return fetch(`${url}${path}`, { method: init.method ?? (init.body === undefined ? 'GET' : 'POST'), headers, body: init.body });
}

/** Every file under a folder with its size and time of last change: for "nothing was written". */
export function listing(dir: string): string[] {
  const lines: string[] = [];
  const walk = (folder: string) => {
    for (const name of readdirSync(folder).sort()) {
      const path = join(folder, name);
      const stat = statSync(path);
      if (stat.isDirectory()) {
        lines.push(`${relative(dir, path)}/`);
        walk(path);
      } else {
        lines.push(`${relative(dir, path)} ${stat.size} ${stat.mtimeMs}`);
      }
    }
  };
  walk(dir);
  return lines;
}

/** A small valid JPEG header followed by filler, for tests that only need "a JPEG of this size". */
export function fakeJpeg(bytes: number): Buffer {
  const picture = Buffer.alloc(bytes, 0x55);
  picture[0] = 0xff;
  picture[1] = 0xd8;
  picture[2] = 0xff;
  picture[3] = 0xe0;
  return picture;
}

export function waitFor(condition: () => boolean, ms = 2_000): Promise<void> {
  const until = Date.now() + ms;
  return new Promise((resolve, reject) => {
    const check = () => {
      if (condition()) resolve();
      else if (Date.now() > until) reject(new Error('waited too long'));
      else setTimeout(check, 10);
    };
    check();
  });
}
