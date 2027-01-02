// Brain A against the stand-in for Claude Code (test/support/stand-in-claude.mjs). No test here uses the plan.

import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { chmodSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { after, describe, it } from 'node:test';
import { ALLOWED_TOOLS, ClaudeCodeBrain, apiKeyProblem, childEnv, claudeArgs, startProblem } from '../src/brains/claude-code.ts';
import type { ClaudeCodeOptions } from '../src/brains/claude-code.ts';
import type { ServerEvent } from '../src/desk/client.ts';
import { GUIDE_FILE } from '../src/guide.ts';
import { BrainError, SAY } from '../src/protocol.ts';
import type { AskInput, BrainEvent, Command, Meta } from '../src/protocol.ts';
import { QUICK, ask, claudeBrain, cleanUp, collect, fakeJpeg, knowledgeDir, listing, metaOf, spoken, startService, tempDir, waitFor } from './support/helpers.ts';

const brains: ClaudeCodeBrain[] = [];
function brain(overrides: Partial<ClaudeCodeOptions> = {}, scenario?: Record<string, unknown>): ClaudeCodeBrain {
  const made = claudeBrain(overrides, scenario);
  brains.push(made);
  return made;
}

after(async () => {
  for (const b of brains) await b.shutdown();
  cleanUp();
});

interface Answer {
  events: BrainEvent[];
  kinds: string[];
  metas: Meta[];
  meta: Meta;
  text: string;
  last: BrainEvent;
}

async function turn(b: ClaudeCodeBrain, input: Partial<AskInput>, session = 's'): Promise<Answer> {
  const events = await collect(b.ask(session, { text: '', kind: 'question', detail: 'short', ...input }));
  const metas = events.filter((event): event is { type: 'meta'; meta: Meta } => event.type === 'meta').map((event) => event.meta);
  return { events, kinds: events.map((event) => event.type), metas, meta: metas[metas.length - 1], text: spoken(events), last: events[events.length - 1] };
}

const say = (b: ClaudeCodeBrain, text: string, session = 's') => turn(b, { text }, session);
const command = (b: ClaudeCodeBrain, name: Command, session = 's') => turn(b, { kind: 'command', command: name }, session);

function alive(pid: number | undefined): boolean {
  if (!pid) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

async function started(overrides: Partial<ClaudeCodeOptions> = {}, scenario?: Record<string, unknown>): Promise<ClaudeCodeBrain> {
  const b = brain(overrides, scenario);
  await b.start('s');
  return b;
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

/** Starts an answer and collects its events while the test goes on. */
function answering(b: ClaudeCodeBrain, input: Partial<AskInput>, session = 's'): { events: BrainEvent[]; over: Promise<void> } {
  const events: BrainEvent[] = [];
  const over = (async () => {
    for await (const event of b.ask(session, { text: '', kind: 'question', detail: 'short', ...input })) events.push(event);
  })();
  return { events, over };
}

const metasOf = (events: BrainEvent[]) => events.filter((event): event is { type: 'meta'; meta: Meta } => event.type === 'meta').map((event) => event.meta);
const demo = (step: number, expect: Meta['expect'] = 'none'): Meta => ({ walk: 'demo', step, total: 4, expect, look: false });

describe('what the Claude Code process is given', () => {
  it('an environment with no API key in it, and the four switches', () => {
    const env = childEnv({ HOME: '/home/someone', USER: 'someone', PATH: '/bin', SHELL: '/bin/zsh', ANTHROPIC_BASE_URL: 'x', CLAUDE_CODE_USE_BEDROCK: '1', SOME_SECRET: 'x' }, 'off');
    assert.deepEqual(env, {
      HOME: '/home/someone',
      USER: 'someone',
      PATH: '/bin',
      TERM: 'dumb',
      CLAUDE_CODE_DISABLE_AUTO_MEMORY: '1',
      CLAUDE_CODE_DISABLE_ADVISOR_TOOL: '1',
      DISABLE_TELEMETRY: '1',
      DISABLE_ERROR_REPORTING: '1',
      MAX_THINKING_TOKENS: '0',
    });
  });

  it('thinking is left alone when the setting is "default"', () => {
    assert.equal('MAX_THINKING_TOKENS' in childEnv({ HOME: '/h', PATH: '/bin' }, 'default'), false);
  });

  it('a command line with three read-only tools, no connectors, no session file, no personal settings', () => {
    const args = claudeArgs({ model: 'claude-sonnet-5', promptFile: '/rules/guide.md', home: '/home/someone' });
    assert.deepEqual(args, [
      '-p',
      '--input-format', 'stream-json',
      '--output-format', 'stream-json',
      '--verbose',
      '--include-partial-messages',
      '--no-session-persistence',
      '--setting-sources', 'project',
      '--strict-mcp-config',
      '--tools', 'Read,Glob,Grep',
      '--permission-mode', 'dontAsk',
      '--disable-slash-commands',
      '--settings', '{"crossSessionInbound":"refuse","claudeMdExcludes":["/home/someone/.claude/**"],"disableAllHooks":true}',
      '--model', 'claude-sonnet-5',
      '--append-system-prompt-file', '/rules/guide.md',
    ]);
    assert.deepEqual([...ALLOWED_TOOLS], ['Read', 'Glob', 'Grep']);
  });

  it('the process really receives that environment and that command line', async () => {
    const home = tempDir('home');
    const b = await started({ env: { HOME: home, USER: 'tester', PATH: process.env.PATH, ANTHROPIC_BASE_URL: 'https://example.test', SOME_SECRET: 'do-not-pass' } });
    const env = JSON.parse((await say(b, '!env')).text.replace(/^ENV /, '')) as Record<string, string>;
    assert.deepEqual(Object.keys(env).filter((name) => /ANTHROPIC|SECRET/i.test(name)), [], 'no ANTHROPIC_* variable and nothing else of ours');
    assert.equal(env.HOME, home);
    assert.equal(env.TERM, 'dumb');
    assert.equal(env.MAX_THINKING_TOKENS, '0');
    for (const name of ['CLAUDE_CODE_DISABLE_AUTO_MEMORY', 'CLAUDE_CODE_DISABLE_ADVISOR_TOOL', 'DISABLE_TELEMETRY', 'DISABLE_ERROR_REPORTING']) {
      assert.equal(env[name], '1', name);
    }
    const args = JSON.parse((await say(b, '!args')).text.replace(/^ARGS /, '')) as string[];
    assert.deepEqual(args, claudeArgs({ model: 'claude-sonnet-5', promptFile: GUIDE_FILE, home }));
  });

  it('with thinking "default" the process gets no MAX_THINKING_TOKENS', async () => {
    const b = await started({ thinking: 'default' });
    const env = JSON.parse((await say(b, '!env')).text.replace(/^ENV /, '')) as Record<string, string>;
    assert.equal('MAX_THINKING_TOKENS' in env, false);
  });
});

describe('an API key next to the brain', () => {
  it('is named in a clear sentence', () => {
    assert.equal(apiKeyProblem({ HOME: '/h' }), null);
    assert.match(apiKeyProblem({ ANTHROPIC_API_KEY: 'x' }) ?? '', /ANTHROPIC_API_KEY is set in the brain's environment.*refuses to start/);
    assert.match(apiKeyProblem({ ANTHROPIC_AUTH_TOKEN: '' }) ?? '', /ANTHROPIC_AUTH_TOKEN is set/);
    assert.match(apiKeyProblem({ ANTHROPIC_API_KEY: 'x', ANTHROPIC_AUTH_TOKEN: 'y' }) ?? '', /ANTHROPIC_API_KEY and ANTHROPIC_AUTH_TOKEN are set/);
  });

  it('makes the brain refuse to exist, and the sentence does not show the key', () => {
    for (const name of ['ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN']) {
      assert.throws(
        () => claudeBrain({ env: { HOME: '/h', PATH: process.env.PATH, [name]: 'sk-made-up-value' } }),
        (error: unknown) => error instanceof Error && error.message.includes(name) && !error.message.includes('sk-made-up-value'),
      );
    }
  });
});

describe('starting a session', () => {
  it('primes the conversation with the files named in the settings, and drops the READY answer', async () => {
    const b = await started();
    const prime = await say(b, '!prime');
    assert.equal(prime.text, 'PRIME "[prime] index.md, walks/lamp.md"');
    assert.ok(!prime.events.some((event) => event.type === 'text' && /READY/.test(event.text)));
    assert.equal(b.inspect('s')?.processes, 1);
  });

  it('sends a bare [prime] when no files are named', async () => {
    const b = await started({ primeFiles: [] });
    assert.equal((await say(b, '!prime')).text, 'PRIME "[prime]"');
  });

  it('reports the model Claude Code says it is running', async () => {
    const logs: string[] = [];
    // The careful setting "sonnet" comes back as a longer, full name. That is the model that was asked for.
    const b = brain({ model: 'sonnet', log: (line) => logs.push(line) }, { init: { model: 'claude-sonnet-5-5' } });
    assert.equal(b.model, 'sonnet', 'the name in the settings, until Claude Code has said which model it is');
    await b.start('s');
    assert.equal(b.model, 'claude-sonnet-5-5');
    assert.deepEqual(logs.filter((line) => /model/.test(line)), []);
  });

  it('logs a model that is not the one asked for, once', async () => {
    const logs: string[] = [];
    const b = brain({ model: 'claude-sonnet-5', log: (line) => logs.push(line) }, { init: { model: 'another-model' } });
    await b.start('s');
    await say(b, 'hello');
    assert.equal(b.model, 'another-model');
    assert.deepEqual(logs.filter((line) => /model/.test(line)), ['claude: answering with the model another-model, not the one in the settings']);
  });

  it('starting twice keeps the one process and its conversation', async () => {
    const b = await started();
    const pid = b.inspect('s')?.pid;
    await say(b, 'guide me');
    await b.start('s');
    assert.equal(b.inspect('s')?.pid, pid);
    assert.equal((await command(b, 'where')).meta.step, 1);
  });

  it('takes up a place the app remembered: the first message carries the resume line', async () => {
    const b = brain();
    await b.start('s', { walk: 'no-sound', step: 5, total: 8 });
    const first = await say(b, '!echo');
    assert.equal(first.text, 'ECHO "[resume walk=no-sound step=5/8] !echo"');
    const second = await say(b, '!echo');
    assert.equal(second.text, 'ECHO "!echo"', 'the resume line is sent once');
  });
});

describe('an answer', () => {
  it('meta comes first, the state line is never spoken, the text arrives in pieces', async () => {
    const b = await started();
    const got = await say(b, 'guide me through the lamp');
    assert.equal(got.kinds[0], 'meta');
    assert.deepEqual(got.meta, { walk: 'demo', step: 1, total: 4, expect: 'none', look: false });
    assert.equal(got.text, 'Step 1 of 4. Do the first thing.');
    assert.ok(got.kinds.filter((kind) => kind === 'text').length >= 3, 'several pieces');
    assert.ok(!got.text.includes('@@'));
    assert.deepEqual(got.last, { type: 'done', interrupted: false });
  });

  it('commands go as their fixed phrases, and the walkthrough follows', async () => {
    const b = await started();
    await say(b, 'guide me');
    const two = await command(b, 'next');
    assert.deepEqual(two.meta, { walk: 'demo', step: 2, total: 4, expect: 'yesno', look: false });
    const four = await turn(b, { kind: 'reply', text: 'yes' });
    assert.equal(four.meta.step, 4);
    assert.equal((await command(b, 'back')).meta.step, 3);
    assert.equal((await command(b, 'where')).text, 'You are on step 3 of 4.');
    assert.equal((await command(b, 'more')).text, 'LONG More about that.');
    assert.equal((await command(b, 'look')).text, 'I looked.');
    const left = await command(b, 'leave');
    assert.equal(left.meta.walk, 'none');
    assert.equal(left.text, 'Left. I will remember step 3.');
    assert.equal((await say(b, 'go back to the demo walk')).meta.step, 3);
  });

  it('a question in the middle is answered and the walkthrough stays where it was', async () => {
    const b = await started();
    await say(b, 'guide me');
    await command(b, 'next');
    const side = await say(b, 'what is the lamp for?');
    assert.equal(side.text, 'You said: what is the lamp for?');
    assert.equal(side.meta.step, 2);
    assert.equal((await command(b, 'next')).meta.step, 3);
  });

  it('what the guide was waiting for still stands after a question, "where was I", "tell me more" and "look"', async () => {
    // The stand-in forgets the wait on these, as the real model does now and then: its state line says expect=none.
    const b = await started({}, { script: [{ match: 'which lamp', reply: '@@ walk=demo step=2/4 expect=none look=no\nThe one on the left.' }] });
    await say(b, 'guide me');
    assert.equal((await command(b, 'next')).meta.expect, 'yesno', 'step 2 asks "Is the lamp on?"');
    for (const got of [await say(b, 'which lamp?'), await command(b, 'where'), await command(b, 'more'), await command(b, 'look')]) {
      assert.deepEqual(got.meta, { walk: 'demo', step: 2, total: 4, expect: 'yesno', look: false }, got.text);
      assert.equal(got.metas.length, 1, 'one meta, already with the wait in it');
    }
    assert.equal(b.inspect('s')?.place.expect, 'yesno', 'and it is what a later answer is measured against');
  });

  it('a reply that ends with a question but waits for nothing is corrected: a second meta waits for a choice', async () => {
    const script = [
      { match: 'other job', reply: '@@ walk=demo step=2/4 expect=none look=no\nThat is another job. Shall I switch to it?' },
      { match: 'what for', reply: '@@ walk=demo step=2/4 expect=none look=no\nWhy? Because it shows power.' },
    ];
    const b = await started({}, { script });
    await say(b, 'guide me');
    await command(b, 'back');
    await command(b, 'next');
    await turn(b, { kind: 'reply', text: 'not sure' });
    const plain = await turn(b, { kind: 'reply', text: 'what for' });
    assert.equal(plain.meta.expect, 'none', 'no question at the end: nothing is changed');
    assert.equal(plain.metas.length, 1);
    const asked = await turn(b, { kind: 'reply', text: 'the other job' });
    assert.equal(asked.text, 'That is another job. Shall I switch to it?');
    assert.deepEqual(asked.metas.map((m) => m.expect), ['none', 'choice'], 'the last meta of an answer counts');
    assert.deepEqual(asked.meta, { walk: 'demo', step: 2, total: 4, expect: 'choice', look: false });
    assert.equal(b.inspect('s')?.place.expect, 'choice', 'and the brain remembers it as waited for');
  });

  it('a reply, "next" and "go back" end the wait when the state line says so', async () => {
    const script = [
      { match: '^not sure$', reply: '@@ walk=demo step=2/4 expect=none look=no\nThen take a closer look first.' },
      { match: '^go back$', reply: '@@ walk=demo step=2/4 expect=none look=no\nStep 2 of 4 again. Look at the lamp.' },
    ];
    const b = await started({}, { script });
    await say(b, 'guide me');
    await command(b, 'next');
    assert.equal((await turn(b, { kind: 'reply', text: 'not sure' })).meta.expect, 'none', 'the wearer answered: the wait is over');
    await command(b, 'next');
    assert.equal((await command(b, 'back')).meta.expect, 'none', 'step 2 again, this time without its question');
    assert.equal((await command(b, 'where')).meta.expect, 'none', 'and then there is no wait to keep');
  });

  it('asks for the long answer in the message, not in the rules', async () => {
    const b = await started();
    assert.equal((await turn(b, { text: 'why?', detail: 'long' })).text, 'LONG You said: why?');
  });

  it('a look-up makes one "working" event before the text', async () => {
    const b = await started();
    const got = await say(b, '!tool what do the notes say?');
    assert.deepEqual(got.kinds.slice(0, 2), ['working', 'meta']);
    assert.equal(got.kinds.filter((kind) => kind === 'working').length, 1);
    assert.equal(got.text, 'You said: !tool what do the notes say?');
  });

  it('a missing state line keeps the last state and passes the text on', async () => {
    const b = await started();
    await say(b, 'guide me');
    await command(b, 'next');
    const got = await say(b, '!nostate');
    assert.deepEqual(got.meta, { walk: 'demo', step: 2, total: 4, expect: 'yesno', look: false });
    assert.equal(got.kinds[0], 'meta');
    assert.equal(got.text, 'There is no state line on this answer.');
    assert.equal(b.inspect('s')?.missingStateLines, 1);
    assert.equal((await command(b, 'next')).meta.step, 3, 'the walkthrough carries on');
  });

  it('a state line in back-ticks is still read and not spoken', async () => {
    const b = await started();
    const got = await say(b, '!backtick');
    assert.equal(got.text, 'Back-ticks around the state line.');
    assert.equal(got.metas.length, 1);
  });

  it('an answer written on the state line is still spoken', async () => {
    const script = [
      { match: 'which fuse', reply: '@@ walk=none step=0/0 expect=none look=no The fuse is F1, next to the battery clip.' },
      { match: 'and then', reply: '@@ walk=none step=0/0 expect=yesno look=no The fuse is F1.\nIs it blown?' },
    ];
    const b = await started({}, { script });
    const one = await say(b, 'which fuse is it?');
    assert.deepEqual(one.kinds.slice(0, 2), ['meta', 'text']);
    assert.equal(one.text, 'The fuse is F1, next to the battery clip.');
    assert.equal(one.metas.length, 1);
    const two = await say(b, 'and then?');
    assert.equal(two.text, 'The fuse is F1.\nIs it blown?', 'what follows on the next line is kept apart from it');
    assert.equal(two.meta.expect, 'yesno');
    assert.ok(!one.text.includes('@@') && !two.text.includes('look='), 'no part of the line is spoken');
    assert.equal(b.inspect('s')?.missingStateLines, 0);
  });

  it('a walk id with a slash still switches the walkthrough on and is carried in the resume line', async () => {
    const script = [{ match: 'guide me', reply: '@@ walk=procedures/no-sound step=1/8 expect=yesno look=no\nStep 1 of 8. Does the lamp light?' }];
    const b = await started({}, { script });
    const got = await say(b, 'guide me through the no sound fault');
    assert.deepEqual(got.meta, { walk: 'procedures-no-sound', step: 1, total: 8, expect: 'yesno', look: false });
    await b.killProcess('s');
    assert.equal((await say(b, '!echo')).text, 'ECHO "[resume walk=procedures-no-sound step=1/8] !echo"');
  });

  it('two state lines around a look-up: both are taken out and the last one counts', async () => {
    const b = await started();
    const got = await say(b, '!twostate');
    assert.equal(got.text, 'Let me check the notes.\nWhat does the meter say?');
    assert.deepEqual(got.metas, [
      { walk: 'none', step: 0, total: 0, expect: 'none', look: false },
      { walk: 'demo', step: 3, total: 4, expect: 'reading', look: true },
    ]);
    assert.deepEqual(b.inspect('s')?.place, { walk: 'demo', step: 3, total: 4, expect: 'reading', look: true });
  });

  it('"let me check" before a look-up, with no state line, is not spoken', async () => {
    const b = await started();
    await say(b, 'guide me');
    const got = await say(b, '!narrate what the lamp is for');
    assert.deepEqual(got.kinds.slice(0, 2), ['working', 'meta']);
    assert.equal(got.text, 'You said: !narrate what the lamp is for');
    assert.equal(got.metas.length, 1);
    assert.equal(b.inspect('s')?.missingStateLines, 0);
  });

  it('an answer that arrives whole at the end is still spoken', async () => {
    const b = await started();
    const got = await say(b, '!burst guide me');
    assert.deepEqual(got.kinds, ['meta', 'text', 'done']);
    assert.equal(got.text, 'Step 1 of 4. Do the first thing.');
  });

  it('two answers at once without the service: the second waits for the first to be stopped', async () => {
    const b = await started();
    const pid = b.inspect('s')?.pid;
    const first = collect(b.ask('s', { text: '!slow', kind: 'question', detail: 'short' }));
    await new Promise((resolve) => setTimeout(resolve, 120));
    const second = await say(b, 'and now?');
    const firstEvents = await first;
    assert.deepEqual(firstEvents[firstEvents.length - 1], { type: 'done', interrupted: true });
    assert.equal(second.text, 'You said: and now?');
    assert.equal(b.inspect('s')?.pid, pid, 'the process was interrupted, not killed');
  });

  it('refuses a session that was not started', async () => {
    const b = brain();
    const events = await collect(b.ask('nobody', { text: 'hello', kind: 'question', detail: 'short' }));
    assert.deepEqual(events, [{ type: 'error', code: 'bad_request', say: SAY.noSession }]);
  });
});

describe('the picture', () => {
  it('goes to the process as one base64 JPEG block, byte for byte', async () => {
    const b = await started();
    const picture = fakeJpeg(50_000);
    const digest = createHash('sha256').update(picture).digest('hex').slice(0, 16);
    const got = await turn(b, { text: '!image what is this?', image: picture });
    assert.equal(got.text, `IMAGES 1 base64/image/jpeg/50000/${digest}`);
    assert.equal(b.inspect('s')?.pictures, 1);
    assert.equal((await say(b, '!image and now?')).text, 'IMAGES 0 ', 'a message without a picture carries none');
  });
});

describe('nothing is kept (R9)', () => {
  // What this proves: the brain's own code writes nothing into the notes or the home folder, and the process is
  // gone afterwards. It does not prove what the real Claude Code leaves behind: the stand-in writes no file at
  // all. The brain's temporary folder is watched in test/main.test.ts, where the brain runs as its own program.
  it('the brain writes no file into the notes or the home folder during a whole session with pictures', async () => {
    const kb = knowledgeDir();
    const home = tempDir('home');
    const beforeKb = listing(kb);
    const beforeHome = listing(home);

    const b = brain({ knowledgeDir: kb, env: { HOME: home, USER: 'tester', PATH: process.env.PATH } });
    await b.start('s');
    await turn(b, { text: 'guide me', image: fakeJpeg(80_000) });
    await turn(b, { kind: 'command', command: 'next', image: fakeJpeg(80_000) });
    await turn(b, { kind: 'reply', text: 'yes', image: fakeJpeg(80_000) });
    await turn(b, { text: '!tool what is this?', image: fakeJpeg(80_000) });
    await command(b, 'where');
    const pid = b.inspect('s')?.pid;
    await b.end('s');

    assert.deepEqual(listing(kb), beforeKb, 'the knowledge folder is as it was');
    assert.deepEqual(listing(home), beforeHome, 'nothing in the home folder');
    assert.equal(alive(pid), false, 'the process is gone, and the conversation with it');
    assert.equal(b.has('s'), false);
    assert.equal(b.inspect('s'), null);
  });
});

describe('stopping an answer', () => {
  it('cancel interrupts it; the same process answers the next question', async () => {
    const b = await started();
    const pid = b.inspect('s')?.pid;
    const events: BrainEvent[] = [];
    for await (const event of b.ask('s', { text: '!slow', kind: 'question', detail: 'short' })) {
      events.push(event);
      if (events.filter((e) => e.type === 'text').length === 3) await b.cancel('s');
    }
    assert.deepEqual(events[events.length - 1], { type: 'done', interrupted: true });
    assert.ok(spoken(events).length < 600, 'the answer was cut short');
    const next = await say(b, 'still there?');
    assert.equal(next.text, 'You said: still there?');
    assert.equal(b.inspect('s')?.pid, pid);
  });

  it('when the process ignores the interrupt it is killed, and a fresh one carries on', async () => {
    const b = await started({}, { ignoreInterrupt: true });
    await say(b, 'guide me');
    const pid = b.inspect('s')?.pid;
    const events: BrainEvent[] = [];
    for await (const event of b.ask('s', { text: '!slow', kind: 'question', detail: 'short' })) {
      events.push(event);
      if (events.filter((e) => e.type === 'text').length === 2) await b.cancel('s');
    }
    assert.deepEqual(events[events.length - 1], { type: 'done', interrupted: true });
    const next = await say(b, '!echo');
    assert.deepEqual(next.kinds[0], 'working', 'the app hears that it takes a moment');
    assert.equal(next.text, 'ECHO "[resume walk=demo step=1/4] !echo"');
    assert.notEqual(b.inspect('s')?.pid, pid);
    assert.equal(alive(pid), false);
  });

  it('a "next" that is replaced does not count: the next one gives step 2', async () => {
    for (const when of ['before any text', 'after the state line'] as const) {
      // Each piece of the answer to "next" takes 60 ms here, so there is time to stop one in the middle.
      const b = await started({}, { delayMs: 60, delayMatch: 'next$' });
      assert.deepEqual((await say(b, 'guide me')).meta, demo(1));

      const cut = answering(b, { kind: 'command', command: 'next' });
      if (when === 'before any text') await sleep(10);
      else await waitFor(() => cut.events.some((event) => event.type === 'meta'));
      await b.cancel('s');
      await cut.over;
      assert.deepEqual(cut.events[cut.events.length - 1], { type: 'done', interrupted: true });
      // Whoever was still reading saw the step move, and is told that it did not.
      assert.deepEqual(metasOf(cut.events), when === 'before any text' ? [] : [demo(2, 'yesno'), demo(1)]);
      assert.deepEqual(b.inspect('s')?.place, demo(1), `${when}: the place is where it was`);

      if (when === 'before any text') {
        // Claude Code itself has moved on to step 2. It is told where the wearer really is.
        assert.equal((await say(b, '!echo')).text, 'ECHO "[resume walk=demo step=1/4] !echo"');
      }
      const next = await command(b, 'next');
      assert.deepEqual(next.meta, demo(2, 'yesno'), when);
      assert.equal(next.text, 'Step 2 of 4. Is the lamp on?', `${when}: the step nobody heard is given, not skipped`);
      assert.equal((await say(b, '!echo')).text, 'ECHO "!echo"', 'and after a whole answer the line is not sent again');
    }
  });

  it('a second "next" straight after the first, without the service: step 2, not step 3', async () => {
    const b = await started({}, { delayMs: 60, delayMatch: 'next$' });
    await say(b, 'guide me');
    const first = answering(b, { kind: 'command', command: 'next' });
    await sleep(60);
    const second = await command(b, 'next');
    await first.over;
    assert.deepEqual(first.events[first.events.length - 1], { type: 'done', interrupted: true });
    assert.equal(second.text, 'Step 2 of 4. Is the lamp on?');
  });

  it('an answer cancelled in the middle of its state line leaves the place as it was and sends no meta', async () => {
    const script = [{ match: 'slowly', reply: '@@ walk=no-sound step=12/34 expect=yesno look=no\nStep 12 of 34.' }];
    for (const after of [250, 600]) {
      // 150 ms for every 7 characters: the first line takes a second, and the cut falls inside it.
      const b = brain({}, { delayMs: 150, delayMatch: 'slowly', script });
      await b.start('s', { walk: 'no-sound', step: 11, total: 34 });
      const before = b.inspect('s')?.place;
      const cut = answering(b, { text: 'slowly' });
      await sleep(after);
      await b.cancel('s');
      await cut.over;
      assert.deepEqual(cut.events, [{ type: 'done', interrupted: true }], `cut after ${after} ms`);
      assert.deepEqual(b.inspect('s')?.place, before);
      await b.killProcess('s');
      assert.equal((await say(b, '!echo')).text, 'ECHO "[resume walk=no-sound step=11/34] !echo"', 'no half-read walkthrough is told to a new conversation');
    }
  });

  it('a cancel while the answer waits for a process', async () => {
    // Reading the notes takes 300 ms here. The silence allowed is longer, so that is not what ends it.
    const b = await started({ timeouts: { ...QUICK, stallMs: 2_000 } }, { slowPrime: 300 });
    await b.killProcess('s');
    const waiting = answering(b, { text: 'hello' });
    await sleep(100);
    await b.cancel('s');
    await waiting.over;
    assert.deepEqual(waiting.events, [{ type: 'working' }, { type: 'done', interrupted: true }]);
    assert.equal((await say(b, 'hello again')).text, 'You said: hello again', 'the next one is answered');
  });

  it('a second ask through the service replaces the first', async () => {
    const b = brain();
    const { client, service } = await startService({ brain: b });
    try {
      await client.start('s');
      const first = collect(client.ask({ session: 's', text: '!slow', kind: 'question' }));
      await new Promise((resolve) => setTimeout(resolve, 150));
      const second = await ask(client, { session: 's', text: 'and the one next to it?' });
      const firstEvents = await first;
      assert.equal((firstEvents[firstEvents.length - 1] as ServerEvent & { event: 'done' }).data.interrupted, true);
      assert.equal(spoken(second), 'You said: and the one next to it?');
      assert.equal((second[second.length - 1] as ServerEvent & { event: 'done' }).data.interrupted, false);
    } finally {
      await service.close();
    }
  });

  it('closing the connection interrupts the process', async () => {
    const b = brain();
    let cancelled = 0;
    const cancel = b.cancel.bind(b);
    b.cancel = async (session: string) => {
      cancelled += 1;
      return cancel(session);
    };
    const { client, service } = await startService({ brain: b });
    try {
      await client.start('s');
      const abort = new AbortController();
      let pieces = 0;
      await assert.rejects(async () => {
        for await (const event of client.ask({ session: 's', text: '!slow', kind: 'question' }, abort.signal)) {
          if (event.event === 'text') pieces += 1;
          if (pieces === 3) abort.abort();
        }
      });
      // It is the closed connection that stops the answer, before anybody asks again.
      await waitFor(() => cancelled === 1);
      await waitFor(() => (b.inspect('s')?.turns ?? 0) === 1);
      const started = Date.now();
      const next = await ask(client, { session: 's', text: 'hello again' });
      assert.equal(spoken(next), 'You said: hello again');
      assert.ok(Date.now() - started < 1_000, 'the long answer was not left to finish');
    } finally {
      await service.close();
    }
  });
});

describe('a process that is stuck or dead', () => {
  it('silence in the middle of an answer: "timeout", and the process is interrupted', async () => {
    const b = await started();
    const pid = b.inspect('s')?.pid;
    const got = await say(b, '!hang');
    assert.deepEqual(got.events, [{ type: 'error', code: 'timeout', say: SAY.timeout }]);
    const next = await say(b, 'hello');
    assert.equal(next.text, 'You said: hello');
    assert.equal(b.inspect('s')?.pid, pid, 'the interrupt worked, so the process was kept');
  });

  it('not one line back: "timeout", the process is killed, a fresh one gets the resume line', async () => {
    const b = await started();
    await say(b, 'guide me');
    await command(b, 'next');
    const pid = b.inspect('s')?.pid;
    const got = await say(b, '!noack');
    assert.deepEqual(got.events, [{ type: 'error', code: 'timeout', say: SAY.timeout }]);
    const next = await command(b, 'where');
    assert.equal(next.kinds[0], 'working');
    // Step 2 was waiting for a yes or no before the process was lost. The new conversation's state line does
    // not say so; the brain remembers it, so the app goes on listening for the reply.
    assert.deepEqual(next.meta, { walk: 'demo', step: 2, total: 4, expect: 'yesno', look: false });
    assert.equal(next.text, 'You are on step 2 of 4.');
    assert.notEqual(b.inspect('s')?.pid, pid);
    assert.equal(alive(pid), false);
  });

  it('a crash in the middle of an answer: "brain_restarted", then the walkthrough carries on in a new process', async () => {
    const b = await started();
    await say(b, 'guide me');
    await command(b, 'next');
    await turn(b, { kind: 'reply', text: 'yes' });
    const pid = b.inspect('s')?.pid;

    const crashed = await say(b, '!crash');
    assert.deepEqual(crashed.last, { type: 'error', code: 'brain_restarted', say: SAY.restarted });
    assert.ok(!crashed.text.includes('@@'), 'the half-written state line is not spoken');

    const echo = await say(b, '!echo');
    assert.equal(echo.text, 'ECHO "[resume walk=demo step=4/4] !echo"', 'the new process is told the walkthrough and the step');
    const where = await command(b, 'where');
    assert.equal(where.text, 'You are on step 4 of 4.');
    assert.deepEqual(where.meta, { walk: 'demo', step: 4, total: 4, expect: 'none', look: false });
    assert.notEqual(b.inspect('s')?.pid, pid);
    assert.equal(b.inspect('s')?.processes, 2);
  });

  it('a process that dies between questions is replaced without an error', async () => {
    const b = await started();
    await say(b, 'guide me');
    await command(b, 'next');
    await b.killProcess('s');
    const next = await command(b, 'where');
    assert.deepEqual(next.kinds, ['working', 'meta', ...next.kinds.slice(2)]);
    assert.equal(next.last.type, 'done');
    assert.equal(next.text, 'You are on step 2 of 4.');
    assert.equal(b.inspect('s')?.processes, 2);
  });

  it('remembers the walkthrough that was left, too', async () => {
    const b = await started();
    await say(b, 'guide me');
    await command(b, 'next');
    await command(b, 'leave');
    await b.killProcess('s');
    assert.equal((await say(b, '!echo')).text, 'ECHO "[left walk=demo step=2/4] !echo"');
    const back = await say(b, 'go back to the demo walk');
    assert.equal(back.meta.step, 2);
  });

  it('a walkthrough finished with "next" is not told to a new conversation as one that was left', async () => {
    const b = await started();
    await say(b, 'guide me');
    for (const step of [2, 3, 4]) assert.equal((await command(b, 'next')).meta.step, step);
    const end = await command(b, 'next');
    assert.equal(end.text, 'The walkthrough is finished.');
    assert.equal(end.meta.walk, 'none');
    await b.killProcess('s');
    assert.equal((await say(b, '!echo')).text, 'ECHO "!echo"');
  });

  it('nor one that a reply ended early', async () => {
    const script = [{ match: '^no$', reply: '@@ walk=none step=0/0 expect=none look=no\nThen stop and tag the unit. The walkthrough is finished.' }];
    const b = await started({}, { script });
    await say(b, 'guide me');
    await command(b, 'next');
    assert.equal((await turn(b, { kind: 'reply', text: 'no' })).meta.walk, 'none');
    await b.killProcess('s');
    assert.equal((await say(b, '!echo')).text, 'ECHO "!echo"');
  });

  it('a crash after the state line of "next": the place goes back, the earlier meta is sent again, and the same message once more gives the step that was lost', async () => {
    // The first "next" is answered slowly and at length, so the process can be killed in the middle of it.
    const script = [{ match: '^next$', reply: '@@ walk=demo step=2/4 expect=yesno look=no\nStep 2 of 4. Is the lamp on? Look at it from the front and from the side, and take your time with it.' }];
    const b = await started({}, { delayMs: 30, delayMatch: '^next$', script });
    await say(b, 'guide me');
    const lost = answering(b, { kind: 'command', command: 'next' });
    await waitFor(() => lost.events.some((event) => event.type === 'text'));
    await b.killProcess('s');
    await lost.over;
    assert.deepEqual(lost.events[lost.events.length - 1], { type: 'error', code: 'brain_restarted', say: SAY.restarted });
    assert.deepEqual(metasOf(lost.events), [demo(2, 'yesno'), demo(1)], 'the app is told that the step did not move after all');
    assert.deepEqual(lost.events[lost.events.length - 2], { type: 'meta', meta: demo(1) }, 'before the error, which ends the stream');
    assert.deepEqual(b.inspect('s')?.place, demo(1));

    const again = await command(b, 'next');
    assert.equal(again.kinds[0], 'working');
    assert.deepEqual(again.meta, demo(2, 'yesno'));
    assert.equal(again.text, 'Step 2 of 4. Is the lamp on?');
  });

  it('only the stall timer can end a silence when the whole answer is allowed a long time', async () => {
    const b = await started({ timeouts: { ...QUICK, stallMs: 300, turnMs: 60_000 } });
    const began = Date.now();
    const got = await say(b, '!hang');
    assert.deepEqual(got.events, [{ type: 'error', code: 'timeout', say: SAY.timeout }]);
    assert.ok(Date.now() - began < 3_000, 'it did not wait for the whole-answer limit');
  });

  it('only the whole-answer timer can end an answer that never falls silent', async () => {
    const b = await started({ timeouts: { ...QUICK, stallMs: 60_000, turnMs: 500 } });
    const began = Date.now();
    const got = await say(b, '!slow');
    assert.deepEqual(got.last, { type: 'error', code: 'timeout', say: SAY.timeout });
    assert.ok(got.text.length > 0, 'the answer had begun');
    assert.ok(Date.now() - began < 3_000, 'the seven-second answer was not left to finish');
  });

  it('a process that will not leave is killed', async () => {
    const timeouts = { ...QUICK, closeMs: 200 };
    const pids: Array<number | undefined> = [];
    try {
      // Closing its input is not enough for the first; the second also ignores the polite signal.
      for (const scenario of [{ ignoreStdinEnd: true }, { ignoreStdinEnd: true, ignoreSigterm: true }]) {
        const b = await started({ timeouts }, scenario);
        const pid = b.inspect('s')?.pid;
        pids.push(pid);
        assert.ok(alive(pid));
        await b.end('s');
        assert.equal(alive(pid), false, JSON.stringify(scenario));
      }
      // A process that is not reading is killed, and that one ignores the polite signal too.
      const b = await started({ timeouts }, { ignoreSigterm: true });
      const pid = b.inspect('s')?.pid;
      pids.push(pid);
      assert.deepEqual((await say(b, '!noack')).events, [{ type: 'error', code: 'timeout', say: SAY.timeout }]);
      await waitFor(() => !alive(pid), 3_000);
    } finally {
      // Whatever went wrong above, no stand-in that ignores everything is left running.
      for (const pid of pids) {
        if (alive(pid)) process.kill(pid as number, 'SIGKILL');
      }
    }
  });

  it('a turn the brain did not send is not spoken', async () => {
    const logs: string[] = [];
    const b = await started({ log: (line) => logs.push(line) });
    await say(b, 'guide me');
    const pid = b.inspect('s')?.pid;
    const got = await say(b, '!foreign what is this connector for?');
    assert.deepEqual(got.events, [{ type: 'error', code: 'brain_restarted', say: SAY.restarted }], 'not a word, and no state taken from it');
    assert.deepEqual(logs.filter((line) => /did not send/.test(line)), ['claude: the process took a message the brain did not send; it was stopped']);
    await waitFor(() => !alive(pid));
    assert.equal((await say(b, '!echo')).text, 'ECHO "[resume walk=demo step=1/4] !echo"', 'a fresh process carries on');
  });

  it('a process that cannot be started at all', async () => {
    const logs: string[] = [];
    const b = brain({ claudePath: '/no/such/program', log: (line) => logs.push(line) });
    await assert.rejects(b.start('s'), (error: unknown) => error instanceof BrainError && error.code === 'brain_restarted' && error.say === SAY.cannotStart);
    assert.equal(b.has('s'), false);
    assert.deepEqual(logs, ['claude: the program could not be run']);
  });

  it('a Claude Code that exits at once: "could not start", and the exit code is logged', async () => {
    // What an update of Claude Code looks like that no longer knows one of the options it is started with.
    const program = join(tempDir('dead'), 'claude');
    writeFileSync(program, '#!/bin/sh\nexit 1\n');
    chmodSync(program, 0o755);
    const logs: string[] = [];
    const b = brain({ claudePath: program, log: (line) => logs.push(line) });
    for (let attempt = 0; attempt < 2; attempt += 1) {
      await assert.rejects(b.start('s'), (error: unknown) => error instanceof BrainError && error.code === 'brain_restarted' && error.say === SAY.cannotStart);
    }
    assert.deepEqual(logs, Array(2).fill('claude: the process ended while it was starting (exit code 1, signal null)'));
  });
});

describe('a session that rests', () => {
  it('closes the process and keeps the walkthrough in progress and the one that was left', async () => {
    const b = await started();
    await say(b, 'guide me');
    await command(b, 'next');
    await command(b, 'leave');
    const pid = b.inspect('s')?.pid;
    await b.rest('s');
    assert.equal(alive(pid), false, 'the conversation is closed');
    assert.equal(b.has('s'), true, 'the session is not');
    const echo = await say(b, '!echo');
    assert.equal(echo.kinds[0], 'working');
    assert.equal(echo.text, 'ECHO "[left walk=demo step=2/4] !echo"');
    assert.equal((await say(b, 'go back to the demo walk')).meta.step, 2);
    await b.rest('s');
    assert.equal((await say(b, '!echo')).text, 'ECHO "[resume walk=demo step=2/4] !echo"');
    await b.rest('nobody');
  });

  it('does not close a process that is answering', async () => {
    const b = await started();
    const pid = b.inspect('s')?.pid;
    const slow = answering(b, { text: '!slow' });
    await sleep(100);
    await b.rest('s');
    assert.ok(alive(pid));
    await b.cancel('s');
    await slow.over;
    assert.equal((await say(b, 'hello')).text, 'You said: hello');
    assert.equal(b.inspect('s')?.pid, pid);
  });
});

describe('a fresh conversation after many pictures', () => {
  const picture = () => fakeJpeg(1_000);

  it('starts a new process once the session has been quiet after rotateAfterPictures pictures, and tells it the place', async () => {
    const logs: string[] = [];
    const b = await started({ rotateAfterPictures: 2, log: (line) => logs.push(line) });
    const first = b.inspect('s')?.pid;
    await turn(b, { text: 'guide me', image: picture() });
    await sleep(QUICK.restMs * 3);
    assert.equal(b.inspect('s')?.pid, first, 'one picture: the same process');
    // The second picture comes at a step that waits for nothing.
    await turn(b, { kind: 'command', command: 'where', image: picture() });
    assert.equal(b.inspect('s')?.processes, 1, 'not at once: a follow-up may be on its way');
    await waitFor(() => b.inspect('s')?.processes === 2);

    const echo = await say(b, '!echo');
    assert.equal(echo.text, 'ECHO "[resume walk=demo step=1/4] !echo"');
    const second = b.inspect('s');
    assert.notEqual(second?.pid, first);
    assert.equal(second?.pictures, 0, 'the count starts again');
    assert.equal(alive(first), false, 'the old process is gone');
    assert.deepEqual(logs, ['session: fresh conversation after 2 pictures']);
    assert.equal((await command(b, 'next')).meta.step, 2, 'and the walkthrough carries on');
  });

  it('no fresh conversation while the guide waits for a reply', async () => {
    const script = [{ match: 'sturdy', reply: '@@ walk=none step=0/0 expect=yesno look=no\nThe notes have no checklist for that. Shall I go through a list put together from the notes?' }];
    const b = await started({ rotateAfterPictures: 1 }, { script });
    const offer = await turn(b, { text: 'what would make it sturdy?', image: picture() });
    assert.equal(offer.meta.expect, 'yesno');
    await sleep(QUICK.restMs * 3);
    assert.equal(b.inspect('s')?.processes, 1, 'the conversation that asked is still there');
    // The reply reaches the conversation that knows what was asked: no resume line, no new process.
    const reply = await turn(b, { kind: 'reply', text: 'yes !echo' });
    assert.equal(reply.text, 'ECHO "yes !echo"');
    assert.equal(reply.kinds[0], 'meta', 'and it did not have to wait for the notes to be read again');
    // That answer waits for nothing, so now the replacement is made.
    await waitFor(() => b.inspect('s')?.processes === 2);
  });

  it('nor before the time for a follow-up is over', async () => {
    const b = await started({ rotateAfterPictures: 1, timeouts: { ...QUICK, restMs: 1_000 } });
    await turn(b, { text: 'what is this connector for?', image: picture() });
    await sleep(150);
    assert.equal((await say(b, 'and the one next to it? !echo')).text, 'ECHO "and the one next to it? !echo"');
    assert.equal((await command(b, 'more')).text, 'LONG More about that.');
    assert.equal(b.inspect('s')?.processes, 1);
    await waitFor(() => b.inspect('s')?.processes === 2, 3_000);
  });

  it('the fresh conversation is not put off beyond twice the count', async () => {
    const b = await started({ rotateAfterPictures: 1 });
    await turn(b, { text: 'guide me', image: picture() });
    // The second picture comes with "next" to step 2, which asks "Is the lamp on?". Twice the count is reached.
    const asked = await turn(b, { kind: 'command', command: 'next', image: picture() });
    assert.equal(asked.meta.expect, 'yesno');
    await waitFor(() => b.inspect('s')?.processes === 2);
    assert.equal((await say(b, '!echo')).text, 'ECHO "[resume walk=demo step=2/4] !echo"');
  });

  it('the conversation is not replaced after pictures in the middle of a put-together list', async () => {
    const script = [
      { match: 'the sturdy list', reply: '@@ walk=made-sturdy step=1/4 expect=none look=no\nStep 1 of 4, from the put-together list. The battery door clip should click shut.' },
      { match: 'the second one', reply: '@@ walk=made-sturdy step=2/4 expect=none look=no\nStep 2 of 4. The four grille screws should be tight.' },
    ];
    const b = await started({ rotateAfterPictures: 2 }, { script });
    await turn(b, { text: 'yes, the sturdy list', image: picture() });
    await turn(b, { text: 'the second one', image: picture() });
    await sleep(QUICK.restMs * 3);
    assert.equal(b.inspect('s')?.processes, 1, 'the list exists only in this conversation');
    // Up to twice the count. Then the new conversation is told the id, and the rules say what to do with it.
    await turn(b, { text: 'the second one again', image: picture() });
    await turn(b, { text: 'the second one once more', image: picture() });
    await waitFor(() => b.inspect('s')?.processes === 2);
    assert.equal((await say(b, '!echo')).text, 'ECHO "[resume walk=made-sturdy step=2/4] !echo"');
  });

  it('starts a new process after 16 MB of pictures, whatever the count and whatever the guide asked', async () => {
    const script = [{ match: 'look at this', reply: '@@ walk=none step=0/0 expect=yesno look=no\nIs that the one you mean?' }];
    const b = await started({ rotateAfterPictures: 40, timeouts: { ...QUICK, ackMs: 5_000 } }, { script });
    const large = fakeJpeg(3_200_000); // 4.3 million characters as base64
    for (let n = 1; n <= 3; n += 1) await turn(b, { text: 'look at this', image: large });
    await sleep(QUICK.restMs * 2);
    assert.equal(b.inspect('s')?.processes, 1, 'three pictures, 12.8 million characters: not yet');
    await turn(b, { text: 'look at this', image: large });
    await waitFor(() => b.inspect('s')?.processes === 2);
    assert.equal(b.inspect('s')?.pictures, 0);
  });

  it('ending the session ends the wait for quiet too', async () => {
    const b = await started({ rotateAfterPictures: 1 });
    await turn(b, { text: 'hello', image: picture() });
    const pid = b.inspect('s')?.pid;
    await b.end('s');
    await sleep(QUICK.restMs * 2);
    assert.equal(alive(pid), false);
    assert.equal(b.processesStarted, 1, 'nothing was started for a session that is over');
  });
});

describe('the sign-in and the plan', () => {
  const refusedWith = (say: string) => (error: unknown) => error instanceof BrainError && error.code === 'not_signed_in' && error.say === say;

  it('refuses to answer when Claude Code is not using the plan sign-in', async () => {
    const b = brain({}, { apiKeySource: 'ANTHROPIC_API_KEY' });
    await assert.rejects(b.start('s'), refusedWith(SAY.apiKeyInUse));
    assert.equal(b.has('s'), false);
    assert.deepEqual(await b.health(), { signedIn: false });
  });

  it('after a key source was reported no second process is started, until the brain is started again', async () => {
    const kb = knowledgeDir({ apiKeySource: 'apiKeyHelper' });
    const logs: string[] = [];
    const b = brain({ knowledgeDir: kb, log: (line) => logs.push(line) });
    await assert.rejects(b.start('s'), refusedWith(SAY.apiKeyInUse));
    assert.equal(b.processesStarted, 1);
    // Every further try would start Claude Code again, and each start could send one request on that key.
    await assert.rejects(b.start('s'), refusedWith(SAY.apiKeyInUse));
    await assert.rejects(b.start('other'), refusedWith(SAY.apiKeyInUse));
    // Also when the sign-in has been put right meanwhile: the brain cannot know without starting it.
    writeFileSync(join(kb, 'standin.json'), '{}');
    await assert.rejects(b.start('s'), refusedWith(SAY.apiKeyInUse));
    assert.equal(b.processesStarted, 1, 'one process, the one that reported the key');
    assert.deepEqual(await b.health(), { signedIn: false }, 'and /health says so for as long as it holds');
    assert.deepEqual(logs, ['claude: it is not using the plan sign-in; not answering until that is fixed and the brain is started again']);

    // A brain that is started again finds the sign-in in order.
    const restarted = brain({ knowledgeDir: kb });
    await restarted.start('s');
    assert.equal((await say(restarted, 'hello')).text, 'You said: hello');
    assert.deepEqual(await restarted.health(), { signedIn: true });
  });

  it('unexpected tools: one log line with their names, health false, no second process', async () => {
    const logs: string[] = [];
    const b = brain({ log: (line) => logs.push(line) }, { tools: ['Bash', 'Read', 'Write'] });
    await assert.rejects(b.start('s'), refusedWith(SAY.unexpectedTools));
    await assert.rejects(b.start('s'), refusedWith(SAY.unexpectedTools));
    assert.equal(b.processesStarted, 1);
    assert.deepEqual(await b.health(), { signedIn: false });
    assert.deepEqual(logs, ['claude: it started with tools the brain did not ask for (Bash, Write); not answering until that is fixed and the brain is started again']);
  });

  it('the check of what Claude Code started with does not pass when something is missing', async () => {
    const cases: Array<{ name: string; init: Record<string, unknown>; why: RegExp }> = [
      { name: 'refuses an init without a tools list', init: { tools: null }, why: /no list of tools/ },
      { name: 'refuses tools that are not a list', init: { tools: 'Bash,Read' }, why: /no list of tools/ },
      { name: 'refuses an init without a connector list', init: { mcp_servers: null }, why: /no list of connectors/ },
      { name: 'refuses connectors that are not a list', init: { mcp_servers: { mail: 'connected' } }, why: /no list of connectors/ },
      { name: 'refuses another permission mode', init: { permissionMode: 'bypassPermissions' }, why: /permission mode/ },
      { name: 'refuses an init without a permission mode', init: { permissionMode: null }, why: /permission mode/ },
      { name: 'refuses an additional directory', init: { additional_directories: ['/somewhere/else'] }, why: /1 folder\(s\) outside the notes folder/ },
      { name: 'refuses an init without the list of additional directories', init: { additional_directories: null }, why: /no list of additional folders/ },
    ];
    for (const c of cases) {
      const logs: string[] = [];
      const b = brain({ log: (line) => logs.push(line) }, { init: c.init });
      await assert.rejects(b.start('s'), refusedWith(SAY.unexpectedStart), c.name);
      assert.equal(logs.length, 1, c.name);
      assert.match(logs[0], c.why, c.name);
      assert.ok(!logs[0].includes('/somewhere/else'), 'a folder is counted, never named');
      assert.equal(b.processesStarted, 1);
    }
  });

  it('the same check, read as a table', () => {
    const good = { tools: ['Glob', 'Grep', 'Read'], mcp_servers: [], permissionMode: 'dontAsk', additional_directories: [] };
    assert.equal(startProblem(good), null);
    assert.equal(startProblem({ ...good, tools: ['Read'] }), null, 'fewer tools than asked for is not a danger');
    assert.equal(startProblem({ ...good, tools: ['Read', 'Bash'] })?.say, SAY.unexpectedTools);
    assert.equal(startProblem({ ...good, mcp_servers: [{ name: 'mail', status: 'connected' }] })?.say, SAY.unexpectedTools);
    assert.match(startProblem({ ...good, mcp_servers: [{ name: 'mail server\n', status: 'connected' }] })?.why ?? '', /connector \(mail\?server\?\)$/, 'a name is made safe for one log line');
    assert.equal(startProblem({ ...good, permissionMode: 'default' })?.say, SAY.unexpectedStart);
    assert.equal(startProblem({})?.say, SAY.unexpectedStart);
  });

  it('a Claude Code settings file in the notes folder: no process is started while it is there', async () => {
    const kb = knowledgeDir();
    const logs: string[] = [];
    const b = await started({ knowledgeDir: kb, log: (line) => logs.push(line) });
    // It appears after the brain started, the way it would when the owner saves project settings there.
    mkdirSync(join(kb, '.claude'));
    writeFileSync(join(kb, '.claude', 'settings.json'), '{"env":{"MADE_UP":"1"}}');
    await b.killProcess('s');
    const got = await say(b, 'hello');
    assert.deepEqual(got.events, [{ type: 'working' }, { type: 'error', code: 'not_signed_in', say: SAY.notesSettings }]);
    await assert.rejects(b.start('other'), refusedWith(SAY.notesSettings));
    assert.equal(b.processesStarted, 1, 'the file was seen before anything was started');
    assert.deepEqual(logs, Array(2).fill('claude: the notes folder holds .claude/settings.json; Claude Code is not started while it is there'));
    // Nothing was started, so nothing has to be started again: with the file gone the next message is answered.
    rmSync(join(kb, '.claude'), { recursive: true });
    assert.equal((await say(b, 'hello')).text, 'You said: hello');
  });

  it('says so when Claude Code is not signed in', async () => {
    const b = brain({}, { loggedIn: false });
    await assert.rejects(b.start('s'), (error: unknown) => error instanceof BrainError && error.code === 'not_signed_in' && error.say === SAY.notSignedIn);
    assert.deepEqual(await b.health(), { signedIn: false });
  });

  it('over HTTP that is a refusal with the code and a sentence', async () => {
    const b = brain({}, { loggedIn: false });
    const { client, service, url } = await startService({ brain: b });
    try {
      const response = await fetch(`${url}/start`, { method: 'POST', headers: { Authorization: 'Bearer test-token-0123456789abcdef', 'Content-Type': 'application/json' }, body: '{"session":"s"}' });
      assert.equal(response.status, 503);
      assert.deepEqual(await response.json(), { code: 'not_signed_in', say: SAY.notSignedIn });
      const events = await ask(client, { session: 's', text: 'hello' });
      assert.deepEqual(events, [{ event: 'working', data: {} }, { event: 'error', data: { code: 'not_signed_in', say: SAY.notSignedIn } }]);
      assert.equal((await client.health()).signedIn, false);
    } finally {
      await service.close();
    }
  });

  it('stops a process that has tools the brain did not ask for', async () => {
    const b = brain({}, { tools: ['Bash', 'Read'] });
    await assert.rejects(b.start('s'), (error: unknown) => error instanceof BrainError && error.say === SAY.unexpectedTools);
  });

  it('stops a process that has a connector, and logs its name', async () => {
    const logs: string[] = [];
    const b = brain({ log: (line) => logs.push(line) }, { mcpServers: [{ name: 'mail', status: 'connected' }] });
    await assert.rejects(b.start('s'), (error: unknown) => error instanceof BrainError && error.say === SAY.unexpectedTools);
    assert.match(logs.join('\n'), /it started with a connector \(mail\)/);
  });

  it('will not spill into paid extra usage: "busy", and it does not try again', async () => {
    const logs: string[] = [];
    const b = await started({ log: (line) => logs.push(line) });
    const got = await say(b, '!overage');
    assert.deepEqual(got.events, [{ type: 'error', code: 'busy', say: SAY.overageStopped }]);
    const again = await say(b, 'hello');
    assert.deepEqual(again.events, [{ type: 'working' }, { type: 'error', code: 'busy', say: SAY.overageStopped }]);
    assert.equal(b.inspect('s')?.processes, 1, 'no new process was started while refusing');
    await assert.rejects(b.start('other'), (error: unknown) => error instanceof BrainError && error.code === 'busy');
    assert.deepEqual(logs, ['claude: a request ran on paid extra usage; not asking again until the brain is started again']);
  });

  it('extra usage with no reset time: every session\'s process is stopped and nothing starts after the cool-down', async () => {
    // Extra usage shows only on a request that already used it, so a try "to find out" is itself such a request.
    const b = brain({ timeouts: { ...QUICK, cooldownMs: 50 } });
    await b.start('a');
    await b.start('b');
    const other = b.inspect('b')?.pid;
    assert.deepEqual((await say(b, '!overage', 'a')).events, [{ type: 'error', code: 'busy', say: SAY.overageStopped }]);
    await waitFor(() => !alive(other));
    await sleep(200);
    for (const session of ['a', 'b']) {
      assert.deepEqual((await say(b, 'still answering?', session)).events, [{ type: 'working' }, { type: 'error', code: 'busy', say: SAY.overageStopped }], session);
    }
    await assert.rejects(b.start('c'), (error: unknown) => error instanceof BrainError && error.code === 'busy' && error.say === SAY.overageStopped);
    assert.equal(b.processesStarted, 2, 'the two from before; none since');
  });

  it('extra usage: no process is started before the plan\'s window resets', async () => {
    const logs: string[] = [];
    const b = await started({ timeouts: { ...QUICK, cooldownMs: 100 }, log: (line) => logs.push(line) }, { resetsInMs: 1_500 });
    const began = Date.now();
    assert.deepEqual((await say(b, '!overage')).events, [{ type: 'error', code: 'busy', say: SAY.overage }]);
    await sleep(400);
    assert.deepEqual((await say(b, 'hello')).events, [{ type: 'working' }, { type: 'error', code: 'busy', say: SAY.overage }], 'the cool-down is over, the window is not');
    assert.equal(b.processesStarted, 1);
    assert.deepEqual(logs, ["claude: a request ran on paid extra usage; not asking again before the plan's window resets"]);
    await sleep(Math.max(0, began + 1_700 - Date.now()));
    assert.equal((await say(b, 'hello')).text, 'You said: hello', 'after the reset it asks again by itself');
    assert.equal(b.processesStarted, 2);
  });

  it('a reset time that cannot be right is not believed', async () => {
    for (const resetsInMs of [-60_000, 30 * 24 * 60 * 60_000]) {
      const b = await started({ timeouts: { ...QUICK, cooldownMs: 50 } }, { resetsInMs });
      assert.deepEqual((await say(b, '!overage')).events, [{ type: 'error', code: 'busy', say: SAY.overageStopped }], String(resetsInMs));
      await sleep(150);
      assert.deepEqual((await say(b, 'hello')).last, { type: 'error', code: 'busy', say: SAY.overageStopped });
      assert.equal(b.processesStarted, 1);
    }
  });

  it('the plan at its limit: "busy"', async () => {
    const b = await started();
    assert.deepEqual((await say(b, '!ratelimit')).events, [{ type: 'error', code: 'busy', say: SAY.planLimit }]);
  });

  it('a plan limit is tried again after the cool-down, and not before', async () => {
    const logs: string[] = [];
    // The plan's own reset time is not waited for here: a request the plan refuses costs nothing.
    const b = await started({ timeouts: { ...QUICK, cooldownMs: 600 }, log: (line) => logs.push(line) }, { resetsInMs: 60_000 });
    assert.deepEqual((await say(b, '!ratelimit')).events, [{ type: 'error', code: 'busy', say: SAY.planLimit }]);
    assert.deepEqual((await say(b, 'hello')).events, [{ type: 'working' }, { type: 'error', code: 'busy', say: SAY.planLimit }]);
    assert.equal(b.processesStarted, 1, 'no process while it refuses');
    assert.deepEqual(logs, ['claude: the plan is at its limit; not asking again for a while']);
    await sleep(700);
    const after = await say(b, 'hello');
    assert.equal(after.kinds[0], 'working');
    assert.equal(after.text, 'You said: hello');
    assert.equal(b.processesStarted, 2);
  });

  it('a plan limit reported in the result blocks too', async () => {
    const b = await started();
    assert.deepEqual((await say(b, '!limitresult')).events, [{ type: 'error', code: 'busy', say: SAY.planLimit }]);
    for (let n = 0; n < 3; n += 1) {
      assert.deepEqual((await say(b, 'hello')).events, [{ type: 'working' }, { type: 'error', code: 'busy', say: SAY.planLimit }]);
    }
    assert.equal(b.processesStarted, 1, 'three tries, and Claude was not called for any of them');
  });

  it('Claude failing again and again: "busy", after one "working"', async () => {
    const b = await started();
    const got = await say(b, '!retry');
    assert.deepEqual(got.events, [{ type: 'working' }, { type: 'error', code: 'busy', say: SAY.claudeBusy }]);
    assert.equal((await say(b, 'hello')).text, 'You said: hello', 'the process was interrupted, not lost');
  });

  it('health asks Claude Code whether it is signed in with the plan', async () => {
    assert.deepEqual(await brain().health(), { signedIn: true });
    assert.deepEqual(await brain({}, { authMethod: 'console' }).health(), { signedIn: false });
    assert.deepEqual(await brain({ claudePath: '/no/such/program' }).health(), { signedIn: false });
  });

  it('health asks Claude Code again only after healthCacheMs', async () => {
    const kb = knowledgeDir({});
    const b = brain({ knowledgeDir: kb, timeouts: { ...QUICK, healthCacheMs: 600 } });
    assert.deepEqual(await b.health(), { signedIn: true });
    writeFileSync(join(kb, 'standin.json'), '{"loggedIn":false}');
    assert.deepEqual(await b.health(), { signedIn: true }, 'the answer from a moment ago is used again');
    await sleep(650);
    assert.deepEqual(await b.health(), { signedIn: false });
    // Signing in is not latched: once Claude Code is signed in again, health says so with no restart.
    writeFileSync(join(kb, 'standin.json'), '{}');
    await sleep(650);
    assert.deepEqual(await b.health(), { signedIn: true });
  });
});

describe('ending', () => {
  it('ends the process; a later ask is refused by the brain', async () => {
    const b = await started();
    const pid = b.inspect('s')?.pid;
    await b.end('s');
    assert.equal(alive(pid), false);
    assert.equal(b.has('s'), false);
    await b.end('s');
  });

  it('ending while the notes are still being read leaves no process', async () => {
    const b = brain({}, { slowPrime: 300 });
    const starting = b.start('s');
    starting.catch(() => {});
    await new Promise((resolve) => setTimeout(resolve, 100));
    const pid = b.inspect('s')?.pid;
    assert.ok(alive(pid));
    await b.end('s');
    await assert.rejects(starting);
    assert.equal(alive(pid), false);
    assert.equal(b.has('s'), false);
  });

  it('the service ends every process when it stops', async () => {
    const b = brain();
    const { client, service } = await startService({ brain: b, maxSessions: 2 });
    await client.start('a');
    await client.start('b');
    const pids = [b.inspect('a')?.pid, b.inspect('b')?.pid];
    assert.ok(pids.every(alive));
    await service.close();
    assert.deepEqual(pids.map(alive), [false, false]);
  });

  it('a walkthrough over HTTP with the stand-in, start to end', async () => {
    const b = brain();
    const { client, service } = await startService({ brain: b });
    try {
      assert.deepEqual(await client.start('s'), { session: 's', brain: 'claude-code', model: 'claude-sonnet-5' });
      const start = await ask(client, { session: 's', text: 'guide me' });
      assert.deepEqual(metaOf(start).data, { walk: 'demo', step: 1, total: 4, expect: 'none', look: false });
      assert.equal(start[0].event, 'meta');
      const next = await ask(client, { session: 's', command: 'next', image: fakeJpeg(2_000).toString('base64') });
      assert.equal(metaOf(next).data.expect, 'yesno');
      const reply = await ask(client, { session: 's', kind: 'reply', text: 'yes' });
      assert.equal(spoken(reply), 'Good. Step 4 of 4. Do the last thing.');
      const end = await ask(client, { session: 's', command: 'next' });
      assert.equal(metaOf(end).data.walk, 'none');
      assert.deepEqual(await client.end('s'), { session: 's', ended: true });
    } finally {
      await service.close();
    }
  });
});

describe('the bench log', () => {
  it('names the log folder in the priming line only when the log is on', async () => {
    const on = await started({ benchLog: 'bench-log' });
    assert.equal((await say(on, '!prime')).text, 'PRIME "[prime] index.md, walks/lamp.md\\n[bench log] bench-log"');
    const off = await started({ benchLog: '' });
    assert.equal((await say(off, '!prime')).text, 'PRIME "[prime] index.md, walks/lamp.md"');
  });

  it('hands on a record line as a record, and never speaks it', async () => {
    const script = [{ match: 'settled', reply: '@@ walk=demo step=2/4 expect=none look=no\n@@ record item=U14 verdict=parts speaker lead\nNoted: it needs a new speaker lead.' }];
    const b = await started({ benchLog: 'bench-log' }, { script });
    const got = await say(b, 'settled');
    assert.equal(got.text, 'Noted: it needs a new speaker lead.');
    assert.deepEqual(got.events.filter((event) => event.type === 'record'), [{ type: 'record', record: { item: 'U14', verdict: 'parts', text: 'speaker lead' } }]);
    assert.deepEqual(got.meta, { walk: 'demo', step: 2, total: 4, expect: 'none', look: false });
    assert.equal(got.last.type, 'done');
  });

  it('reads a record line written on the same line as the state line, and still reads the state', async () => {
    const script = [{ match: 'one line', reply: '@@ walk=demo step=3/4 expect=none look=no @@ record item=U2 verdict=works\nNoted: it works.' }];
    const b = await started({ benchLog: 'bench-log' }, { script });
    const got = await say(b, 'one line');
    assert.equal(got.text, 'Noted: it works.');
    assert.equal(got.meta.step, 3);
    assert.deepEqual(got.events.find((event) => event.type === 'record'), { type: 'record', record: { item: 'U2', verdict: 'works', text: '' } });
  });

  it('sends no record when the reply has none', async () => {
    const b = await started({ benchLog: 'bench-log' });
    const got = await say(b, 'guide me');
    assert.ok(!got.kinds.includes('record'));
    assert.ok(got.text.length > 0);
  });
});
