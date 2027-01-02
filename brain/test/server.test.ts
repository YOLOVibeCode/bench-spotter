// The four calls and the five events, over real HTTP on this computer, with the fake brain behind them.

import assert from 'node:assert/strict';
import { chmodSync, existsSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { request } from 'node:http';
import { join } from 'node:path';
import { after, describe, it } from 'node:test';
import { BenchLog, SHEET_FILE, dayOf } from '../src/benchlog.ts';
import { FakeBrain } from '../src/brains/fake.ts';
import { BrainClient, Refused } from '../src/desk/client.ts';
import type { ServerEvent } from '../src/desk/client.ts';
import { BrainError, LIMITS, SAY } from '../src/protocol.ts';
import type { WalkPlace } from '../src/protocol.ts';
import { createService } from '../src/server.ts';
import { TEST_TOKEN, ask, claudeBrain, cleanUp, collect, fakeJpeg, metaOf, raw, spoken, startService, tempDir, waitFor } from './support/helpers.ts';
import type { Running } from './support/helpers.ts';

const running: Running[] = [];
async function service(options: Parameters<typeof startService>[0] = {}): Promise<Running> {
  const r = await startService(options);
  running.push(r);
  return r;
}

after(async () => {
  for (const r of running) await r.service.close();
  cleanUp();
});

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

async function refusal(response: Response): Promise<{ status: number; code: string; say: string }> {
  const body = (await response.json()) as { code: string; say: string };
  assert.equal(typeof body.say, 'string');
  assert.ok(body.say.length > 10, 'a refusal carries a sentence to speak');
  return { status: response.status, ...body };
}

describe('the token', () => {
  it('every call is refused without it, with a code and a sentence', async () => {
    const { url } = await service();
    for (const [method, path] of [['GET', '/health'], ['POST', '/start'], ['POST', '/ask'], ['POST', '/end']]) {
      const none = await refusal(await raw(url, path, { method, token: null, body: method === 'POST' ? '{}' : undefined }));
      assert.deepEqual([none.status, none.code], [401, 'unauthorized'], `${method} ${path} without a token`);
      const wrong = await refusal(await raw(url, path, { method, token: `${TEST_TOKEN}x`, body: method === 'POST' ? '{}' : undefined }));
      assert.deepEqual([wrong.status, wrong.code], [401, 'unauthorized'], `${method} ${path} with a wrong token`);
    }
  });

  it('a refusal never repeats the token', async () => {
    const { url } = await service();
    const text = await (await raw(url, '/health', { token: 'some-wrong-token-value' })).text();
    assert.ok(!text.includes('some-wrong-token-value') && !text.includes(TEST_TOKEN));
  });
});

describe('GET /health', () => {
  it('returns the version, the brain, the model and the sign-in', async () => {
    const { client } = await service();
    assert.deepEqual(await client.health(), { version: '0.0.0-test', brain: 'fake', model: 'fake', signedIn: true, benchLog: false });
  });
});

describe('POST /start and POST /end', () => {
  it('starts a session and says which brain and model answer', async () => {
    const { client, service: s } = await service();
    assert.deepEqual(await client.start('session-1'), { session: 'session-1', brain: 'fake', model: 'fake' });
    assert.deepEqual(s.sessionIds(), ['session-1']);
  });

  it('starting the same session twice keeps its conversation', async () => {
    const { client } = await service();
    await client.start('s1');
    await ask(client, { session: 's1', text: 'guide me' });
    await client.start('s1');
    const where = await ask(client, { session: 's1', command: 'where' });
    assert.equal(metaOf(where).data.step, 1);
  });

  it('one live session: starting a new one ends the old one', async () => {
    const { client, service: s, brain } = await service();
    await client.start('old');
    await client.start('new');
    assert.deepEqual(s.sessionIds(), ['new']);
    assert.equal(brain.has('old'), false);
  });

  it('two live sessions when the settings allow two', async () => {
    const { client, service: s } = await service({ maxSessions: 2 });
    await client.start('a');
    await client.start('b');
    assert.deepEqual(s.sessionIds().sort(), ['a', 'b']);
    await client.start('c');
    assert.deepEqual(s.sessionIds().sort(), ['b', 'c']);
  });

  it('a second start that is refused leaves the live session alone', async () => {
    // One live session. A second client asks for another one, and the brain cannot start it just now.
    const brain = new FakeBrain({ delayMs: 2 });
    const start = brain.start.bind(brain);
    brain.start = async (session: string, resume?: WalkPlace) => {
      if (session === 'other') throw new BrainError('busy', SAY.claudeBusy);
      return start(session, resume);
    };
    const { client, service: s, logs } = await service({ brain });
    await client.start('bench');
    await ask(client, { session: 'bench', text: 'guide me' });
    await assert.rejects(client.start('other'), (error: unknown) => error instanceof Refused && error.status === 503 && error.code === 'busy');
    assert.deepEqual(s.sessionIds(), ['bench']);
    assert.equal(brain.has('bench'), true);
    assert.equal(metaOf(await ask(client, { session: 'bench', command: 'where' })).data.step, 1, 'and its walkthrough is where it was');
    assert.ok(logs.includes('start failed: busy'), 'the refused start is in the log');
    assert.ok(!logs.some((line) => /took its place/.test(line)));
  });

  it('ends a session, and ending it again is not an error', async () => {
    const { client, service: s, brain } = await service();
    await client.start('s1');
    assert.deepEqual(await client.end('s1'), { session: 's1', ended: true });
    assert.deepEqual(s.sessionIds(), []);
    assert.equal(brain.has('s1'), false);
    assert.deepEqual(await client.end('s1'), { session: 's1', ended: false });
  });

  it('refuses a session id that is missing or odd', async () => {
    const { url } = await service();
    for (const body of ['{}', '{"session":""}', '{"session":"has spaces"}', '{"session":42}', `{"session":"${'x'.repeat(65)}"}`]) {
      const got = await refusal(await raw(url, '/start', { body }));
      assert.deepEqual([got.status, got.code], [400, 'bad_request'], body);
    }
  });
});

describe('POST /ask: the events', () => {
  it('meta comes before any text, text comes in pieces, done carries the timings', async () => {
    const { client } = await service();
    await client.start('s1');
    const events = await ask(client, { session: 's1', text: 'what is this connector for?' });
    const kinds = events.map((event) => event.event);
    assert.equal(kinds[0], 'meta');
    assert.equal(kinds[kinds.length - 1], 'done');
    assert.ok(kinds.filter((kind) => kind === 'text').length > 5);
    assert.deepEqual(events[0].data, { walk: 'none', step: 0, total: 0, expect: 'none', look: false });
    assert.equal(spoken(events), 'This is the fake brain. No picture came with your question. You asked: what is this connector for?');
    const done = events[events.length - 1] as ServerEvent & { event: 'done' };
    assert.equal(done.data.interrupted, false);
    assert.ok(Number.isInteger(done.data.firstTextMs) && (done.data.firstTextMs as number) >= 0);
    assert.ok(done.data.totalMs >= (done.data.firstTextMs as number));
  });

  it('is a server-sent event stream that nothing may cache', async () => {
    const { url } = await service();
    const response = await raw(url, '/ask', { body: JSON.stringify({ session: 's1', text: 'hello', kind: 'question' }) });
    assert.equal(response.status, 200);
    assert.match(response.headers.get('content-type') ?? '', /^text\/event-stream/);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    const text = await response.text();
    assert.match(text, /^: open\n\n/);
    assert.match(text, /event: meta\ndata: \{"walk":"none","step":0,"total":0,"expect":"none","look":false\}\n\n/);
    assert.match(text, /event: text\ndata: \{"text":"This "\}\n\n/);
    assert.match(text, /event: done\ndata: \{"interrupted":false,"firstTextMs":\d+,"totalMs":\d+\}\n\n$/);
  });

  it('a walkthrough: meta switches it on, a command moves it, a reply answers its check', async () => {
    const { client } = await service();
    await client.start('s1');
    const start = await ask(client, { session: 's1', text: 'guide me through the lamp' });
    assert.deepEqual(metaOf(start).data, { walk: 'lamp-check', step: 1, total: 5, expect: 'none', look: false });
    const next = await ask(client, { session: 's1', command: 'next', text: 'okay next' });
    assert.deepEqual(metaOf(next).data, { walk: 'lamp-check', step: 2, total: 5, expect: 'yesno', look: false });
    const reply = await ask(client, { session: 's1', kind: 'reply', text: 'yes' });
    assert.equal(metaOf(reply).data.step, 4);
    for (const [command, step] of [['back', 2], ['where', 2], ['more', 2], ['look', 2]] as const) {
      assert.equal(metaOf(await ask(client, { session: 's1', command })).data.step, step, command);
    }
    const left = await ask(client, { session: 's1', command: 'leave' });
    assert.equal(metaOf(left).data.walk, 'none');
  });

  it('takes a picture and a request for the long answer', async () => {
    const { client } = await service();
    await client.start('s1');
    const picture = fakeJpeg(30 * 1024).toString('base64');
    const events = await ask(client, { session: 's1', text: 'what colour is the wire?', image: picture, detail: 'long' });
    assert.match(spoken(events), /A picture of 30 kilobytes came with your question\..*This is the end of the long answer\./);
  });

  it('the working event passes through', async () => {
    const { client } = await service();
    await client.start('s1');
    const events = await ask(client, { session: 's1', text: 'fake working' });
    assert.deepEqual(events.slice(0, 2).map((event) => event.event), ['working', 'meta']);
    assert.deepEqual(events[0].data, {});
  });

  it('an error ends the stream with a code and a sentence, and no done', async () => {
    const { client } = await service();
    await client.start('s1');
    for (const code of ['not_signed_in', 'busy', 'timeout', 'brain_restarted', 'bad_request']) {
      const events = await ask(client, { session: 's1', text: `fake error ${code}` });
      assert.deepEqual(events, [{ event: 'error', data: { code, say: `This is the fake error ${code.replaceAll('_', ' ')}.` } }]);
    }
  });

  it('a session that was never started is started by the first ask', async () => {
    const { client, service: s } = await service();
    const events = await ask(client, { session: 'fresh', text: 'hello' });
    assert.deepEqual(events.slice(0, 2).map((event) => event.event), ['working', 'meta']);
    assert.equal(events[events.length - 1].event, 'done');
    assert.deepEqual(s.sessionIds(), ['fresh']);
  });

  it('"working" comes at most once in an answer', async () => {
    const { client } = await service();
    const events = await ask(client, { session: 'fresh-too', text: 'fake working' });
    assert.equal(events.filter((event) => event.event === 'working').length, 1);
    assert.equal(events[events.length - 1].event, 'done');
  });

  it('a place the app remembered is taken up when the brain has lost the session', async () => {
    const { client } = await service();
    const events = await ask(client, { session: 'after-restart', command: 'where', resume: { walk: 'lamp-check', step: 4, total: 5 } });
    assert.deepEqual(metaOf(events).data, { walk: 'lamp-check', step: 4, total: 5, expect: 'none', look: true });
  });

  it('sends a comment line while an answer is open, so the link stays up', async () => {
    const { url } = await service({ pingMs: 20, brain: new FakeBrain({ delayMs: 5 }) });
    const response = await raw(url, '/ask', { body: JSON.stringify({ session: 's1', text: 'fake slow', kind: 'question' }) });
    const text = await response.text();
    assert.ok((text.match(/^: ping$/gm) ?? []).length >= 3, 'several keep-alive lines');
    assert.match(text, /event: done/);
  });
});

describe('POST /ask: one answer at a time', () => {
  it('a second ask replaces the one still running', async () => {
    const { client } = await service({ brain: new FakeBrain({ delayMs: 10 }) });
    await client.start('s1');
    const first = collect(client.ask({ session: 's1', text: 'fake slow', kind: 'question' }));
    await new Promise((resolve) => setTimeout(resolve, 150));
    const second = await ask(client, { session: 's1', text: 'and the one next to it?' });
    const firstEvents = await first;

    const firstDone = firstEvents[firstEvents.length - 1] as ServerEvent & { event: 'done' };
    assert.equal(firstDone.event, 'done');
    assert.equal(firstDone.data.interrupted, true);
    assert.ok(firstEvents.filter((event) => event.event === 'text').length > 0, 'the first answer had begun');
    const secondDone = second[second.length - 1] as ServerEvent & { event: 'done' };
    assert.equal(secondDone.data.interrupted, false);
    assert.match(spoken(second), /You asked: and the one next to it\?/);
  });

  it('three asks in a row: only the last one is answered in full', async () => {
    const { client } = await service({ brain: new FakeBrain({ delayMs: 10 }) });
    await client.start('s1');
    const one = collect(client.ask({ session: 's1', text: 'fake slow one', kind: 'question' }));
    await new Promise((resolve) => setTimeout(resolve, 60));
    const two = collect(client.ask({ session: 's1', text: 'fake slow two', kind: 'question' }));
    const three = collect(client.ask({ session: 's1', text: 'three', kind: 'question' }));
    const ends = (await Promise.all([one, two, three])).map((events) => (events[events.length - 1] as ServerEvent & { event: 'done' }).data.interrupted);
    assert.deepEqual(ends, [true, true, false]);
  });

  it('closing the connection cancels the answer', async () => {
    const brain = new FakeBrain({ delayMs: 10 });
    let cancelled = 0;
    const cancel = brain.cancel.bind(brain);
    brain.cancel = async (session: string) => {
      cancelled += 1;
      return cancel(session);
    };
    const { client } = await service({ brain });
    await client.start('s1');
    const abort = new AbortController();
    let seen = 0;
    await assert.rejects(async () => {
      for await (const event of client.ask({ session: 's1', text: 'fake slow', kind: 'question' }, abort.signal)) {
        if (event.event === 'text') seen += 1;
        if (seen === 3) abort.abort();
      }
    });
    await waitFor(() => cancelled > 0);
    // The brain is free again at once: the next answer is not held up behind the cancelled one.
    const started = Date.now();
    const next = await ask(client, { session: 's1', text: 'hello again' });
    assert.equal(next[next.length - 1].event, 'done');
    assert.ok(Date.now() - started < 1_000);
  });

  it('ending the session stops the answer that is running', async () => {
    const { client } = await service({ brain: new FakeBrain({ delayMs: 10 }) });
    await client.start('s1');
    const running = collect(client.ask({ session: 's1', text: 'fake slow', kind: 'question' }));
    await new Promise((resolve) => setTimeout(resolve, 100));
    await client.end('s1');
    const events = await running;
    assert.deepEqual((events[events.length - 1] as ServerEvent & { event: 'done' }).data.interrupted, true);
  });
});

describe('a "next" that was replaced or cancelled does not count', () => {
  const next = { session: 's', kind: 'command', command: 'next', text: '' } as const;

  it('two "next" 0, 30 and 150 ms apart end on step 2', async () => {
    for (const gap of [0, 30, 150]) {
      // The stand-in for Claude Code takes 60 ms for each piece of its answer to "next".
      const { client } = await service({ brain: claudeBrain({}, { delayMs: 60, delayMatch: 'next$' }) });
      await client.start('s');
      await ask(client, { session: 's', text: 'guide me' });
      const first = collect(client.ask(next));
      if (gap) await sleep(gap);
      const second = await ask(client, next);
      const firstEvents = await first;
      assert.equal((firstEvents[firstEvents.length - 1] as ServerEvent & { event: 'done' }).data.interrupted, true, `${gap} ms`);
      assert.equal(spoken(second), 'Step 2 of 4. Is the lamp on?', `${gap} ms apart: the second "next" gives the step the first was cut off at`);
      assert.deepEqual(metaOf(second).data, { walk: 'demo', step: 2, total: 4, expect: 'yesno', look: false });
    }
  });

  it('the connection closed in the middle of "next", then "next" again: step 2', async () => {
    for (const closeAfter of [20, 150]) {
      const { client } = await service({ brain: claudeBrain({}, { delayMs: 60, delayMatch: 'next$' }) });
      await client.start('s');
      await ask(client, { session: 's', text: 'guide me' });
      const abort = new AbortController();
      const first = collect(client.ask(next, abort.signal)).catch(() => 'closed');
      await sleep(closeAfter);
      abort.abort();
      assert.equal(await first, 'closed');
      assert.equal(spoken(await ask(client, next)), 'Step 2 of 4. Is the lamp on?', `closed after ${closeAfter} ms`);
    }
  });

  it('with the fake brain too', async () => {
    const { client } = await service({ brain: new FakeBrain({ delayMs: 20 }) });
    await client.start('s');
    await ask(client, { session: 's', text: 'guide me' });
    await ask(client, next);
    await ask(client, { session: 's', kind: 'reply', text: 'no' }); // step 3
    const first = collect(client.ask(next));
    await sleep(60);
    const second = await ask(client, next);
    await first;
    assert.equal(metaOf(second).data.step, 4, 'not step 5');
  });
});

describe('POST /ask: limits and refusals', () => {
  const session = 's1';
  const cases: Array<{ name: string; body: Record<string, unknown>; status: number; says: RegExp }> = [
    { name: 'no session', body: { text: 'hello' }, status: 400, says: /session id/ },
    { name: 'no words in a question', body: { session, text: '   ', kind: 'question' }, status: 400, says: /no words/ },
    { name: 'words that are not text', body: { session, text: 42 }, status: 400, says: /no words/ },
    { name: 'a kind that does not exist', body: { session, text: 'hello', kind: 'order' }, status: 400, says: /question, reply or command/ },
    { name: 'a command that does not exist', body: { session, kind: 'command', command: 'jump' }, status: 400, says: /next, back, where, more, look or leave/ },
    { name: 'a command kind with no command', body: { session, kind: 'command' }, status: 400, says: /next, back, where, more, look or leave/ },
    { name: 'a command on a question', body: { session, kind: 'question', text: 'hello', command: 'next' }, status: 400, says: /next, back, where/ },
    { name: 'a detail that does not exist', body: { session, text: 'hello', detail: 'huge' }, status: 400, says: /short or long/ },
    { name: 'words that are too long', body: { session, text: 'x'.repeat(LIMITS.textChars + 1) }, status: 413, says: /too long/ },
    { name: 'a picture that is not base64', body: { session, text: 'hello', image: 'not base64 at all!' }, status: 400, says: /JPEG/ },
    { name: 'a picture that is not a JPEG', body: { session, text: 'hello', image: Buffer.from('GIF89a........').toString('base64') }, status: 400, says: /JPEG/ },
    { name: 'a place to resume that is not a place', body: { session, text: 'hello', resume: { walk: 'x y', step: 1, total: 2 } }, status: 400, says: /resume/ },
  ];
  for (const c of cases) {
    it(`refuses ${c.name}`, async () => {
      const { url } = await service();
      const got = await refusal(await raw(url, '/ask', { body: JSON.stringify(c.body) }));
      assert.deepEqual([got.status, got.code], [c.status, 'bad_request']);
      assert.match(got.say, c.says);
    });
  }

  it('takes a picture of exactly 4 MB and refuses one byte more', async () => {
    const { url, client } = await service();
    await client.start(session);
    const fits = await raw(url, '/ask', { body: JSON.stringify({ session, text: 'look at this', image: fakeJpeg(LIMITS.imageBytes).toString('base64') }) });
    assert.equal(fits.status, 200);
    assert.match(await fits.text(), /event: done/);
    const tooBig = await refusal(await raw(url, '/ask', { body: JSON.stringify({ session, text: 'look at this', image: fakeJpeg(LIMITS.imageBytes + 1).toString('base64') }) }));
    assert.deepEqual([tooBig.status, tooBig.code], [413, 'bad_request']);
    assert.match(tooBig.say, /picture is too large/);
  });

  it('refuses a body larger than the limit', async () => {
    const { url } = await service();
    const huge = await refusal(await raw(url, '/ask', { body: JSON.stringify({ session, text: 'hello', filler: 'x'.repeat(LIMITS.askBodyBytes) }) }));
    assert.deepEqual([huge.status, huge.code], [413, 'bad_request']);
    const start = await refusal(await raw(url, '/start', { body: JSON.stringify({ session, filler: 'x'.repeat(LIMITS.smallBodyBytes) }) }));
    assert.deepEqual([start.status, start.code], [413, 'bad_request']);
  });

  it('refuses a body that is not JSON, or not an object', async () => {
    const { url } = await service();
    for (const body of ['{ nope', '[]', '"text"', '']) {
      const got = await refusal(await raw(url, '/ask', { body, headers: { 'Content-Type': 'application/json' } }));
      assert.deepEqual([got.status, got.code], [400, 'bad_request'], JSON.stringify(body));
    }
  });

  it('refuses calls that do not exist', async () => {
    const { url } = await service();
    assert.equal((await refusal(await raw(url, '/nothing'))).status, 404);
    assert.equal((await refusal(await raw(url, '/ask'))).status, 405);
    assert.equal((await refusal(await raw(url, '/health', { body: '{}' }))).status, 405);
  });

  it('the client turns a refusal into an error with the sentence', async () => {
    const { url } = await service();
    const stranger = new BrainClient(url, 'not-the-token-at-all');
    await assert.rejects(stranger.start('s1'), (error: unknown) => error instanceof Refused && error.status === 401 && error.code === 'unauthorized');
  });
});

describe('sessions nobody ended', () => {
  it('rest after the idle time: the brain is told, and the session stays', async () => {
    const brain = new FakeBrain({ delayMs: 2 });
    const rested: string[] = [];
    brain.rest = async (session: string) => void rested.push(session);
    const { client, service: s, logs } = await service({ idleMinutes: 0.002, brain });
    await client.start('s1');
    await ask(client, { session: 's1', text: 'guide me' });
    await waitFor(() => rested.length >= 1);
    assert.equal(rested[0], 's1');
    assert.ok(logs.some((line) => /nobody called for a while/.test(line)));
    assert.deepEqual(s.sessionIds(), ['s1'], 'the session is not ended');
    assert.equal(brain.has('s1'), true);
    await sleep(300);
    const told = rested.length;
    await sleep(400);
    assert.equal(rested.length, told, 'a session that rests is not told again until somebody calls');
    assert.equal(metaOf(await ask(client, { session: 's1', command: 'where' })).data.step, 1);
    await waitFor(() => rested.length > told);
  });

  it('but not in the middle of an answer', async () => {
    const brain = new FakeBrain({ delayMs: 4 });
    const rested: number[] = [];
    brain.rest = async () => void rested.push(Date.now());
    const { client } = await service({ idleMinutes: 0.002, brain });
    await client.start('s1');
    const events = await ask(client, { session: 's1', text: 'fake slow' });
    const answered = Date.now();
    assert.equal((events[events.length - 1] as ServerEvent & { event: 'done' }).data.interrupted, false);
    await waitFor(() => rested.length > 0);
    assert.ok(rested[0] >= answered, 'the session rested after its answer, not during it');
  });

  it('the idle end closes the conversation but keeps the walkthrough that was left', async () => {
    // Brain A with the stand-in for Claude Code: its process is what the idle time closes.
    const brain = claudeBrain();
    const { client, service: s } = await service({ idleMinutes: 0.005, brain });
    await client.start('s');
    await ask(client, { session: 's', text: 'guide me' });
    await ask(client, { session: 's', command: 'next' });
    assert.equal(spoken(await ask(client, { session: 's', command: 'leave' })), 'Left. I will remember step 2.');
    const pid = brain.inspect('s')?.pid;
    assert.ok(pid);
    await waitFor(() => brain.inspect('s')?.alive === false, 5_000);
    assert.deepEqual(s.sessionIds(), ['s']);

    // The app sends no place for a walkthrough that was left: only the brain knows it.
    const echo = await ask(client, { session: 's', text: '!echo go back to the demo walk' });
    assert.equal(echo[0].event, 'working', 'the app hears that the notes are read again');
    assert.equal(spoken(echo), 'ECHO "[left walk=demo step=2/4] !echo go back to the demo walk"');
    assert.equal(metaOf(await ask(client, { session: 's', text: 'go back to the demo walk' })).data.step, 2);
    assert.notEqual(brain.inspect('s')?.pid, pid);
  });

  it('an answer that ends after /end does not bring the session\'s idle timer back', async () => {
    const brain = new FakeBrain({ delayMs: 10 });
    const rested: string[] = [];
    brain.rest = async (session: string) => void rested.push(session);
    const { client, logs } = await service({ idleMinutes: 0.01, brain });
    await client.start('s1');
    const running = collect(client.ask({ session: 's1', text: 'fake slow', kind: 'question' }));
    await sleep(60);
    await client.end('s1');
    await running;
    await sleep(1_000);
    assert.deepEqual(rested, [], 'no timer is left for a session that is over');
    assert.ok(!logs.some((line) => /nobody called/.test(line)));
  });
});

describe('when the service stops', () => {
  it('closing the service ends an open answer with done or error', async () => {
    for (const words of ['fake slow', 'fake silence']) {
      const r = await startService({ brain: new FakeBrain({ delayMs: 10 }) });
      await r.client.start('s1');
      const open = collect(r.client.ask({ session: 's1', text: words, kind: 'question' }));
      await sleep(150);
      await r.service.close();
      const events = await open; // a broken connection would throw here
      assert.deepEqual(events[events.length - 1].event, 'done', words);
      assert.equal((events[events.length - 1] as ServerEvent & { event: 'done' }).data.interrupted, true, words);
    }
  });

  it('a call during shutdown is refused with busy', async () => {
    const brain = new FakeBrain({ delayMs: 2 });
    const shutdown = brain.shutdown.bind(brain);
    brain.shutdown = async () => {
      await sleep(1_000);
      return shutdown();
    };
    const r = await startService({ brain });
    await r.client.start('s1');
    const closing = r.service.close();
    await sleep(50);
    for (const [path, body] of [['/health', undefined], ['/start', '{"session":"late"}'], ['/ask', '{"session":"s1","text":"hello"}']] as const) {
      const got = await refusal(await raw(r.url, path, { body }));
      assert.deepEqual([got.status, got.code], [503, 'busy'], path);
    }
    await closing;
    assert.equal(brain.has('late'), false);
  });
});

describe('where the brain listens', () => {
  it('only on the address in its settings', async () => {
    const { service: s } = await service();
    const address = s.server.address();
    assert.ok(address && typeof address === 'object');
    assert.equal(address.address, '127.0.0.1');
  });

  it('every spelling of every network is refused, and nothing is opened to find out', async () => {
    // Some of these are an address only once they are looked up, the way listening itself would look them up.
    for (const host of ['0.0.0.0', '::', '[::]', '0', '0.0', '0.0.0', '00.0.0.0', '0x0.0.0.0', '0x0', '::0', '0::', '0:0:0:0:0:0:0:0', '::ffff:0.0.0.0']) {
      const made = createService({ brain: new FakeBrain(), token: TEST_TOKEN, host, port: 0, idleMinutes: 30, maxSessions: 1, version: '0.0.0-test' });
      let listened = false;
      made.server.on('listening', () => {
        listened = true;
      });
      await assert.rejects(made.listen(), /which means every network/, host);
      assert.equal(listened, false, `${host}: the port was never opened`);
      assert.equal(made.server.listening, false, host);
    }
  });

  it('this computer\'s own names still listen', async () => {
    for (const host of ['127.0.0.1', 'localhost']) {
      const r = await service({ host });
      const address = r.service.server.address() as { address: string };
      assert.ok(['127.0.0.1', '::1'].includes(address.address), `${host} listens on ${address.address}`);
      assert.equal((await r.client.health()).brain, 'fake');
    }
  });

  it('says so when the port is taken', async () => {
    const first = await service();
    const port = (first.service.server.address() as { port: number }).port;
    const second = await startService({ port }).then(
      (r) => {
        running.push(r);
        return null;
      },
      (error: Error) => error,
    );
    assert.ok(second instanceof Error);
    assert.match(second.message, new RegExp(`Port ${port} on 127\\.0\\.0\\.1 is already in use`));
  });

  it('a start that fails is logged, inside /ask and as a refused /start', async () => {
    // A Claude Code that leaves at once: what an update looks like that no longer knows an option.
    const program = join(tempDir('dead'), 'claude');
    writeFileSync(program, '#!/bin/sh\nexit 1\n');
    chmodSync(program, 0o755);
    const { client, url, logs } = await service({ brain: claudeBrain({ claudePath: program }) });
    const events = await ask(client, { session: 's', text: 'hello' });
    assert.deepEqual(events, [{ event: 'working', data: {} }, { event: 'error', data: { code: 'brain_restarted', say: SAY.cannotStart } }]);
    assert.deepEqual(logs, ['start failed: brain_restarted']);
    const refused = await refusal(await raw(url, '/start', { body: '{"session":"s"}' }));
    assert.deepEqual(refused, { status: 502, code: 'brain_restarted', say: SAY.cannotStart });
    assert.deepEqual(logs, ['start failed: brain_restarted', 'start failed: brain_restarted']);
  });

  it('answers a body sent in small pieces', async () => {
    const { url } = await service();
    const target = new URL(url);
    const body = JSON.stringify({ session: 'chunky', text: 'hello in pieces', kind: 'question' });
    const text = await new Promise<string>((resolve, reject) => {
      const req = request({ host: target.hostname, port: target.port, path: '/ask', method: 'POST', headers: { Authorization: `Bearer ${TEST_TOKEN}`, 'Content-Type': 'application/json' } }, (res) => {
        let all = '';
        res.setEncoding('utf8');
        res.on('data', (chunk: string) => (all += chunk));
        res.on('end', () => resolve(all));
      });
      req.on('error', reject);
      for (let i = 0; i < body.length; i += 5) req.write(body.slice(i, i + 5));
      req.end();
    });
    assert.match(text, /data: \{"text":"hello "\}\n\nevent: text\ndata: \{"text":"in "\}\n\nevent: text\ndata: \{"text":"pieces"\}/);
  });
});

describe('the bench log', () => {
  function logIn(pictures: 'all' | 'records' | 'none' = 'all'): BenchLog {
    return new BenchLog({ dir: join(tempDir('kb'), 'bench-log'), pictures });
  }
  const today = () => readFileSync(join(logDir, `${dayOf(new Date())}.md`), 'utf8');
  let logDir = '';

  it('health says whether the log is on', async () => {
    const log = logIn();
    const { client } = await service({ benchLog: log });
    assert.equal(((await client.health()) as { benchLog?: boolean }).benchLog, true);
  });

  it('writes the session, each message and answer, the picture and the record; the app is not sent the record', async () => {
    const log = logIn();
    logDir = log.dir;
    const { client } = await service({ benchLog: log });
    await client.start('log1');
    const picture = fakeJpeg(3000);
    const events = await ask(client, { session: 'log1', text: 'fake record U12 parts', image: picture.toString('base64') });
    assert.equal(spoken(events), 'Noted: U12, needs parts.');
    assert.ok(!events.some((event) => (event.event as string) === 'record'), 'records stay on the Mac');
    await ask(client, { session: 'log1', command: 'next' });
    await client.end('log1');

    const text = today();
    assert.match(text, /\*[\d:]+ · A session started\.\*/);
    assert.match(text, /\*\*You:\*\* fake record U12 parts\n\n\*\*Guide:\*\* Noted: U12, needs parts\.\n\n!\[Picture at [\d:]+\]\([\d-]+\/[\d-]+\.jpg\)\n\n> \*\*U12 · Needs parts:\*\* recorded by the fake brain\n/);
    assert.match(text, /\*\*You:\*\* \*\(next\)\*\n\n\*\*Guide:\*\* No walkthrough is in progress\./);
    assert.match(text, /\*[\d:]+ · A session ended\.\*\n\n$/);
    const pictures = readdirSync(join(log.dir, dayOf(new Date())));
    assert.equal(pictures.length, 1);
    assert.deepEqual(readFileSync(join(log.dir, dayOf(new Date()), pictures[0])), picture);
    assert.match(readFileSync(join(log.dir, SHEET_FILE), 'utf8'), /\| U12 \| Needs parts \| recorded by the fake brain \|/);
  });

  it('writes an answer that failed, with what the wearer was told', async () => {
    const log = logIn();
    logDir = log.dir;
    const { client } = await service({ benchLog: log });
    await ask(client, { session: 'log2', text: 'fake error timeout' });
    assert.match(today(), /\*\*You:\*\* fake error timeout\n\n\*\*Guide:\*\* \*\(no answer: This is the fake error timeout\.\)\*/);
  });

  it('a log that cannot be written never stops an answer; the brain says so in its own log', async () => {
    const kb = tempDir('kb');
    writeFileSync(join(kb, 'bench-log'), 'a file where the folder should be');
    const { client, logs } = await service({ benchLog: new BenchLog({ dir: join(kb, 'bench-log'), pictures: 'all' }) });
    const events = await ask(client, { session: 'log3', text: 'fake record U1 works' });
    assert.equal(spoken(events), 'Noted: U1, works.');
    assert.equal(events[events.length - 1].event, 'done');
    await waitFor(() => logs.some((line) => /^bench log: not written \((EEXIST|ENOTDIR)\)$/.test(line)));
  });

  it('without the log, nothing of a session is written', async () => {
    const kb = tempDir('kb');
    const { client } = await service();
    await ask(client, { session: 'log4', text: 'fake record U1 works', image: fakeJpeg(1000).toString('base64') });
    assert.deepEqual(readdirSync(kb), []);
    assert.ok(!existsSync(join(kb, 'bench-log')));
  });
});
