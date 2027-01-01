import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { after, describe, it } from 'node:test';
import { LABEL, agentFile, agentPlist, install, logFile, readAgentState, remove, searchPath, status } from '../src/service.ts';
import type { Health, ServiceDeps } from '../src/service.ts';
import { tokenPath } from '../src/settings.ts';
import { loadOrCreateToken } from '../src/token.ts';
import { BRAIN_DIR, STAND_IN, cleanUp, knowledgeDir, tempDir } from './support/helpers.ts';

after(cleanUp);

/** A settings file for Claude Code (the stand-in), with its token beside it, in a folder of its own. */
function settingsFile(extra: Record<string, unknown> = {}, withToken = true): string {
  const file = join(tempDir('config'), 'brain.json');
  writeFileSync(file, JSON.stringify({ knowledgeDir: knowledgeDir(), claudePath: STAND_IN, host: '127.0.0.1', port: 18791, ...extra }));
  if (withToken) loadOrCreateToken(tokenPath(file));
  return file;
}

interface Made {
  deps: ServiceDeps;
  calls: string[][];
  printed: string[];
  healthAsked: Array<{ url: string; token: string }>;
}

function fakeDeps(options: { portFree?: boolean; health?: Health | null; printed?: string; env?: Record<string, string> } = {}): Made {
  const calls: string[][] = [];
  const printed: string[] = [];
  const healthAsked: Array<{ url: string; token: string }> = [];
  const deps: ServiceDeps = {
    launchctl: async (args) => {
      calls.push(args);
      if (args[0] === 'print') return options.printed === undefined ? { code: 113, out: 'Could not find service' } : { code: 0, out: options.printed };
      return { code: 0, out: '' };
    },
    portFree: async () => options.portFree ?? true,
    health: async (url, token) => {
      healthAsked.push({ url, token });
      return options.health === undefined ? { status: 200, signedIn: true } : options.health;
    },
    print: (line) => printed.push(line),
    sleep: async () => {},
    home: tempDir('home'),
    uid: 501,
    env: { PATH: process.env.PATH ?? '/usr/bin:/bin', ...options.env },
    waitMs: { port: 500, health: 500 },
  };
  return { deps, calls, printed, healthAsked };
}

const PLIST = {
  node: '/opt/homebrew/bin/node',
  main: '/Users/someone/bench-spotter/brain/src/main.ts',
  config: '/Users/someone/.config/bench-spotter/brain.json',
  log: '/Users/someone/.config/bench-spotter/brain.log',
  path: ['/Users/someone/.local/bin', '/opt/homebrew/bin', '/usr/bin', '/bin'],
};

describe('the login service file', () => {
  it('starts Node on the entry file with the settings file named, in the brain folder', () => {
    const text = agentPlist(PLIST);
    assert.match(text, new RegExp(`<key>Label</key>\\s*<string>${LABEL.replace(/\./g, '\\.')}</string>`));
    assert.match(
      text,
      /<string>\/opt\/homebrew\/bin\/node<\/string>\s*<string>\/Users\/someone\/bench-spotter\/brain\/src\/main\.ts<\/string>\s*<string>--config<\/string>\s*<string>\/Users\/someone\/\.config\/bench-spotter\/brain\.json<\/string>/,
    );
    assert.match(text, /<key>WorkingDirectory<\/key>\s*<string>\/Users\/someone\/bench-spotter\/brain<\/string>/);
    assert.match(text, /<key>PATH<\/key>\s*<string>\/Users\/someone\/\.local\/bin:\/opt\/homebrew\/bin:\/usr\/bin:\/bin<\/string>/);
  });

  it('is started at login and again after a stop with an error, not after a stop that was asked for', () => {
    const text = agentPlist(PLIST);
    assert.match(text, /<key>RunAtLoad<\/key>\s*<true\/>/);
    assert.match(text, /<key>KeepAlive<\/key>\s*<dict>\s*<key>SuccessfulExit<\/key>\s*<false\/>\s*<\/dict>/);
    assert.match(text, /<key>ThrottleInterval<\/key>\s*<integer>30<\/integer>/);
  });

  it('writes its output to the log, and sets no variable but the search path', () => {
    const text = agentPlist(PLIST);
    assert.match(text, /<key>StandardOutPath<\/key>\s*<string>\/Users\/someone\/\.config\/bench-spotter\/brain\.log<\/string>/);
    assert.match(text, /<key>StandardErrorPath<\/key>\s*<string>\/Users\/someone\/\.config\/bench-spotter\/brain\.log<\/string>/);
    const variables = /<key>EnvironmentVariables<\/key>\s*<dict>([\s\S]*?)<\/dict>/.exec(text)?.[1] ?? '';
    assert.deepEqual([...variables.matchAll(/<key>([^<]+)<\/key>/g)].map((m) => m[1]), ['PATH']);
    assert.doesNotMatch(text, /ANTHROPIC/);
  });

  it('escapes what XML would misread', () => {
    const text = agentPlist({ ...PLIST, config: '/tmp/a&b/<c>.json' });
    assert.ok(text.includes('<string>/tmp/a&amp;b/&lt;c&gt;.json</string>'));
  });

  it('is a property list macOS reads', { skip: process.platform !== 'darwin' }, () => {
    const file = join(tempDir('plist'), 'agent.plist');
    writeFileSync(file, agentPlist(PLIST));
    const lint = spawnSync('/usr/bin/plutil', ['-lint', file], { encoding: 'utf8' });
    assert.equal(lint.status, 0, lint.stdout + lint.stderr);
  });

  it('searches the folders of Node and Claude Code first, then the system folders, each once', () => {
    assert.deepEqual(searchPath(['/a/bin/claude', '/b/bin/node', '/usr/bin/tool']), ['/a/bin', '/b/bin', '/usr/bin', '/bin', '/usr/sbin', '/sbin']);
  });

  it('lives with the other login agents of this user, and its log beside the settings', () => {
    assert.equal(agentFile('/Users/someone'), `/Users/someone/Library/LaunchAgents/${LABEL}.plist`);
    assert.equal(logFile('/x/y/brain.json'), '/x/y/brain.log');
  });
});

describe('what launchd says about the service', () => {
  it('is read for its state, process number and last exit code only', () => {
    const printed = `gui/501/${LABEL} = {\n\tactive count = 1\n\tpath = /somewhere\n\tstate = running\n\n\tprogram = /opt/homebrew/bin/node\n\targuments = {\n\t\tnode\n\t}\n\tpid = 4321\n\tlast exit code = (never exited)\n}`;
    assert.deepEqual(readAgentState(printed), { running: true, pid: 4321, lastExit: '(never exited)' });
    assert.deepEqual(readAgentState('\tstate = not running\n\tlast exit code = 1\n'), { running: false, pid: undefined, lastExit: '1' });
  });
});

describe('npm run service -- install', () => {
  it('stops an agent already there, writes the file, hands it to launchd and checks that the brain answers', async () => {
    const file = settingsFile();
    const made = fakeDeps();
    await install({ file, brainDir: BRAIN_DIR }, made.deps);

    const agent = agentFile(made.deps.home);
    assert.deepEqual(made.calls, [
      ['bootout', `gui/501/${LABEL}`],
      ['bootstrap', 'gui/501', agent],
    ]);
    assert.equal(statSync(agent).mode & 0o777, 0o644);
    const text = readFileSync(agent, 'utf8');
    assert.ok(text.includes(`<string>${join(BRAIN_DIR, 'src', 'main.ts')}</string>`));
    assert.ok(text.includes(`<string>${file}</string>`));
    assert.ok(text.includes(dirname(STAND_IN)), 'the folder of Claude Code is on the search path');
    const token = readFileSync(tokenPath(file), 'utf8').trim();
    assert.ok(!text.includes(token), 'the token is not in the file');

    assert.equal(made.healthAsked.length, 1);
    assert.equal(made.healthAsked[0].url, 'http://127.0.0.1:18791');
    assert.match(made.printed.join('\n'), /now a login service/);
    assert.match(made.printed.join('\n'), /The brain answers \(200\)\. Claude Code is signed in\./);
    assert.ok(!made.printed.join('\n').includes(token), 'the token is not printed');
  });

  it('carries nothing over from the shell, not even an API key set there', async () => {
    const file = settingsFile();
    const made = fakeDeps({ env: { ANTHROPIC_API_KEY: 'sk-made-up-for-the-test' } });
    await install({ file, brainDir: BRAIN_DIR }, made.deps);
    const text = readFileSync(agentFile(made.deps.home), 'utf8');
    assert.doesNotMatch(text, /ANTHROPIC|sk-made-up/);
  });

  it('refuses while something else holds the port, such as a brain started by hand, and writes nothing', async () => {
    const file = settingsFile();
    const made = fakeDeps({ portFree: false });
    await assert.rejects(install({ file, brainDir: BRAIN_DIR }, made.deps), /Something already listens on 127\.0\.0\.1:18791/);
    assert.equal(existsSync(agentFile(made.deps.home)), false);
    assert.deepEqual(made.calls, [['bootout', `gui/501/${LABEL}`]]);
  });

  it('refuses before the first start made a token', async () => {
    const made = fakeDeps();
    await assert.rejects(install({ file: settingsFile({}, false), brainDir: BRAIN_DIR }, made.deps), /no token yet/);
    assert.deepEqual(made.calls, []);
  });

  it('refuses settings that npm start would refuse', async () => {
    const made = fakeDeps();
    await assert.rejects(install({ file: settingsFile({ knowledgeDir: '/nowhere/at/all' }), brainDir: BRAIN_DIR }, made.deps), /does not exist/);
    assert.deepEqual(made.calls, []);
  });

  it('says so when the brain does not answer, or Claude Code is not signed in', async () => {
    const silent = fakeDeps({ health: null });
    await install({ file: settingsFile(), brainDir: BRAIN_DIR }, silent.deps);
    assert.match(silent.printed.join('\n'), /The brain does not answer\./);

    const signedOut = fakeDeps({ health: { status: 200, signedIn: false } });
    await install({ file: settingsFile(), brainDir: BRAIN_DIR }, signedOut.deps);
    assert.match(signedOut.printed.join('\n'), /Claude Code is NOT signed in/);
  });
});

describe('npm run service -- remove and status', () => {
  it('remove stops the agent and deletes its file', async () => {
    const file = settingsFile();
    const made = fakeDeps();
    await install({ file, brainDir: BRAIN_DIR }, made.deps);
    made.calls.length = 0;
    made.printed.length = 0;
    await remove({ file, brainDir: BRAIN_DIR }, made.deps);
    assert.deepEqual(made.calls, [['bootout', `gui/501/${LABEL}`]]);
    assert.equal(existsSync(agentFile(made.deps.home)), false);
    assert.match(made.printed.join('\n'), /stopped and removed/);

    made.printed.length = 0;
    await remove({ file, brainDir: BRAIN_DIR }, made.deps);
    assert.match(made.printed.join('\n'), /There was no login service/);
  });

  it('status says when there is no service', async () => {
    const made = fakeDeps();
    await status({ file: settingsFile(), brainDir: BRAIN_DIR }, made.deps);
    assert.match(made.printed.join('\n'), /No login service/);
    assert.deepEqual(made.calls, []);
  });

  it('status gives the state, the process number and whether the brain answers, nothing of the arguments', async () => {
    const file = settingsFile();
    const made = fakeDeps({ printed: `\tstate = running\n\targuments = {\n\t\t--config\n\t\t${file}\n\t}\n\tpid = 777\n\tlast exit code = (never exited)\n` });
    await install({ file, brainDir: BRAIN_DIR }, made.deps);
    made.printed.length = 0;
    await status({ file, brainDir: BRAIN_DIR }, made.deps);
    const said = made.printed.join('\n');
    assert.match(said, /The login service is running \(process 777\)\./);
    assert.match(said, /The brain answers \(200\)/);
    assert.ok(!said.includes(file), 'the arguments are not printed');
  });
});
