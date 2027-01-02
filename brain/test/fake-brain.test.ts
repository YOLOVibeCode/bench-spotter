import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { FAKE_STEPS, FAKE_WALK, FakeBrain } from '../src/brains/fake.ts';
import type { AskInput, BrainEvent, Command, Meta } from '../src/protocol.ts';
import { collect, fakeJpeg, spoken } from './support/helpers.ts';

interface Answer {
  events: BrainEvent[];
  meta: Meta;
  text: string;
}

async function turn(brain: FakeBrain, input: Partial<AskInput>): Promise<Answer> {
  const events = await collect(brain.ask('s', { text: '', kind: 'question', detail: 'short', ...input }));
  const meta = events.find((event) => event.type === 'meta') as { type: 'meta'; meta: Meta } | undefined;
  return { events, meta: meta?.meta as Meta, text: spoken(events) };
}

const say = (brain: FakeBrain, text: string) => turn(brain, { text });
const reply = (brain: FakeBrain, text: string) => turn(brain, { text, kind: 'reply' });
const command = (brain: FakeBrain, name: Command, extra: Partial<AskInput> = {}) => turn(brain, { kind: 'command', command: name, ...extra });

async function fresh(): Promise<FakeBrain> {
  const brain = new FakeBrain({ delayMs: 0 });
  await brain.start('s');
  return brain;
}

describe('the fake brain: fixed answers', () => {
  it('sends meta first, then text in pieces, then done', async () => {
    const brain = await fresh();
    const { events, meta, text } = await say(brain, 'what is this connector for?');
    assert.equal(events[0].type, 'meta');
    assert.deepEqual(meta, { walk: 'none', step: 0, total: 0, expect: 'none', look: false });
    assert.ok(events.filter((event) => event.type === 'text').length > 5, 'the answer arrives in pieces');
    assert.deepEqual(events[events.length - 1], { type: 'done', interrupted: false });
    assert.equal(text, 'This is the fake brain. No picture came with your question. You asked: what is this connector for?');
  });

  it('says how large the picture was', async () => {
    const brain = await fresh();
    const { text } = await turn(brain, { text: 'what colour is the wire?', image: fakeJpeg(20 * 1024) });
    assert.match(text, /A picture of 20 kilobytes came with your question\./);
  });

  it('gives the long answer on request, in at most eight sentences', async () => {
    const brain = await fresh();
    const short = await say(brain, 'why?');
    const long = await turn(brain, { text: 'why?', detail: 'long' });
    assert.ok(long.text.length > short.text.length);
    assert.ok(long.text.split(/(?<=[.!?])\s+/).length <= 8);
    const more = await command(brain, 'more');
    assert.equal(more.text, long.text);
  });

  it('answers a command outside a walkthrough without starting one', async () => {
    const brain = await fresh();
    for (const name of ['next', 'back', 'where', 'leave'] as Command[]) {
      const got = await command(brain, name);
      assert.match(got.text, /No walkthrough is in progress/);
      assert.equal(got.meta.walk, 'none');
    }
  });

  it('has switches for the app\'s tests', async () => {
    const brain = await fresh();
    const failed = await say(brain, 'fake error timeout');
    assert.deepEqual(failed.events, [{ type: 'error', code: 'timeout', say: 'This is the fake error timeout.' }]);
    const signedOut = await say(brain, 'please fake error not_signed_in now');
    assert.equal((signedOut.events[0] as { code: string }).code, 'not_signed_in');
    const working = await say(brain, 'fake working');
    assert.deepEqual(working.events.map((event) => event.type).slice(0, 2), ['working', 'meta']);
  });

  it('"fake error brain_restarted once" fails the first time and answers the second, with working first', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    const first = await say(brain, 'fake error brain_restarted once');
    assert.deepEqual(first.events, [{ type: 'error', code: 'brain_restarted', say: 'This is the fake error brain restarted.' }]);
    // The app asks once more by itself, with the same words. This time the brain has "started again".
    const second = await say(brain, 'fake error brain_restarted once');
    assert.deepEqual(second.events.map((event) => event.type).slice(0, 2), ['working', 'meta']);
    assert.deepEqual(second.events[second.events.length - 1], { type: 'done', interrupted: false });
    assert.match(second.text, /^This is the fake brain\./);
    assert.equal(second.meta.step, 1, 'the walkthrough is where it was');
    // Each code has its own switch, and without "once" the error comes every time.
    assert.equal((await say(brain, 'fake error timeout once')).events[0].type, 'error');
    assert.equal((await say(brain, 'fake error timeout once')).events[0].type, 'working');
    assert.equal((await say(brain, 'fake error once')).events[0].type, 'error', 'no code: busy');
    assert.equal((await say(brain, 'fake error once')).events[0].type, 'working');
    for (let n = 0; n < 2; n += 1) assert.equal((await say(brain, 'fake error brain_restarted')).events[0].type, 'error');
  });

  it('"fake record" sends a record for the bench log after meta, and says what it noted; a walkthrough stays', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    const got = await say(brain, 'fake record U34 fix');
    assert.deepEqual(got.events.map((event) => event.type).slice(0, 2), ['meta', 'record']);
    assert.deepEqual(got.events[1], { type: 'record', record: { item: 'U34', verdict: 'fix', text: 'recorded by the fake brain' } });
    assert.equal(got.text, 'Noted: U34, needs a fix.');
    assert.equal(got.meta.step, 1);
    const note = await say(brain, 'fake record U34');
    assert.deepEqual(note.events[1], { type: 'record', record: { item: 'U34', text: 'recorded by the fake brain' } });
    assert.equal(note.text, 'Noted: U34.');
  });

  it('"fake reading" waits for a reading and the next reply ends the wait', async () => {
    const brain = await fresh();
    const asked = await say(brain, 'fake reading');
    assert.equal(asked.text, 'What does the label on the bulb say?');
    assert.deepEqual(asked.meta, { walk: 'none', step: 0, total: 0, expect: 'reading', look: false });
    const answered = await reply(brain, 'it says sixty watts');
    assert.match(answered.text, /You asked: it says sixty watts/);
    assert.equal(answered.meta.expect, 'none');
  });

  it('"fake choice" waits for a choice, and a walkthrough stays at its step', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    await command(brain, 'next');
    const asked = await say(brain, 'please fake choice now');
    assert.equal(asked.text, 'Do you want the short list or the long one?');
    assert.deepEqual(asked.meta, { walk: FAKE_WALK, step: 2, total: 5, expect: 'choice', look: false });
    // The reply answers the choice, not the check of step 2: "no" would otherwise move to step 3.
    const answered = await reply(brain, 'no, the short one');
    assert.match(answered.text, /You asked: no, the short one/);
    assert.deepEqual(answered.meta, { walk: FAKE_WALK, step: 2, total: 5, expect: 'yesno', look: false }, 'expect is back to what the step says');
    assert.equal((await reply(brain, 'no')).meta.step, 3, 'and the next reply answers the check again');
    // Something else in between ends the wait as well.
    await say(brain, 'fake reading');
    await command(brain, 'where');
    assert.equal((await reply(brain, 'yes')).meta.walk, FAKE_WALK);
  });

  it('refuses a session that was not started', async () => {
    const brain = new FakeBrain({ delayMs: 0 });
    const events = await collect(brain.ask('nobody', { text: 'hello', kind: 'question', detail: 'short' }));
    assert.equal(events[0].type, 'error');
  });
});

describe('the fake brain: the scripted walkthrough', () => {
  it('walks all five steps with "next" only, and "next" never holds the wearer', async () => {
    const brain = await fresh();
    const start = await say(brain, 'Guide me through checking the lamp.');
    assert.deepEqual(start.meta, { walk: FAKE_WALK, step: 1, total: 5, expect: 'none', look: false });
    assert.equal(start.text, FAKE_STEPS[0].say);

    const two = await command(brain, 'next');
    assert.deepEqual(two.meta, { walk: FAKE_WALK, step: 2, total: 5, expect: 'yesno', look: false });

    // "next" at a check takes the usual outcome and says which one it took.
    const four = await command(brain, 'next');
    assert.equal(four.meta.step, 4);
    assert.match(four.text, /^Taking the bulb as firm\. Step 4 of 5\./);
    assert.equal(four.meta.look, true);

    const five = await command(brain, 'next');
    assert.deepEqual(five.meta, { walk: FAKE_WALK, step: 5, total: 5, expect: 'yesno', look: false });

    const end = await command(brain, 'next');
    assert.equal(end.meta.walk, 'none');
    assert.match(end.text, /The walkthrough is finished\./);
  });

  it('branches on the answer to a check: "yes" skips step 3, "no" does not', async () => {
    const yes = await fresh();
    await say(yes, 'guide me');
    await command(yes, 'next');
    const skipped = await reply(yes, 'yes');
    assert.equal(skipped.meta.step, 4);
    assert.match(skipped.text, /step 3 is skipped/);

    const no = await fresh();
    await say(no, 'guide me');
    await command(no, 'next');
    const three = await reply(no, 'no, it was loose');
    assert.equal(three.meta.step, 3);
    assert.match(three.text, /Step 3 of 5\./);
    const four = await command(no, 'next');
    assert.equal(four.meta.step, 4);
  });

  it('asks again when the reply is neither yes nor no', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    await command(brain, 'next');
    const again = await reply(brain, 'purple');
    assert.equal(again.meta.step, 2);
    assert.equal(again.meta.expect, 'yesno');
    assert.match(again.text, /I did not catch a yes or a no/);
  });

  it('goes back to the step that was given before, also across a skip', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    const first = await command(brain, 'back');
    assert.match(first.text, /^This is the first step\./);
    await command(brain, 'next');
    await reply(brain, 'yes');
    const back = await command(brain, 'back');
    assert.equal(back.meta.step, 2);
    assert.match(back.text, /^Going back\. Step 2 of 5\./);
    const backAgain = await command(brain, 'back');
    assert.equal(backAgain.meta.step, 1);
  });

  it('"where was I" repeats the step and says what comes after', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    await command(brain, 'next');
    const where = await command(brain, 'where');
    assert.equal(where.text, 'You are on step 2 of 5: check that the bulb is firm. After it comes: screw the bulb in.');
    assert.equal(where.meta.step, 2);
    assert.equal(where.meta.expect, 'yesno');
  });

  it('"tell me more" gives the long form of the step and stays on it', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    const more = await command(brain, 'more');
    assert.equal(more.text, FAKE_STEPS[0].more);
    assert.equal(more.meta.step, 1);
  });

  it('"look" says whether a picture came, and stays on the step', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    const blind = await command(brain, 'look');
    assert.match(blind.text, /No picture came with that/);
    assert.equal(blind.meta.look, true);
    const seen = await command(brain, 'look', { image: fakeJpeg(70 * 1024) });
    assert.equal(seen.text, 'A picture of 70 kilobytes came through. That looks right for step 1.');
    assert.equal(seen.meta.step, 1);
  });

  it('a question in the middle is answered and the walkthrough stays where it was', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    await command(brain, 'next');
    const side = await say(brain, 'what is the bulb made of?');
    assert.match(side.text, /^This is the fake brain\./);
    assert.deepEqual(side.meta, { walk: FAKE_WALK, step: 2, total: 5, expect: 'yesno', look: false });
    const next = await command(brain, 'next');
    assert.equal(next.meta.step, 4);
  });

  it('"leave this walk" ends it and remembers the step; coming back restores it', async () => {
    const brain = await fresh();
    await say(brain, 'guide me');
    await command(brain, 'next');
    await reply(brain, 'no');
    const left = await command(brain, 'leave');
    assert.equal(left.meta.walk, 'none');
    assert.equal(left.text, 'Leaving the lamp check. I will remember step 3.');
    const where = await command(brain, 'where');
    assert.match(where.text, /You left the lamp check at step 3/);
    const back = await say(brain, 'go back to the lamp walk');
    assert.equal(back.meta.step, 3);
    assert.match(back.text, /^Back to the lamp check\. Step 3 of 5\./);
  });

  it('the last check ends the walkthrough either way', async () => {
    for (const [answer, words] of [['yes it lights', /the lamp works/], ['no, it stays dark', /tag it/]] as Array<[string, RegExp]>) {
      const brain = await fresh();
      await say(brain, 'guide me');
      await command(brain, 'next');
      await reply(brain, 'yes');
      await command(brain, 'next');
      const end = await reply(brain, answer);
      assert.equal(end.meta.walk, 'none');
      assert.match(end.text, words);
      assert.match(end.text, /The walkthrough is finished\.$/);
    }
  });

  it('takes up a walkthrough the app remembered', async () => {
    const brain = new FakeBrain({ delayMs: 0 });
    await brain.start('s', { walk: FAKE_WALK, step: 4, total: 5 });
    const where = await command(brain, 'where');
    assert.equal(where.meta.step, 4);
  });

  it('a cancelled "next" does not move the step', async () => {
    const brain = new FakeBrain({ delayMs: 10 });
    await brain.start('s');
    await say(brain, 'guide me');
    await command(brain, 'next');
    await reply(brain, 'no'); // step 3
    const events: BrainEvent[] = [];
    for await (const event of brain.ask('s', { text: '', kind: 'command', command: 'next', detail: 'short' })) {
      events.push(event);
      if (events.filter((e) => e.type === 'text').length === 2) await brain.cancel('s');
    }
    assert.deepEqual(events[events.length - 1], { type: 'done', interrupted: true });
    const metas = events.filter((e): e is { type: 'meta'; meta: Meta } => e.type === 'meta').map((e) => e.meta.step);
    assert.deepEqual(metas, [4, 3], 'whoever still reads is told that the step did not move');
    const again = await command(brain, 'next');
    assert.equal(again.meta.step, 4, 'the step that was cut off, not the one after it');
    assert.match(again.text, /^Step 4 of 5\./);
    assert.equal((await command(brain, 'back')).meta.step, 3, 'and "go back" still knows the way');
  });

  it('a "next" cancelled before its first word does not move the step either', async () => {
    // It starts in the walkthrough, at step 1, and takes 100 ms before the first word of an answer.
    const brain = new FakeBrain({ delayMs: 100 });
    await brain.start('s', { walk: FAKE_WALK, step: 1, total: 5 });
    const events: BrainEvent[] = [];
    const answer = (async () => {
      for await (const event of brain.ask('s', { text: '', kind: 'command', command: 'next', detail: 'short' })) events.push(event);
    })();
    await new Promise((resolve) => setTimeout(resolve, 5));
    await brain.cancel('s');
    await answer;
    assert.deepEqual(events, [{ type: 'done', interrupted: true }]);
    assert.equal((await command(brain, 'next')).meta.step, 2);
  });

  it('stops in the middle when it is cancelled', async () => {
    const brain = new FakeBrain({ delayMs: 5 });
    await brain.start('s');
    const events: BrainEvent[] = [];
    for await (const event of brain.ask('s', { text: 'fake slow', kind: 'question', detail: 'short' })) {
      events.push(event);
      if (events.filter((e) => e.type === 'text').length === 3) await brain.cancel('s');
    }
    assert.deepEqual(events[events.length - 1], { type: 'done', interrupted: true });
    assert.ok(events.filter((e) => e.type === 'text').length < 10);
  });
});
