// The brain started as a real program: npm start, npm run fake, and the sentences it stops with.

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import type { ChildProcess } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { after, describe, it } from 'node:test';
import { BrainClient } from '../src/desk/client.ts';
import { BRAIN_DIR, STAND_IN, ask, cleanUp, fakeJpeg, knowledgeDir, listing, spoken, startService, tempDir, waitFor } from './support/helpers.ts';

const children: ChildProcess[] = [];
after(() => {
  for (const child of children) child.kill('SIGKILL');
  cleanUp();
});

interface Started {
  child: ChildProcess;
  /** Everything printed so far, both streams. */
  output: () => string;
  /** Resolves with the address once the brain says it is listening. */
  url: Promise<string>;
  exit: Promise<number | null>;
}

function start(args: string[], env: Record<string, string | undefined>): Started {
  const child = spawn(process.execPath, [join(BRAIN_DIR, 'src', 'main.ts'), ...args], { env: { PATH: process.env.PATH, ...env }, stdio: ['ignore', 'pipe', 'pipe'] });
  children.push(child);
  let text = '';
  let found: (url: string) => void = () => {};
  const url = new Promise<string>((resolve) => {
    found = resolve;
  });
  const onData = (chunk: Buffer) => {
    text += chunk.toString('utf8');
    const match = /is listening on (http:\/\/\S+)/.exec(text);
    if (match) found(match[1]);
  };
  child.stdout?.on('data', onData);
  child.stderr?.on('data', onData);
  const exit = new Promise<number | null>((resolve) => child.on('close', (code) => resolve(code)));
  return { child, output: () => text, url, exit };
}

/** The exit code of a brain that should refuse to start. One that starts after all is stopped, and the test fails. */
async function refusedToStart(brain: Started): Promise<number | null | 'it started'> {
  const started = brain.url.then(() => {
    brain.child.kill('SIGKILL');
    return 'it started' as const;
  });
  return Promise.race([brain.exit, started]);
}

describe('npm run fake: the fake brain for the app\'s tests', () => {
  it('starts on a given port with a given token, reads no file and writes none', async () => {
    const home = tempDir('home');
    const token = 'app-test-token-0123456789';
    const brain = start(['--fake', '--port', '0', '--token', token], { HOME: home });
    const url = await brain.url;
    assert.match(url, /^http:\/\/127\.0\.0\.1:\d+$/);

    const health = await fetch(`${url}/health`, { headers: { Authorization: `Bearer ${token}` } });
    assert.equal(health.status, 200);
    assert.deepEqual(Object.keys((await health.json()) as object).sort(), ['benchLog', 'brain', 'model', 'signedIn', 'version']);
    assert.equal((await fetch(`${url}/health`)).status, 401);

    brain.child.kill('SIGTERM');
    assert.equal(await brain.exit, 0);
    assert.deepEqual(listing(home), [], 'nothing was written in the home folder');
    assert.ok(!brain.output().includes(token), 'the token is not printed');
  });

  it('insists on a token', async () => {
    const brain = start(['--fake', '--port', '0'], { HOME: tempDir('home') });
    assert.equal(await brain.exit, 1);
    assert.match(brain.output(), /--fake needs --token/);
  });
});

describe('npm start', () => {
  function config(settings: Record<string, unknown>): { home: string; file: string } {
    const home = tempDir('home');
    const dir = tempDir('config');
    const file = join(dir, 'brain.json');
    writeFileSync(file, JSON.stringify(settings));
    return { home, file };
  }

  it('makes the token on first start, mode 600, and never prints it', async () => {
    const { home, file } = config({ knowledgeDir: knowledgeDir(), claudePath: STAND_IN, port: 0 });
    const brain = start([], { HOME: home, SPOTTER_CONFIG: file });
    const url = await brain.url;
    const tokenFile = join(file, '..', 'token');
    assert.ok(existsSync(tokenFile));
    assert.equal(statSync(tokenFile).mode & 0o777, 0o600);
    const token = readFileSync(tokenFile, 'utf8').trim();
    assert.match(token, /^[0-9a-f]{64}$/);
    await waitFor(() => /A new token was made\. Run "npm run pair"/.test(brain.output()));
    assert.match(brain.output(), /claude-code, model claude-sonnet-5, thinking off/);
    await waitFor(() => /Only this Mac can reach it/.test(brain.output()));
    assert.doesNotMatch(brain.output(), /not encrypted/, 'nothing leaves the Mac on this address');

    const health = (await (await fetch(`${url}/health`, { headers: { Authorization: `Bearer ${token}` } })).json()) as Record<string, unknown>;
    assert.deepEqual({ brain: health.brain, model: health.model, signedIn: health.signedIn }, { brain: 'claude-code', model: 'claude-sonnet-5', signedIn: true });

    brain.child.kill('SIGINT');
    assert.equal(await brain.exit, 0);
    assert.ok(!brain.output().includes(token), 'the token is never printed');
    assert.deepEqual(listing(home), [], 'the real settings folder in the home folder is not touched');
  });

  it('refuses to start next to an API key, before anything is made', async () => {
    for (const name of ['ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN']) {
      const { home, file } = config({ knowledgeDir: knowledgeDir(), claudePath: STAND_IN, port: 0 });
      const brain = start([], { HOME: home, SPOTTER_CONFIG: file, [name]: 'sk-made-up-for-this-test' });
      assert.equal(await brain.exit, 1);
      assert.match(brain.output(), new RegExp(`${name} is set in the brain's environment`));
      assert.ok(!brain.output().includes('sk-made-up-for-this-test'), 'the key is not printed');
      assert.equal(existsSync(join(file, '..', 'token')), false, 'no token was made');
    }
  });

  it('refuses a settings file inside a git checkout and writes no token', async () => {
    const checkout = tempDir('checkout');
    mkdirSync(join(checkout, '.git'));
    mkdirSync(join(checkout, 'brain'));
    const file = join(checkout, 'brain', 'brain.local.json');
    writeFileSync(file, JSON.stringify({ brain: 'fake', port: 0 }));
    const brain = start(['--config', file], { HOME: tempDir('home') });
    assert.equal(await refusedToStart(brain), 1);
    assert.match(brain.output(), /Keep the settings file outside a git checkout: the token is written beside it\./);
    assert.deepEqual(listing(join(checkout, 'brain')).map((line) => line.split(' ')[0]), ['brain.local.json'], 'no token beside it');
  });

  it('refuses a notes folder that holds a Claude Code settings file, before a token is made', async () => {
    const kb = knowledgeDir();
    mkdirSync(join(kb, '.claude'));
    writeFileSync(join(kb, '.claude', 'settings.json'), '{}');
    const { home, file } = config({ knowledgeDir: kb, claudePath: STAND_IN, port: 0 });
    const brain = start([], { HOME: home, SPOTTER_CONFIG: file });
    assert.equal(await refusedToStart(brain), 1);
    assert.match(brain.output(), /The knowledge folder holds a Claude Code settings file/);
    assert.equal(existsSync(join(file, '..', 'token')), false);
  });

  it('the fake brain does not mind an API key: it calls nothing', async () => {
    const { home, file } = config({ brain: 'fake', port: 0 });
    const brain = start([], { HOME: home, SPOTTER_CONFIG: file, ANTHROPIC_API_KEY: 'sk-made-up-for-this-test' });
    await brain.url;
    brain.child.kill('SIGTERM');
    assert.equal(await brain.exit, 0);
  });

  it('says what to do when there is no settings file', async () => {
    const brain = start([], { HOME: tempDir('home') });
    assert.equal(await brain.exit, 1);
    assert.match(brain.output(), /There is no settings file at .*\.config\/bench-spotter\/brain\.json\. Copy brain\/settings\.example\.json there/);
  });

  it('says which setting is wrong', async () => {
    const { home, file } = config({ knowledgeDir: '/nowhere/at/all', claudePath: STAND_IN });
    const brain = start([], { HOME: home, SPOTTER_CONFIG: file });
    assert.equal(await brain.exit, 1);
    assert.match(brain.output(), /The knowledge folder does not exist or is not a folder/);
  });

  it('says so when the port is in use', async () => {
    const taken = await startService();
    try {
      const port = Number(new URL(taken.url).port);
      const { home, file } = config({ brain: 'fake', port });
      const brain = start([], { HOME: home, SPOTTER_CONFIG: file });
      assert.equal(await brain.exit, 1);
      assert.match(brain.output(), new RegExp(`Port ${port} on 127\\.0\\.0\\.1 is already in use`));
    } finally {
      await taken.service.close();
    }
  });

  it('takes --config, --brain, --host and --port from the command line', async () => {
    const { home, file } = config({ knowledgeDir: '/nowhere/at/all', port: 1 });
    const brain = start(['--config', file, '--brain', 'fake', '--host', '127.0.0.1', '--port', '0'], { HOME: home });
    assert.match(await brain.url, /^http:\/\/127\.0\.0\.1:\d+$/);
    assert.match(brain.output(), /\(fake\) is listening/);
    brain.child.kill('SIGTERM');
    assert.equal(await brain.exit, 0);
  });

  it('the fake brain with a settings file that turns the bench log on keeps no log, and says so', async () => {
    const kb = knowledgeDir();
    const { home, file } = config({ knowledgeDir: kb, claudePath: STAND_IN, port: 0, benchLog: 'bench-log' });
    const brain = start(['--config', file, '--brain', 'fake'], { HOME: home });
    await brain.url;
    await waitFor(() => /The fake brain keeps no bench log, whatever "benchLog" says\./.test(brain.output()));
    brain.child.kill('SIGTERM');
    assert.equal(await brain.exit, 0);
    assert.ok(!existsSync(join(kb, 'bench-log')));
  });
});

describe('when the brain is stopped', () => {
  function running(scenario?: Record<string, unknown>, extra: Record<string, unknown> = {}): { started: Started; client: () => Promise<BrainClient>; kb: string; home: string; scratch: string; configDir: string } {
    const kb = knowledgeDir(scenario);
    const home = tempDir('home');
    const scratch = tempDir('scratch');
    const configDir = tempDir('config');
    const file = join(configDir, 'brain.json');
    writeFileSync(file, JSON.stringify({ knowledgeDir: kb, claudePath: STAND_IN, port: 0, primeFiles: ['index.md'], ...extra }));
    // TMPDIR is the temporary folder of the brain itself, which runs here as its own program.
    const started = start([], { HOME: home, SPOTTER_CONFIG: file, TMPDIR: scratch });
    const client = async () => new BrainClient(await started.url, readFileSync(join(configDir, 'token'), 'utf8').trim());
    return { started, client, kb, home, scratch, configDir };
  }

  it('SIGTERM ends the session\'s Claude Code process', async () => {
    // This stand-in does not leave by itself when the brain goes away: it has to be ended.
    const { started, client } = running({ ignoreStdinEnd: true });
    const brain = await client();
    await brain.start('s');
    const pid = Number(/^PID (\d+)/.exec(spoken(await ask(brain, { session: 's', text: '!pid' })))?.[1]);
    assert.ok(pid > 0);
    try {
      assert.doesNotThrow(() => process.kill(pid, 0), 'the stand-in for Claude Code is running');
      started.child.kill('SIGTERM');
      assert.equal(await started.exit, 0);
      assert.match(started.output(), /Stopping\. Every session is ended\./);
      assert.throws(() => process.kill(pid, 0), 'and gone when the brain has stopped');
    } finally {
      try {
        process.kill(pid, 'SIGKILL');
      } catch {
        // gone, as it should be
      }
    }
  });

  it('a session with pictures has left no file: not in the brain\'s temporary folder, the home folder or the notes (R9)', async () => {
    const { started, client, kb, home, scratch, configDir } = running();
    const beforeKb = listing(kb);
    const brain = await client();
    await brain.start('s');
    const picture = fakeJpeg(80_000).toString('base64');
    await ask(brain, { session: 's', text: 'guide me', image: picture });
    await ask(brain, { session: 's', command: 'next', image: picture });
    assert.match(spoken(await ask(brain, { session: 's', text: '!image what is this?', image: picture })), /^IMAGES 1 base64\/image\/jpeg\/80000\//);
    assert.deepEqual(listing(scratch), [], 'nothing in the temporary folder while the session runs');
    await brain.end('s');
    started.child.kill('SIGINT');
    assert.equal(await started.exit, 0);

    assert.deepEqual(listing(scratch), [], 'nothing in the temporary folder afterwards');
    assert.deepEqual(listing(home), [], 'nothing in the home folder');
    assert.deepEqual(listing(kb), beforeKb, 'the notes are as they were');
    assert.deepEqual(listing(configDir).map((line) => line.split(' ')[0]), ['brain.json', 'token'], 'beside the settings: the token, and nothing else');
  });

  it('with the bench log on, it says so, tells the guide, and writes in the log folder only', async () => {
    const { started, client, kb, home, scratch } = running(undefined, { benchLog: 'bench-log', benchLogPictures: 'all' });
    const beforeKb = listing(kb);
    const brain = await client();
    await waitFor(() => /The bench log is on: \S+bench-log \(every picture\)\. Set "benchLog" to "" to keep nothing\./.test(started.output()));
    assert.ok(existsSync(join(kb, 'bench-log', '.gitignore')), 'the folder is made at the start, with its .gitignore');
    await brain.start('s');
    assert.equal(spoken(await ask(brain, { session: 's', text: '!prime' })), 'PRIME "[prime] index.md\\n[bench log] bench-log"');
    await ask(brain, { session: 's', text: 'guide me', image: fakeJpeg(5_000).toString('base64') });
    await brain.end('s');
    started.child.kill('SIGINT');
    assert.equal(await started.exit, 0);

    const log = listing(join(kb, 'bench-log')).map((line) => line.split(' ')[0].replace(/\d{4}-\d{2}-\d{2}/, 'DAY').replace(/\d{2}-\d{2}-\d{2}/, 'TIME'));
    assert.deepEqual(log, ['.gitignore', 'DAY/', 'DAY/TIME.jpg', 'DAY.md']);
    assert.deepEqual(listing(kb).filter((line) => !line.startsWith('bench-log')), beforeKb, 'the notes are as they were');
    assert.deepEqual(listing(scratch), [], 'nothing in the temporary folder');
    assert.deepEqual(listing(home), [], 'nothing in the home folder');
  });
});

describe('the package', () => {
  const pack = JSON.parse(readFileSync(join(BRAIN_DIR, 'package.json'), 'utf8')) as Record<string, any>;

  it('has no dependencies at all', () => {
    for (const field of ['dependencies', 'devDependencies', 'optionalDependencies', 'peerDependencies']) {
      assert.equal(pack[field], undefined, field);
    }
    assert.equal(existsSync(join(BRAIN_DIR, 'node_modules')), false);
  });

  it('has the scripts the README names', () => {
    for (const script of ['start', 'test', 'pair', 'ask', 'check:live']) assert.equal(typeof pack.scripts[script], 'string', script);
  });
});
