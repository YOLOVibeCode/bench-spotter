import assert from 'node:assert/strict';
import { mkdirSync, readFileSync, symlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { after, describe, it } from 'node:test';
import { DEFAULTS, NOT_ENCRYPTED, SettingsError, brainUrl, checkSettings, checkoutAbove, everyNetworkProblem, findProgram, isLoopback, loadSettings, notesSettingsFile, settingsPath, tokenPath } from '../src/settings.ts';
import { BRAIN_DIR, STAND_IN, cleanUp, knowledgeDir, tempDir } from './support/helpers.ts';

after(cleanUp);

const env = { HOME: '/nowhere', PATH: process.env.PATH };

function real(extra: Record<string, unknown> = {}): Record<string, unknown> {
  return { knowledgeDir: knowledgeDir(), claudePath: STAND_IN, ...extra };
}

describe('where the settings live', () => {
  it('is ~/.config/bench-spotter/brain.json by default', () => {
    assert.equal(settingsPath({ HOME: '/home/someone' }), '/home/someone/.config/bench-spotter/brain.json');
  });

  it('is the file named by SPOTTER_CONFIG when that is set', () => {
    assert.equal(settingsPath({ HOME: '/home/someone', SPOTTER_CONFIG: '/tmp/x/brain.json' }), '/tmp/x/brain.json');
  });

  it('keeps the token beside the settings file', () => {
    assert.equal(tokenPath('/tmp/x/brain.json'), '/tmp/x/token');
  });
});

describe('the defaults', () => {
  it('are the fast setting from the README, on this computer only, one session', () => {
    assert.equal(DEFAULTS.brain, 'claude-code');
    assert.equal(DEFAULTS.model, 'claude-sonnet-5');
    assert.equal(DEFAULTS.thinking, 'off');
    assert.equal(DEFAULTS.host, '127.0.0.1');
    assert.equal(DEFAULTS.maxSessions, 1);
  });

  it('fill in whatever the file leaves out', () => {
    const s = checkSettings(real(), env);
    assert.equal(s.port, DEFAULTS.port);
    assert.equal(s.idleMinutes, DEFAULTS.idleMinutes);
    assert.equal(s.rotateAfterPictures, DEFAULTS.rotateAfterPictures);
    assert.deepEqual(s.primeFiles, []);
    assert.equal(s.claudePath, STAND_IN);
  });

  it('the example file is valid once it points at a real folder', () => {
    const example = JSON.parse(readFileSync(join(BRAIN_DIR, 'settings.example.json'), 'utf8')) as Record<string, unknown>;
    assert.deepEqual(Object.keys(example).sort(), Object.keys(DEFAULTS).sort(), 'the example shows every setting');
    const kb = knowledgeDir();
    mkdirSync(join(kb, 'procedures'));
    for (const file of example.primeFiles as string[]) writeFileSync(join(kb, file), 'made up\n');
    const s = checkSettings({ ...example, knowledgeDir: kb, claudePath: STAND_IN }, env);
    assert.equal(s.brain, 'claude-code');
    assert.equal(s.model, DEFAULTS.model);
  });
});

describe('settings that are refused, each with a clear sentence', () => {
  const cases: Array<{ name: string; raw: unknown; says: RegExp }> = [
    { name: 'not an object', raw: [], says: /one JSON object/ },
    { name: 'a setting that does not exist', raw: real({ modle: 'x' }), says: /Unknown setting "modle"/ },
    { name: 'an unknown brain', raw: real({ brain: 'gpt' }), says: /"brain" must be "claude-code" or "fake"/ },
    { name: 'an unknown thinking value', raw: real({ thinking: 'hard' }), says: /"thinking" must be "off" or "default"/ },
    { name: 'a model that is not a name', raw: real({ model: 'two words' }), says: /"model" must be a model name/ },
    { name: 'every network as the host', raw: real({ host: '0.0.0.0' }), says: /every network/ },
    { name: 'every network as the host, IPv6', raw: real({ host: '::' }), says: /every network/ },
    { name: 'every network, in brackets', raw: real({ host: '[::]' }), says: /every network/ },
    { name: 'every network, as a star', raw: real({ host: '*' }), says: /every network/ },
    { name: 'every network, IPv6 written out', raw: real({ host: '0:0:0:0:0:0:0:0' }), says: /every network/ },
    { name: 'every network, IPv6 with a zero', raw: real({ host: '::0' }), says: /every network/ },
    { name: 'every network, as an IPv4 address inside IPv6', raw: real({ host: '::ffff:0.0.0.0' }), says: /every network/ },
    { name: 'a port out of range', raw: real({ port: 70000 }), says: /"port" must be a whole number/ },
    { name: 'a port that is text', raw: real({ port: '8791' }), says: /"port" must be a whole number/ },
    { name: 'no idle time', raw: real({ idleMinutes: 0 }), says: /"idleMinutes"/ },
    { name: 'rotation after no pictures', raw: real({ rotateAfterPictures: 0 }), says: /"rotateAfterPictures"/ },
    { name: 'no sessions at all', raw: real({ maxSessions: 0 }), says: /"maxSessions"/ },
    { name: 'prime files that are not a list', raw: real({ primeFiles: 'index.md' }), says: /"primeFiles" must be a list/ },
    { name: 'no knowledge folder', raw: { claudePath: STAND_IN }, says: /"knowledgeDir" is missing/ },
    { name: 'a knowledge folder that does not exist', raw: real({ knowledgeDir: '/nowhere/at/all' }), says: /does not exist or is not a folder/ },
    { name: 'a prime file outside the folder', raw: real({ primeFiles: ['../secret.md'] }), says: /must be a plain path inside the knowledge folder/ },
    { name: 'a prime file that is not there', raw: real({ primeFiles: ['missing.md'] }), says: /was not found in the knowledge folder/ },
    { name: 'Claude Code not installed', raw: real({ claudePath: 'no-such-program-anywhere' }), says: /Claude Code was not found/ },
    { name: 'a bench log that is not text', raw: real({ benchLog: true }), says: /"benchLog" must be the name of a folder inside the knowledge folder, or "" to keep nothing/ },
    { name: 'a bench log at a full path', raw: real({ benchLog: '/tmp/bench-log' }), says: /"benchLog" must be the name of a folder inside the knowledge folder, for example "bench-log"/ },
    { name: 'a bench log outside the folder', raw: real({ benchLog: '../bench-log' }), says: /"benchLog" must be the name of a folder inside/ },
    { name: 'a bench log that is the notes folder itself', raw: real({ benchLog: '.' }), says: /"benchLog" must be the name of a folder inside/ },
    { name: 'a bench log in the folder Claude Code loads settings from', raw: real({ benchLog: '.claude/log' }), says: /"benchLog" must be the name of a folder inside/ },
    { name: 'a bench log the priming line cannot carry', raw: real({ benchLog: 'bench,log' }), says: /"benchLog" must be the name of a folder inside/ },
    { name: 'an unknown choice of pictures', raw: real({ benchLogPictures: 'some' }), says: /"benchLogPictures" must be "all", "records" or "none"/ },
  ];
  for (const c of cases) {
    it(c.name, () => {
      assert.throws(() => checkSettings(c.raw, env), (error: unknown) => error instanceof SettingsError && c.says.test(error.message));
    });
  }
});

describe('the bench log', () => {
  it('is off by default, with every picture once it is on', () => {
    assert.equal(DEFAULTS.benchLog, '');
    assert.equal(DEFAULTS.benchLogPictures, 'all');
    assert.equal(checkSettings(real(), env).benchLog, '');
  });

  it('takes a folder inside the notes folder, there or not yet, and tidies its name', () => {
    assert.equal(checkSettings(real({ benchLog: 'bench-log' }), env).benchLog, 'bench-log');
    assert.equal(checkSettings(real({ benchLog: './logs//bench/' }), env).benchLog, join('logs', 'bench'));
    const kb = knowledgeDir();
    mkdirSync(join(kb, 'bench-log'));
    assert.equal(checkSettings({ knowledgeDir: kb, claudePath: STAND_IN, benchLog: 'bench-log', benchLogPictures: 'records' }, env).benchLogPictures, 'records');
  });

  it('is not looked at by the lighter checks that pairing, the desk client and the service status use', () => {
    const kb = knowledgeDir();
    writeFileSync(join(kb, 'bench-log'), 'a file');
    const dir = tempDir('config');
    const file = join(dir, 'brain.json');
    writeFileSync(file, JSON.stringify({ knowledgeDir: kb, claudePath: STAND_IN, benchLog: 'bench-log', host: '127.0.0.1', port: 8791 }));
    assert.equal(brainUrl(loadSettings({ file, env, overrides: { brain: 'fake' } })), 'http://127.0.0.1:8791');
    assert.throws(() => loadSettings({ file, env }), /The bench log folder is not a folder/, 'the brain itself still checks it');
  });

  it('refuses a file in place of the folder, and a link that leads out of the notes', () => {
    const kb = knowledgeDir();
    writeFileSync(join(kb, 'bench-log'), 'a file');
    assert.throws(() => checkSettings({ knowledgeDir: kb, claudePath: STAND_IN, benchLog: 'bench-log' }, env), /The bench log folder is not a folder/);
    const elsewhere = tempDir('elsewhere');
    symlinkSync(elsewhere, join(kb, 'outside'));
    assert.throws(() => checkSettings({ knowledgeDir: kb, claudePath: STAND_IN, benchLog: 'outside' }, env), /leads out of the knowledge folder/);
    symlinkSync(kb, join(kb, 'itself'));
    assert.throws(() => checkSettings({ knowledgeDir: kb, claudePath: STAND_IN, benchLog: 'itself' }, env), /leads out of the knowledge folder/);
  });
});

describe('the notes folder', () => {
  it('refuses the home folder as the notes folder', () => {
    const home = tempDir('home');
    for (const knowledgeDir of [home, '~', '~/']) {
      assert.throws(() => checkSettings({ knowledgeDir, claudePath: STAND_IN }, { HOME: home, PATH: process.env.PATH }), /is your home folder, or holds it/, knowledgeDir);
    }
  });

  it('refuses a parent of the home folder', () => {
    const top = tempDir('users');
    const home = join(top, 'someone');
    mkdirSync(home);
    assert.throws(() => checkSettings({ knowledgeDir: top, claudePath: STAND_IN }, { HOME: home, PATH: process.env.PATH }), /is your home folder, or holds it/);
    assert.throws(() => checkSettings({ knowledgeDir: '/', claudePath: STAND_IN }, { HOME: home, PATH: process.env.PATH }), /is your home folder, or holds it/);
    assert.throws(() => checkSettings({ knowledgeDir: '~/..', claudePath: STAND_IN }, { HOME: home, PATH: process.env.PATH }), /is your home folder, or holds it/);
  });

  it('takes a folder inside the home folder, which is where notes usually are', () => {
    const home = tempDir('home');
    mkdirSync(join(home, 'notes'));
    assert.equal(checkSettings({ knowledgeDir: '~/notes', claudePath: STAND_IN }, { HOME: home, PATH: process.env.PATH }).knowledgeDir, join(home, 'notes'));
  });

  it('refuses a notes folder that holds the settings file and the token', () => {
    const kb = knowledgeDir();
    for (const dir of [kb, join(kb, 'walks')]) {
      const file = join(dir, 'brain.json');
      writeFileSync(file, JSON.stringify({ knowledgeDir: kb, claudePath: STAND_IN }));
      assert.throws(() => loadSettings({ file, env }), /is inside the knowledge folder, and the token sits beside it/, dir);
    }
    // Beside the notes folder is fine, and the fake brain reads no notes at all.
    const beside = join(tempDir('config'), 'brain.json');
    writeFileSync(beside, JSON.stringify({ knowledgeDir: kb, claudePath: STAND_IN }));
    assert.equal(loadSettings({ file: beside, env }).knowledgeDir, kb);
    assert.equal(loadSettings({ file: join(kb, 'brain.json'), env, overrides: { brain: 'fake' } }).brain, 'fake');
  });

  it('refuses a notes folder that holds .claude/settings.json', () => {
    const kb = knowledgeDir();
    assert.equal(notesSettingsFile(kb), null);
    mkdirSync(join(kb, '.claude'));
    // Settings of the owner's own for that folder: Claude Code is started so that it does not load this file.
    writeFileSync(join(kb, '.claude', 'settings.local.json'), '{}');
    assert.equal(checkSettings({ knowledgeDir: kb, claudePath: STAND_IN }, env).knowledgeDir, kb);
    writeFileSync(join(kb, '.claude', 'settings.json'), '{"hooks":{}}');
    assert.equal(notesSettingsFile(kb), join(kb, '.claude', 'settings.json'));
    assert.throws(
      () => checkSettings({ knowledgeDir: kb, claudePath: STAND_IN }, env),
      (error: unknown) => error instanceof SettingsError && /holds a Claude Code settings file: .*\.claude\/settings\.json\. .*settings\.local\.json/.test(error.message),
    );
  });
});

describe('where the brain may listen', () => {
  it('every spelling of every network is found, also the ones that have to be looked up', async () => {
    for (const host of ['0.0.0.0', '::', '[::]', '0', '0.0', '0.0.0', '00.0.0.0', '0x0.0.0.0', '0x0', '::0', '0::', '0:0:0:0:0:0:0:0', '::ffff:0.0.0.0']) {
      assert.match((await everyNetworkProblem(host)) ?? '', /which means every network/, host);
    }
  });

  it('one address of this Mac, a private network address and a name are left alone', async () => {
    for (const host of ['127.0.0.1', 'localhost', '::1', '192.0.2.10', 'fd00::1', 'no-such-name.invalid']) {
      assert.equal(await everyNetworkProblem(host), null, host);
    }
  });

  it('knows which addresses only this Mac can reach, and has one sentence for the others', () => {
    for (const host of ['127.0.0.1', '127.0.0.2', 'localhost', 'LOCALHOST', '::1', '[::1]']) assert.equal(isLoopback(host), true, host);
    for (const host of ['192.0.2.10', 'fd00::1', 'brain.example.test', '1127.0.0.1']) assert.equal(isLoopback(host), false, host);
    assert.equal(NOT_ENCRYPTED, 'The link to the brain is not encrypted. Use an address on a network that encrypts by itself (a VPN), not a shared Wi-Fi.');
  });
});

describe('a settings file inside a git checkout', () => {
  it('is found from any depth, because the token is written beside it', () => {
    const checkout = tempDir('checkout');
    mkdirSync(join(checkout, '.git'));
    mkdirSync(join(checkout, 'brain', 'config'), { recursive: true });
    assert.ok(checkoutAbove(join(checkout, 'brain.json'))?.endsWith(checkout.split('/').pop() as string));
    assert.ok(checkoutAbove(join(checkout, 'brain', 'config', 'brain.local.json')));
    // A worktree has a file called .git, not a folder.
    const worktree = tempDir('worktree');
    writeFileSync(join(worktree, '.git'), 'gitdir: elsewhere\n');
    assert.ok(checkoutAbove(join(worktree, 'brain.json')));
  });

  it('a folder that is in no checkout is left alone', () => {
    assert.equal(checkoutAbove(join(tempDir('config'), 'brain.json')), null);
  });
});

describe('the fake brain needs less', () => {
  it('no knowledge folder and no Claude Code', () => {
    const s = checkSettings({ brain: 'fake' }, env);
    assert.equal(s.brain, 'fake');
  });

  it('but still refuses every network', () => {
    assert.throws(() => checkSettings({ brain: 'fake', host: '0.0.0.0' }, env), /every network/);
  });
});

describe('reading the settings file', () => {
  it('reads the file, and the command line wins over it', () => {
    const dir = tempDir('config');
    const file = join(dir, 'brain.json');
    writeFileSync(file, JSON.stringify(real({ port: 9001, primeFiles: ['index.md', 'walks/lamp.md'] })));
    const s = loadSettings({ file, env, overrides: { port: 9002 } });
    assert.equal(s.port, 9002);
    assert.deepEqual(s.primeFiles, ['index.md', 'walks/lamp.md']);
  });

  it('says what to do when there is no file', () => {
    const file = join(tempDir('config'), 'brain.json');
    assert.throws(() => loadSettings({ file, env }), /There is no settings file at .*Copy brain\/settings\.example\.json/);
  });

  it('starts the fake brain with no file at all', () => {
    const file = join(tempDir('config'), 'brain.json');
    assert.equal(loadSettings({ file, env, overrides: { brain: 'fake' } }).brain, 'fake');
  });

  it('says so when the file is not JSON', () => {
    const file = join(tempDir('config'), 'brain.json');
    writeFileSync(file, '{ not json');
    assert.throws(() => loadSettings({ file, env }), /not valid JSON/);
  });

  it('opens a knowledge folder written with ~', () => {
    const home = tempDir('home');
    mkdirSync(join(home, 'notes'));
    const s = checkSettings({ knowledgeDir: '~/notes', claudePath: STAND_IN }, { HOME: home, PATH: process.env.PATH });
    assert.equal(s.knowledgeDir, join(home, 'notes'));
  });
});

describe('small things', () => {
  it('finds a program by name on PATH, or by its path', () => {
    assert.equal(findProgram(STAND_IN, env), STAND_IN);
    assert.ok(findProgram('node', { PATH: process.env.PATH })?.endsWith('/node'));
    assert.equal(findProgram('no-such-program-anywhere', { PATH: process.env.PATH }), null);
  });

  it('writes the address the app is given', () => {
    assert.equal(brainUrl({ host: '127.0.0.1', port: 8791 }), 'http://127.0.0.1:8791');
    assert.equal(brainUrl({ host: 'fd00::1', port: 8791 }), 'http://[fd00::1]:8791');
  });
});
