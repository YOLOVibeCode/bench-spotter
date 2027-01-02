// The brain's settings. They live outside the repository:
//   ~/.config/bench-spotter/brain.json     or the file named by the environment variable SPOTTER_CONFIG.
// The token sits beside the settings file, in a file called "token".

import { lookup } from 'node:dns/promises';
import { accessSync, constants, existsSync, readFileSync, realpathSync, statSync } from 'node:fs';
import { BlockList, isIP } from 'node:net';
import { homedir } from 'node:os';
import { delimiter, dirname, isAbsolute, join, normalize, relative, resolve, sep } from 'node:path';
import { PICTURES } from './benchlog.ts';
import type { Pictures } from './benchlog.ts';

export type BrainName = 'claude-code' | 'fake';
export type Thinking = 'off' | 'default';

export interface Settings {
  /** The folder with the notes. Claude Code runs inside it and can read nothing else. */
  knowledgeDir: string;
  /** Files read when a session starts, relative to knowledgeDir. */
  primeFiles: string[];
  brain: BrainName;
  model: string;
  thinking: Thinking;
  host: string;
  port: number;
  /**
   * After this many minutes without a call a session's conversation is closed. The session stays, with only
   * the walkthrough and the step, so the next message can take them up in a new conversation.
   */
  idleMinutes: number;
  /**
   * After this many pictures the conversation is replaced by a fresh one that is told the walkthrough and step,
   * once the session has been quiet for a while; at twice as many, at once.
   */
  rotateAfterPictures: number;
  /** The Claude Code program: a name looked up on PATH, or a full path. */
  claudePath: string;
  /** How many sessions may be live at once. A new session ends the oldest one. */
  maxSessions: number;
  /**
   * The bench log: a folder inside the knowledge folder where the brain writes every message and answer, with the
   * pictures, and a sheet of what the guide recorded. Empty: the log is off and nothing of a session is kept.
   */
  benchLog: string;
  /** Which pictures the bench log keeps: "all", "records" (only with an answer that recorded something), "none". */
  benchLogPictures: Pictures;
}

/** The fast setting from the README is the default. */
export const DEFAULTS: Settings = Object.freeze({
  knowledgeDir: '',
  primeFiles: [],
  brain: 'claude-code',
  model: 'claude-sonnet-5',
  thinking: 'off',
  host: '127.0.0.1',
  port: 8791,
  idleMinutes: 30,
  rotateAfterPictures: 40,
  claudePath: 'claude',
  maxSessions: 1,
  benchLog: '',
  benchLogPictures: 'all',
}) as Settings;

export class SettingsError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'SettingsError';
  }
}

type Env = Record<string, string | undefined>;

export function settingsPath(env: Env = process.env): string {
  const fromEnv = env.SPOTTER_CONFIG;
  if (fromEnv && fromEnv.trim()) return resolve(fromEnv.trim());
  return join(env.HOME || homedir(), '.config', 'bench-spotter', 'brain.json');
}

/** The token file sits beside the settings file. */
export function tokenPath(settingsFile: string): string {
  return join(dirname(settingsFile), 'token');
}

function expandHome(path: string, env: Env): string {
  if (path === '~') return env.HOME || homedir();
  if (path.startsWith('~/')) return join(env.HOME || homedir(), path.slice(2));
  return path;
}

/** The path with every link in it followed, or the path as it is when it does not exist. */
function realPath(path: string): string {
  try {
    return realpathSync(path);
  } catch {
    return resolve(path);
  }
}

/** True when `inner` is `outer` or lies inside it. */
function isInside(inner: string, outer: string): boolean {
  const way = relative(realPath(outer), realPath(inner));
  return way === '' || (!way.startsWith('..') && !isAbsolute(way));
}

/**
 * The settings file Claude Code would load from the notes folder, when there is one. Its hooks run commands,
 * its "env" block is applied and its key helper is used, with no question asked, so the brain refuses it.
 */
export function notesSettingsFile(knowledgeDir: string): string | null {
  const file = join(knowledgeDir, '.claude', 'settings.json');
  return existsSync(file) ? file : null;
}

const EVERY_NETWORK = new BlockList();
EVERY_NETWORK.addAddress('0.0.0.0', 'ipv4');
EVERY_NETWORK.addAddress('::', 'ipv6');

function everyNetworkSentence(host: string): string {
  return `The setting "host" is ${JSON.stringify(host)}, which means every network. Name one address of this Mac, so the brain is never open to the internet.`;
}

/** True for an address written in any way that means "every network": "::0", "0:0:0:0:0:0:0:0", "::ffff:0.0.0.0". */
function isEveryNetwork(address: string): boolean {
  const kind = isIP(address);
  return kind !== 0 && EVERY_NETWORK.check(address, kind === 6 ? 'ipv6' : 'ipv4');
}

/**
 * Finds out what the host would listen on, the way listening itself does, and returns the refusal when that is
 * every network. Some spellings are not addresses until they are looked up ("0", "0x0", "00.0.0.0"). Nothing is
 * opened to find out.
 */
export async function everyNetworkProblem(host: string): Promise<string | null> {
  const name = host.replace(/^\[(.*)\]$/, '$1');
  let addresses = [name];
  if (!isIP(name)) {
    try {
      addresses = (await lookup(name, { all: true })).map((found) => found.address);
    } catch {
      return null; // not a name of this Mac: listening says so in its own words
    }
  }
  return addresses.some(isEveryNetwork) ? everyNetworkSentence(host) : null;
}

/** True when only this Mac itself can reach the address. */
export function isLoopback(host: string): boolean {
  const name = host.replace(/^\[(.*)\]$/, '$1').toLowerCase();
  return name === 'localhost' || name === '::1' || /^127(\.\d{1,3}){3}$/.test(name);
}

/** Said when the brain can be reached from another device: it speaks plain HTTP. */
export const NOT_ENCRYPTED = 'The link to the brain is not encrypted. Use an address on a network that encrypts by itself (a VPN), not a shared Wi-Fi.';

/** The folder of a git checkout that holds this file, or null. The token is written beside the settings file. */
export function checkoutAbove(settingsFile: string): string | null {
  let dir = realPath(dirname(resolve(settingsFile)));
  for (;;) {
    if (existsSync(join(dir, '.git'))) return dir;
    const up = dirname(dir);
    if (up === dir) return null;
    dir = up;
  }
}

export const TOKEN_IN_CHECKOUT = 'Keep the settings file outside a git checkout: the token is written beside it.';

function isWholeNumber(value: unknown, min: number, max: number): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= min && value <= max;
}

/** Finds the Claude Code program. Returns its full path, or null. */
export function findProgram(nameOrPath: string, env: Env = process.env): string | null {
  const candidates = nameOrPath.includes(sep)
    ? [resolve(expandHome(nameOrPath, env))]
    : (env.PATH || '').split(delimiter).filter(Boolean).map((dir) => join(dir, nameOrPath));
  for (const candidate of candidates) {
    try {
      if (!statSync(candidate).isFile()) continue;
      accessSync(candidate, constants.X_OK);
      return candidate;
    } catch {
      // not here; try the next folder
    }
  }
  return null;
}

/**
 * Checks a settings object and fills in the defaults. Throws SettingsError with one clear sentence.
 * `source` is only used in messages.
 */
export function checkSettings(raw: unknown, env: Env = process.env, source = 'the settings'): Settings {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new SettingsError(`${source} must be one JSON object, like brain/settings.example.json.`);
  }
  const given = raw as Record<string, unknown>;
  for (const key of Object.keys(given)) {
    if (!(key in DEFAULTS)) {
      throw new SettingsError(`Unknown setting "${key}" in ${source}. The settings are: ${Object.keys(DEFAULTS).join(', ')}.`);
    }
  }
  const s: Settings = { ...DEFAULTS, ...(given as Partial<Settings>) };

  if (s.brain !== 'claude-code' && s.brain !== 'fake') {
    throw new SettingsError(`The setting "brain" must be "claude-code" or "fake", not ${JSON.stringify(s.brain)}.`);
  }
  if (s.thinking !== 'off' && s.thinking !== 'default') {
    throw new SettingsError(`The setting "thinking" must be "off" or "default", not ${JSON.stringify(s.thinking)}.`);
  }
  if (typeof s.model !== 'string' || !/^[A-Za-z0-9._:\-[\]]{1,80}$/.test(s.model)) {
    throw new SettingsError('The setting "model" must be a model name, for example "claude-sonnet-5".');
  }
  if (typeof s.host !== 'string' || !s.host.trim() || /\s/.test(s.host)) {
    throw new SettingsError('The setting "host" must be one address of this Mac, for example "127.0.0.1".');
  }
  // The spellings that are addresses as written. The rest ("0", "0x0") are caught before the brain listens.
  if (s.host === '*' || isEveryNetwork(s.host.replace(/^\[(.*)\]$/, '$1'))) throw new SettingsError(everyNetworkSentence(s.host));
  if (!isWholeNumber(s.port, 0, 65535)) {
    throw new SettingsError('The setting "port" must be a whole number from 0 to 65535.');
  }
  if (typeof s.idleMinutes !== 'number' || !Number.isFinite(s.idleMinutes) || s.idleMinutes <= 0 || s.idleMinutes > 24 * 60) {
    throw new SettingsError('The setting "idleMinutes" must be a number of minutes above 0, at most 1440.');
  }
  if (!isWholeNumber(s.rotateAfterPictures, 1, 1000)) {
    throw new SettingsError('The setting "rotateAfterPictures" must be a whole number from 1 to 1000.');
  }
  if (!isWholeNumber(s.maxSessions, 1, 8)) {
    throw new SettingsError('The setting "maxSessions" must be a whole number from 1 to 8.');
  }
  if (typeof s.claudePath !== 'string' || !s.claudePath.trim()) {
    throw new SettingsError('The setting "claudePath" must be the name or the path of the Claude Code program.');
  }
  if (!Array.isArray(s.primeFiles) || s.primeFiles.some((f) => typeof f !== 'string' || !f.trim())) {
    throw new SettingsError('The setting "primeFiles" must be a list of file names inside the knowledge folder.');
  }
  if (typeof s.knowledgeDir !== 'string') {
    throw new SettingsError('The setting "knowledgeDir" must be the path of the folder with the notes.');
  }
  if (typeof s.benchLog !== 'string') {
    throw new SettingsError('The setting "benchLog" must be the name of a folder inside the knowledge folder, or "" to keep nothing.');
  }
  if (!(PICTURES as readonly unknown[]).includes(s.benchLogPictures)) {
    throw new SettingsError(`The setting "benchLogPictures" must be "all", "records" or "none", not ${JSON.stringify(s.benchLogPictures)}.`);
  }

  // The lighter checks. They are also how "npm run pair", the desk client and the login service's status read
  // the file, which need only the address: a bench log is not looked at here, and the fake brain keeps none.
  if (s.brain === 'fake') return { ...s, primeFiles: [...s.primeFiles] };

  // Everything below is only needed by the brain that runs Claude Code.
  if (!s.knowledgeDir.trim()) {
    throw new SettingsError(`The setting "knowledgeDir" is missing in ${source}. It is the folder with the notes.`);
  }
  const knowledgeDir = resolve(expandHome(s.knowledgeDir.trim(), env));
  let isDir = false;
  try {
    isDir = statSync(knowledgeDir).isDirectory();
  } catch {
    isDir = false;
  }
  if (!isDir) throw new SettingsError(`The knowledge folder does not exist or is not a folder: ${knowledgeDir}`);
  // Claude Code can read everything in the notes folder, and loads settings from it.
  if (isInside(env.HOME || homedir(), knowledgeDir)) {
    throw new SettingsError(
      `The knowledge folder ${knowledgeDir} is your home folder, or holds it. Claude Code could then read everything in it. Set "knowledgeDir" to the folder with the notes.`,
    );
  }
  const notesSettings = notesSettingsFile(knowledgeDir);
  if (notesSettings) {
    throw new SettingsError(
      `The knowledge folder holds a Claude Code settings file: ${notesSettings}. Claude Code would load it, and it can run commands and change the sign-in. Remove it. Settings of your own for that folder belong in .claude/settings.local.json, which the brain's Claude Code does not load.`,
    );
  }

  const primeFiles: string[] = [];
  for (const file of s.primeFiles) {
    const relative = normalize(file.trim());
    if (isAbsolute(relative) || relative === '..' || relative.startsWith(`..${sep}`) || /[\n\r,[\]]/.test(relative)) {
      throw new SettingsError(`The prime file ${JSON.stringify(file)} must be a plain path inside the knowledge folder.`);
    }
    let isFile = false;
    try {
      isFile = statSync(join(knowledgeDir, relative)).isFile();
    } catch {
      isFile = false;
    }
    if (!isFile) throw new SettingsError(`The prime file ${JSON.stringify(file)} was not found in the knowledge folder.`);
    primeFiles.push(relative);
  }

  const benchLog = checkBenchLog(s.benchLog, knowledgeDir);

  const claudePath = findProgram(s.claudePath.trim(), env);
  if (!claudePath) {
    throw new SettingsError(
      `Claude Code was not found (claudePath is ${JSON.stringify(s.claudePath)}). Install Claude Code, or set "claudePath" to its full path.`,
    );
  }
  return { ...s, knowledgeDir, primeFiles, claudePath, benchLog };
}

/**
 * The bench log's folder, as a plain path inside the knowledge folder, or "" when the log is off. Inside, so the
 * guide can read the log back; a folder of its own, never the notes folder itself or Claude Code's folder; and
 * a name the priming line can carry.
 */
function checkBenchLog(raw: string, knowledgeDir: string): string {
  if (!raw.trim()) return '';
  const folder = normalize(raw.trim()).replace(/[/\\]+$/, '');
  const first = folder.split(sep)[0];
  if (
    isAbsolute(folder) ||
    folder === '.' ||
    folder === '..' ||
    folder.startsWith(`..${sep}`) ||
    first === '.claude' ||
    /[\n\r,[\]]/.test(folder)
  ) {
    throw new SettingsError(
      `The setting "benchLog" must be the name of a folder inside the knowledge folder, for example "bench-log", not ${JSON.stringify(raw)}.`,
    );
  }
  const full = join(knowledgeDir, folder);
  if (existsSync(full)) {
    let isDir = false;
    try {
      isDir = statSync(full).isDirectory();
    } catch {
      isDir = false;
    }
    if (!isDir) throw new SettingsError(`The bench log folder is not a folder: ${full}`);
    // A link that leads out of the notes would put the log where the guide cannot read it back.
    if (!isInside(full, knowledgeDir) || realPath(full) === realPath(knowledgeDir)) {
      throw new SettingsError(`The bench log folder ${full} leads out of the knowledge folder. Name a folder inside it.`);
    }
  }
  return folder;
}

export interface LoadOptions {
  /** The settings file. Default: SPOTTER_CONFIG, or ~/.config/bench-spotter/brain.json. */
  file?: string;
  env?: Env;
  /** Values from the command line. They win over the file. */
  overrides?: Partial<Settings>;
}

/** Reads the settings file, lays the command line's values over it and checks the result. */
export function loadSettings(options: LoadOptions = {}): Settings {
  const env = options.env ?? process.env;
  const file = options.file ?? settingsPath(env);
  let fromFile: Record<string, unknown> = {};
  if (existsSync(file)) {
    let text: string;
    try {
      text = readFileSync(file, 'utf8');
    } catch {
      throw new SettingsError(`The settings file could not be read: ${file}`);
    }
    try {
      fromFile = JSON.parse(text) as Record<string, unknown>;
    } catch {
      throw new SettingsError(`The settings file is not valid JSON: ${file}`);
    }
    if (fromFile === null || typeof fromFile !== 'object' || Array.isArray(fromFile)) {
      throw new SettingsError(`The settings file must hold one JSON object, like brain/settings.example.json: ${file}`);
    }
  } else if ((options.overrides?.brain ?? DEFAULTS.brain) !== 'fake') {
    throw new SettingsError(
      `There is no settings file at ${file}. Copy brain/settings.example.json there and set "knowledgeDir" to the folder with your notes.`,
    );
  }
  const settings = checkSettings({ ...fromFile, ...(options.overrides ?? {}) }, env, `the settings file ${file}`);
  if (settings.brain !== 'fake' && isInside(dirname(resolve(file)), settings.knowledgeDir)) {
    throw new SettingsError(
      `The settings file ${file} is inside the knowledge folder, and the token sits beside it. Claude Code can read everything in that folder. Keep the settings somewhere else.`,
    );
  }
  return settings;
}

/** The address the app is given. */
export function brainUrl(settings: Pick<Settings, 'host' | 'port'>): string {
  const host = settings.host.includes(':') && !settings.host.startsWith('[') ? `[${settings.host}]` : settings.host;
  return `http://${host}:${settings.port}`;
}
