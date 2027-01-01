// npm run service -- install | remove | status
//
// Runs the brain as a login service of this Mac: a launchd agent that starts the brain when you log in and starts
// it again when it stops by itself. `npm start` in a Terminal window stays the way to try things out.
//
// The agent's file is ~/Library/LaunchAgents/local.bench-spotter.brain.plist. It names Node, the brain's entry
// file, the settings file, the log file and the folders where Node and Claude Code are found. It holds no token
// and no key: the brain reads its token from the file beside the settings, as it always does. launchd passes on
// nothing from the shell, so an ANTHROPIC_API_KEY set in a terminal cannot reach the service.
//
// Nothing here prints the token, and `status` prints only the state, the process number and the last exit code
// of the agent, never its arguments or its environment.

import { execFile } from 'node:child_process';
import { existsSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { parseArgs } from 'node:util';
import { brainUrl, findProgram, loadSettings, settingsPath, tokenPath } from './settings.ts';
import { readToken } from './token.ts';

type Env = Record<string, string | undefined>;

/** The agent's name in launchd. */
export const LABEL = 'local.bench-spotter.brain';

/** Folders every Mac has. The service's search path ends with them. */
const SYSTEM_PATH = ['/usr/bin', '/bin', '/usr/sbin', '/sbin'];

/** The agent's file: a launchd agent of this user, started at login. */
export function agentFile(home: string): string {
  return join(home, 'Library', 'LaunchAgents', `${LABEL}.plist`);
}

/** The log sits beside the settings file, like the token. The brain writes no words from a session to it. */
export function logFile(settingsFile: string): string {
  return join(dirname(settingsFile), 'brain.log');
}

/**
 * The search path of the service: the folders of the programs it needs, then the system folders. launchd starts
 * an agent with only the system folders, where neither Node nor Claude Code is found.
 */
export function searchPath(programs: string[]): string[] {
  const folders = [...programs.map((program) => dirname(program)), ...SYSTEM_PATH];
  return folders.filter((folder, at) => folders.indexOf(folder) === at);
}

function xml(text: string): string {
  return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

export interface AgentOptions {
  /** Node. A link that stays put when Node is updated (/opt/homebrew/bin/node), not a versioned folder. */
  node: string;
  /** The brain's entry file, src/main.ts. */
  main: string;
  /** The settings file. Named on the command line, so SPOTTER_CONFIG in a shell does not matter. */
  config: string;
  log: string;
  path: string[];
}

/** The agent's file. */
export function agentPlist(options: AgentOptions): string {
  const args = [options.node, options.main, '--config', options.config];
  const lines = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
    '<plist version="1.0">',
    '<dict>',
    '  <key>Label</key>',
    `  <string>${LABEL}</string>`,
    '  <key>ProgramArguments</key>',
    '  <array>',
    ...args.map((arg) => `    <string>${xml(arg)}</string>`),
    '  </array>',
    '  <key>WorkingDirectory</key>',
    `  <string>${xml(dirname(dirname(options.main)))}</string>`,
    '  <key>EnvironmentVariables</key>',
    '  <dict>',
    '    <key>PATH</key>',
    `    <string>${xml(options.path.join(':'))}</string>`,
    '  </dict>',
    // Started at login, and again when it stops with an error. A stop asked for (Ctrl-C, "remove") is left alone.
    '  <key>RunAtLoad</key>',
    '  <true/>',
    '  <key>KeepAlive</key>',
    '  <dict>',
    '    <key>SuccessfulExit</key>',
    '    <false/>',
    '  </dict>',
    // A brain that cannot start (a settings mistake) is tried again every half minute, not every ten seconds.
    '  <key>ThrottleInterval</key>',
    '  <integer>30</integer>',
    // The wearer waits for every answer: the service is not to be slowed down as background work.
    '  <key>ProcessType</key>',
    '  <string>Interactive</string>',
    '  <key>StandardOutPath</key>',
    `  <string>${xml(options.log)}</string>`,
    '  <key>StandardErrorPath</key>',
    `  <string>${xml(options.log)}</string>`,
    '</dict>',
    '</plist>',
    '',
  ];
  return lines.join('\n');
}

export interface AgentState {
  running: boolean;
  pid?: number;
  lastExit?: string;
}

/** Reads the three lines that matter from `launchctl print`. Nothing else of its output is kept or shown. */
export function readAgentState(printed: string): AgentState {
  const state = /^\s*state = (.+)$/m.exec(printed)?.[1]?.trim();
  const pid = /^\s*pid = (\d+)$/m.exec(printed)?.[1];
  const lastExit = /^\s*last exit code = (.+)$/m.exec(printed)?.[1]?.trim();
  return { running: state === 'running', pid: pid ? Number(pid) : undefined, lastExit };
}

export interface Health {
  status: number;
  signedIn?: boolean;
}

export interface ServiceDeps {
  /** Runs launchctl. Its output is read here and never printed whole. */
  launchctl: (args: string[]) => Promise<{ code: number; out: string }>;
  portFree: (host: string, port: number) => Promise<boolean>;
  health: (url: string, token: string) => Promise<Health | null>;
  print: (line: string) => void;
  sleep: (ms: number) => Promise<void>;
  home: string;
  uid: number;
  env: Env;
  /** How long to wait for the port to be let go, and for the new service to answer. */
  waitMs?: { port: number; health: number };
}

export interface ServiceOptions {
  /** The settings file. The token and the log sit beside it. */
  file: string;
  /** The brain's folder, with src/main.ts in it. */
  brainDir: string;
}

function domain(deps: ServiceDeps): string {
  return `gui/${deps.uid}`;
}

async function waitFor(check: () => Promise<boolean>, totalMs: number, deps: ServiceDeps): Promise<boolean> {
  for (let waited = 0; ; waited += 250) {
    if (await check()) return true;
    if (waited >= totalMs) return false;
    await deps.sleep(250);
  }
}

function healthLine(health: Health | null): string {
  if (!health) return 'The brain does not answer.';
  if (health.status !== 200) return `The brain answers with status ${health.status}.`;
  const signedIn = health.signedIn === undefined ? '' : health.signedIn ? ' Claude Code is signed in.' : ' Claude Code is NOT signed in: run "claude" once in a terminal and sign in.';
  return `The brain answers (200).${signedIn}`;
}

async function checkHealth(options: ServiceOptions, url: string, deps: ServiceDeps): Promise<Health | null> {
  const token = readToken(tokenPath(options.file));
  if (!token) return null;
  return deps.health(url, token);
}

/** Puts the agent in place and starts it. An agent that is already there is replaced. */
export async function install(options: ServiceOptions, deps: ServiceDeps): Promise<void> {
  // The same checks as `npm start`: a settings mistake shows here, not as a service that keeps failing.
  const settings = loadSettings({ file: options.file, env: deps.env });
  if (!readToken(tokenPath(options.file))) {
    throw new Error('There is no token yet. Run "npm start" once (Ctrl-C when it is up), then "npm run pair", then this again.');
  }
  const node = findProgram('node', deps.env) ?? process.execPath;
  const main = join(options.brainDir, 'src', 'main.ts');
  if (!existsSync(main)) throw new Error(`The brain's entry file is not where it should be (${main}).`);
  const programs = settings.brain === 'claude-code' ? [settings.claudePath, node] : [node];

  // An agent already loaded is stopped first, so it lets go of the port.
  await deps.launchctl(['bootout', `${domain(deps)}/${LABEL}`]);
  const free = await waitFor(() => deps.portFree(settings.host, settings.port), deps.waitMs?.port ?? 5000, deps);
  if (!free) {
    throw new Error(
      `Something already listens on ${settings.host}:${settings.port}. If it is a brain started by hand, stop it first ` +
        `(Ctrl-C in its window, or kill $(lsof -nP -iTCP:${settings.port} -sTCP:LISTEN -t)), then run this again.`,
    );
  }

  const file = agentFile(deps.home);
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(
    file,
    agentPlist({ node, main, config: resolve(options.file), log: logFile(options.file), path: searchPath(programs) }),
    { mode: 0o644 },
  );
  const loaded = await deps.launchctl(['bootstrap', domain(deps), file]);
  if (loaded.code !== 0) throw new Error(`launchd did not take the service (launchctl exit code ${loaded.code}).`);

  deps.print(`The brain is now a login service of this Mac (${LABEL}).`);
  deps.print('It starts when you log in, and again if it stops with an error.');
  const url = brainUrl(settings);
  let health: Health | null = null;
  await waitFor(async () => (health = await checkHealth(options, url, deps))?.status === 200, deps.waitMs?.health ?? 20000, deps);
  deps.print(healthLine(health));
  deps.print(`Its log: ${logFile(options.file)}`);
  deps.print('macOS may show a note that a background item was added. To stop the service: npm run service -- remove');
}

/** Stops the agent and removes its file. */
export async function remove(options: ServiceOptions, deps: ServiceDeps): Promise<void> {
  const file = agentFile(deps.home);
  const was = existsSync(file);
  await deps.launchctl(['bootout', `${domain(deps)}/${LABEL}`]);
  rmSync(file, { force: true });
  deps.print(was ? 'The login service is stopped and removed. Start the brain by hand with "npm start".' : 'There was no login service.');
  void options;
}

/** Says whether the agent is in place and running, and whether the brain answers. */
export async function status(options: ServiceOptions, deps: ServiceDeps): Promise<void> {
  const file = agentFile(deps.home);
  if (!existsSync(file)) {
    deps.print('No login service. Put it in place with: npm run service -- install');
    return;
  }
  const printed = await deps.launchctl(['print', `${domain(deps)}/${LABEL}`]);
  if (printed.code !== 0) {
    deps.print('The login service file is there, but launchd has not loaded it. Run: npm run service -- install');
    return;
  }
  const state = readAgentState(printed.out);
  const exit = state.lastExit && state.lastExit !== '(never exited)' ? `, last exit code ${state.lastExit}` : '';
  deps.print(state.running ? `The login service is running (process ${state.pid ?? 'unknown'}${exit}).` : `The login service is loaded but not running${exit}.`);
  const settings = loadSettings({ file: options.file, env: deps.env, overrides: { brain: 'fake' } });
  deps.print(healthLine(await checkHealth(options, brainUrl(settings), deps)));
}

// The real parts, for the command line.

function runLaunchctl(args: string[]): Promise<{ code: number; out: string }> {
  return new Promise((done) => {
    execFile('/bin/launchctl', args, { encoding: 'utf8' }, (error, stdout, stderr) => {
      const code = error ? (typeof error.code === 'number' ? error.code : 1) : 0;
      done({ code, out: `${stdout}${stderr}` });
    });
  });
}

function portFree(host: string, port: number): Promise<boolean> {
  return new Promise((done) => {
    const server = createServer();
    server.once('error', () => done(false));
    server.listen(port, host, () => server.close(() => done(true)));
  });
}

async function health(url: string, token: string): Promise<Health | null> {
  try {
    const response = await fetch(`${url}/health`, { headers: { authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(3000) });
    const body = (await response.json().catch(() => ({}))) as { signedIn?: unknown };
    return { status: response.status, signedIn: typeof body.signedIn === 'boolean' ? body.signedIn : undefined };
  } catch {
    return null;
  }
}

const HELP = `npm run service -- install   start the brain at login, and again if it stops with an error
npm run service -- remove    stop that and remove it
npm run service -- status    is it running, and does the brain answer
Add -- --config <file> for another settings file. See docs/brain.md.`;

async function main(): Promise<void> {
  const { values, positionals } = parseArgs({
    allowPositionals: true,
    options: { config: { type: 'string' }, help: { type: 'boolean', short: 'h' } },
  });
  const command = positionals[0];
  if (values.help || !command || !['install', 'remove', 'status'].includes(command)) {
    console.log(HELP);
    if (!values.help) process.exitCode = 1;
    return;
  }
  if (process.platform !== 'darwin') throw new Error('The login service is for macOS. Elsewhere, start the brain with "npm start".');
  const deps: ServiceDeps = {
    launchctl: runLaunchctl,
    portFree,
    health,
    print: (line) => console.log(line),
    sleep: (ms) => new Promise((done) => setTimeout(done, ms)),
    home: process.env.HOME || homedir(),
    uid: process.getuid?.() ?? 0,
    env: process.env,
  };
  const options = { file: values.config ? resolve(values.config) : settingsPath(), brainDir: join(import.meta.dirname, '..') };
  if (command === 'install') await install(options, deps);
  else if (command === 'remove') await remove(options, deps);
  else await status(options, deps);
}

if (import.meta.main) {
  main().catch((error) => {
    console.error((error as Error).message);
    process.exit(1);
  });
}
