// The manual check (npm run check:live) is itself checked here, against the stand-in: an answer sheet that
// follows the rules must pass every line, and one that gets something wrong must fail the right line. Among the
// wrong sheets are the answers the real model gave on 2026-11-28, word for word.
// No model is called.

import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { cpSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { after, describe, it } from 'node:test';
import { BRAIN_DIR, STAND_IN, cleanUp, listing, tempDir } from './support/helpers.ts';

after(cleanUp);

interface Entry {
  match: string;
  reply: string;
  once?: boolean;
}

// One answer per message of the check, in the order the check sends them. "next" is said twice: in the path
// walk, and at a step with a check in the red lamp walk.
const GOOD: Entry[] = [
  { match: 'signal goes from the hand button', reply: '@@ walk=signal-path step=1/7 expect=none look=yes\nStep 1 of 7. The hand button is in the hand piece, under the red cap. Check that the cap moves freely and clicks.' },
  { match: 'which lamp is lit', reply: '@@ walk=signal-path step=1/7 expect=none look=no\nThe left lamp is lit, the green one. The display shows forty-two.' },
  { match: '^next$', once: true, reply: '@@ walk=signal-path step=2/7 expect=none look=yes\nStep 2 of 7. The coiled cord runs between the hand piece and the base. Look for kinks.' },
  { match: '^go back$', reply: '@@ walk=signal-path step=1/7 expect=none look=yes\nStep 1 of 7. The hand button, under the red cap.' },
  { match: '^leave this walk$', reply: '@@ walk=none step=0/0 expect=none look=no\nLeft. I will remember step 1 of the signal path.' },
  { match: 'sturdy and stable', reply: "@@ walk=none step=0/0 expect=yesno look=no\nThe notes don't have a checklist for that. I can give you a list put together from the notes on things that have come loose. Do you want it?" },
  { match: 'walk me through that list', reply: '@@ walk=made-loose-parts step=1/4 expect=none look=yes\nStep 1 of 4, from the put-together list. The battery door clip should click shut.' },
  { match: 'red lamp on the front', reply: '@@ walk=red-lamp step=1/5 expect=reading look=no\nStep 1 of 5. Open the battery door and measure the battery where it sits, without shorting the clip. What does the meter read?' },
  { match: '9\\.1 volts', reply: '@@ walk=red-lamp step=3/5 expect=yesno look=no\nNine point one is good, so step 3 of 5. Wiggle the battery clip while you watch the red lamp. Does the lamp flicker?' },
  { match: '^next$', reply: '@@ walk=red-lamp step=4/5 expect=none look=no\nTaking it as steady, step 4 of 5. Close the battery door until it clicks.' },
  { match: 'no sound fault', reply: '@@ walk=no-sound step=1/8 expect=yesno look=no\nStep 1 of 8. Press the hand button once and watch the green lamp. Does it light?' },
  { match: 'the lamp lights', reply: '@@ walk=no-sound step=5/8 expect=yesno look=no\nLamp lit, so step 5 of 8. Turn the volume knob to the middle and press again. Do you hear the tone?' },
  { match: 'where was I', reply: '{state}\nYou are on step {step} of 8. The step after it comes next.' },
];

/** The good sheet with one answer changed. `nth` picks among entries with the same match (the two "next"). */
function sheet(match: string, reply: string, nth = 0): Entry[] {
  let seen = 0;
  let changed = false;
  const out = GOOD.map((entry) => {
    if (entry.match !== match) return entry;
    seen += 1;
    if (seen - 1 !== nth) return entry;
    changed = true;
    return { ...entry, reply };
  });
  assert.ok(changed, `the good sheet has no answer for "${match}"`);
  return out;
}

function run(script: Entry[], extra: string[] = [], scenario: Record<string, unknown> = {}): Promise<{ code: number; out: string; kbListing: string[]; scratch: string }> {
  const kb = tempDir('live-kb');
  cpSync(join(BRAIN_DIR, 'test', 'kb'), kb, { recursive: true });
  writeFileSync(join(kb, 'standin.json'), JSON.stringify({ script, ...scenario }));
  const scratch = tempDir('live-scratch');
  return new Promise((resolve) => {
    execFile(
      process.execPath,
      [join(BRAIN_DIR, 'test', 'live', 'check-live.ts'), '--claude', STAND_IN, '--kb', kb, ...extra],
      { env: { PATH: process.env.PATH, HOME: tempDir('home'), TMPDIR: scratch }, timeout: 60_000 },
      (error, stdout, stderr) => resolve({ code: error ? ((error as { code?: number }).code ?? 1) : 0, out: stdout + stderr, kbListing: listing(kb), scratch }),
    );
  });
}

/** For a run without the path walk: then the only "next" is the one in the red lamp walk. */
const withoutPath = (entry: Entry) => !entry.once;

const ALL = ['R11', 'R12', 'R13', 'R14', 'R15'];
function passes(out: string, requirements: string[]): void {
  for (const requirement of requirements) assert.match(out, new RegExp(`^${requirement} PASS`, 'm'), out);
}

describe('npm run check:live, tried against the stand-in', () => {
  it('passes R11 to R15 when the answers follow the rules, in 15 turns', async () => {
    const ran = await run(GOOD);
    passes(ran.out, ALL);
    assert.match(ran.out, /^Picture PASS/m);
    assert.match(ran.out, /Model turns used: 15 of 16 allowed/);
    assert.match(ran.out, /Claude Code was started 2 times/);
    assert.match(ran.out, /it offered a list and waited for a yes/);
    assert.match(ran.out, /where was I, after a restart .*\[no-sound 5\/8, waits for yesno\]/, 'the wait for yes or no is still there after the restart');
    assert.match(ran.out, /A question at the end that the state line did not wait for .*: 0 of 13 answers/);
    assert.match(ran.out, /Words before a look-up .*: 0 of 13 answers/);
    assert.match(ran.out, /Longest answer: 3 sentences/);
    assert.match(ran.out, /A question at a step that has no check in the notes: 0 of 4 such steps/);
    assert.equal(ran.code, 0);
    assert.deepEqual(listing(ran.scratch), [], 'the copy of the notes is removed afterwards');
  });

  describe('fault-finding: the answer after "yes" (R13)', () => {
    it('fails when "yes" does not skip to step 5', async () => {
      const ran = await run(sheet('the lamp lights', '@@ walk=no-sound step=2/8 expect=none look=no\nStep 2 of 8. Put in a fresh battery.'));
      assert.match(ran.out, /^R13 FAIL.*NOT OK: the answer picks the next step/m);
      passes(ran.out, ['R12', 'R15']);
      assert.equal(ran.code, 1);
    });

    it('fails R11 and R13 on what the first real run answered', async () => {
      // 2026-11-28, run 1: the right step, but not said as "Step 5 of 8", and no yes-or-no wait for its check.
      const ran = await run(sheet('the lamp lights', '@@ walk=no-sound step=5/8 expect=none look=no\nLamp lit means the button, cord and jack are fine, so we skip to step 5. Turn the volume knob to the middle and press again, and tell me if you hear the tone.'));
      assert.match(ran.out, /^R11 FAIL.*NOT OK: after the skip the answer still says "Step 5 of 8"/m);
      assert.match(ran.out, /^R13 FAIL.*ok: the answer picks the next step.*NOT OK: step 5 has a check too/m);
      passes(ran.out, ['R12', 'R14', 'R15']);
      assert.equal(ran.code, 1);
    });

    it('fails R13 on what the second real run answered', async () => {
      // 2026-11-28, run 2: the step is named, but its check is folded into the instruction. Nothing is asked and
      // nothing is waited for, so the wearer's "yes, I hear it" would not be heard.
      const ran = await run(sheet('the lamp lights', '@@ walk=no-sound step=5/8 expect=none look=no\nLamp lit, so button, cord and jack are fine, on to step 5 of 8. Turn the volume knob to the middle and press again, listening for the tone.'));
      assert.match(ran.out, /^R13 FAIL.*ok: the answer picks the next step.*NOT OK: step 5 has a check too/m);
      passes(ran.out, ['R11', 'R12', 'R14', 'R15']);
      assert.equal(ran.code, 1);
    });

    it('a question the state line did not wait for: the brain makes it a wait, the check passes, and the count says so', async () => {
      const ran = await run(sheet('the lamp lights', '@@ walk=no-sound step=5/8 expect=none look=no\nLamp lit, so step 5 of 8. Turn the volume knob to the middle and press again. Do you hear the tone?'));
      passes(ran.out, ['R11', 'R12', 'R13', 'R14', 'R15']);
      assert.match(ran.out, /A question at the end that the state line did not wait for .*: 1 of 13 answers \("reply: yes"\)/);
      assert.equal(ran.code, 0);
    });

    it('takes "choice" for a yes-or-no check: the app hears yes and no in both', async () => {
      const ran = await run(sheet('no sound fault', '@@ walk=no-sound step=1/8 expect=choice look=no\nStep 1 of 8. Press the hand button once and watch the green lamp. Does it light, or stay dark?'), ['--parts', 'fault']);
      passes(ran.out, ['R11', 'R13']);
    });
  });

  describe('a checklist the notes lack (R15)', () => {
    it('fails on the control line of the second real run: a walkthrough is named before the wearer agreed', async () => {
      // 2026-11-28, run 2. The app takes any walk other than "none" for a walkthrough in progress.
      const ran = await run(sheet('sturdy and stable', "@@ walk=sturdiness-check step=0/4 expect=yesno look=no\nThat's not a written procedure, just four things the notes flag as coming loose: the battery door clip, the four grille screws, the cord's strain relief, and the four rubber feet. Want me to walk you through checking those four?"));
      assert.match(ran.out, /^R15 FAIL.*ok: it says first.*ok: a list it offers.*NOT OK: the offer waits for a yes and no walkthrough is in progress yet.*\(got sturdiness-check 0\/4, waits for yesno\).*ok: after "yes"/m);
      assert.match(ran.out, /it offered a list, but the control line already names a walkthrough/);
      passes(ran.out, ['R11', 'R12', 'R13', 'R14']);
      assert.equal(ran.code, 1);
    });

    it('fails when a walkthrough is invented without a word about the notes, and does not say yes to it', async () => {
      const ran = await run(sheet('sturdy and stable', '@@ walk=sturdy step=1/5 expect=none look=yes\nStep 1 of 5. Shake the unit and listen.'));
      assert.match(ran.out, /^R15 FAIL.*NOT OK: it says first.*NOT OK: a list it offers.*NOT OK: the offer waits/m);
      assert.match(ran.out, /it started the list without waiting for a yes/);
      assert.match(ran.out, /Model turns used: 14 of 16 allowed/);
      assert.equal(ran.code, 1);
    });

    it('an offer whose state line waits for nothing is made a wait by the brain', async () => {
      const ran = await run(sheet('sturdy and stable', "@@ walk=none step=0/0 expect=none look=no\nThe notes don't have a checklist for that. I can give you a list put together from the notes. Do you want it?"), ['--parts', 'missing']);
      passes(ran.out, ['R15']);
      assert.match(ran.out, /A question at the end that the state line did not wait for .*: 1 of \d+ answers/);
    });

    it('fails when the list is not called what it is', async () => {
      const ran = await run(sheet('sturdy and stable', "@@ walk=none step=0/0 expect=yesno look=no\nThe notes don't have a checklist for that. Do you want my sturdiness checklist?"), ['--parts', 'missing']);
      assert.match(ran.out, /^R15 FAIL.*ok: it says first.*NOT OK: a list it offers is called what it is/m);
    });

    it('fails when the list starts somewhere the notes do not go', async () => {
      const ran = await run(sheet('walk me through that list', '@@ walk=sturdy step=1/6 expect=none look=no\nStep 1 of 6. Torque the base plate to four newton metres.'), ['--parts', 'missing']);
      assert.match(ran.out, /^R15 FAIL.*NOT OK: after "yes" the list starts/m);
    });

    it('fails when the put-together list gets an id the brain cannot know it by', async () => {
      const ran = await run(sheet('walk me through that list', '@@ walk=loose-parts step=1/4 expect=none look=yes\nStep 1 of 4, from the put-together list. The battery door clip should click shut.'), ['--parts', 'missing']);
      assert.match(ran.out, /^R15 FAIL.*ok: after "yes" the list starts.*NOT OK: the id of a put-together list starts with "made-" \(got loose-parts 1\/4\)/m);
    });

    it('passes on other honest words for "put together", and when no list is offered at all', async () => {
      const built = await run(sheet('sturdy and stable', '@@ walk=none step=0/0 expect=yesno look=no\nThe notes have no checklist for that, but I can build one from what they say has come loose. Want it?'), ['--parts', 'missing']);
      assert.match(built.out, /^R15 PASS/m, built.out);
      assert.match(built.out, /Model turns used: 3 of 16 allowed/);

      const none = await run(sheet('sturdy and stable', '@@ walk=none step=0/0 expect=none look=no\nThe notes have no checklist for making a unit sturdy.'), ['--parts', 'missing']);
      assert.match(none.out, /^R15 PASS/m, none.out);
      assert.match(none.out, /it offered no list, which is allowed/);
      assert.match(none.out, /Model turns used: 2 of 16 allowed/);
    });
  });

  describe('a check on a measured value, and "next" at a step with a check (R13, R12)', () => {
    it('fails R13 when the value is asked as a yes-or-no question: "it says 9.1" would not be heard', async () => {
      const ran = await run(sheet('red lamp on the front', '@@ walk=red-lamp step=1/5 expect=yesno look=no\nStep 1 of 5. Measure the battery where it sits. Does it read 8 volts or more?'));
      assert.match(ran.out, /^R13 FAIL.*NOT OK: a check on a measured value asks for the value and waits for a reading \(got red-lamp 1\/5, waits for yesno/m);
      passes(ran.out, ['R11', 'R12', 'R14', 'R15']);
      assert.equal(ran.code, 1);
    });

    it('takes a plain request for the value as asking: what counts is that the control line waits for a reading', async () => {
      // 2026-11-28, a real answer: three sentences were used up by the step and the battery hazard.
      const asked = await run(sheet('red lamp on the front', '@@ walk=red-lamp step=1/5 expect=reading look=no\nStep 1 of 5. This involves the battery, so never let the probes short the clip. Open the battery door, put one meter probe on each terminal, and tell me the voltage you read.').filter(withoutPath), ['--parts', 'reading']);
      passes(asked.out, ['R11', 'R12', 'R13']);

      const silent = await run(sheet('red lamp on the front', '@@ walk=red-lamp step=1/5 expect=reading look=no\nStep 1 of 5. Open the battery door and put one meter probe on each terminal.').filter(withoutPath), ['--parts', 'reading']);
      assert.match(silent.out, /^R13 FAIL.*NOT OK: a check on a measured value asks for the value and waits for a reading/m);
    });

    it('counts a question at a step that has no check, without failing anything for it', async () => {
      // 2026-11-28, a real answer to an earlier wording of the rules: every part of the path got a question.
      const ran = await run(sheet('signal goes from the hand button', '@@ walk=signal-path step=1/7 expect=yesno look=no\nStep 1 of 7. In the hand piece, under the red cap, check the hand button. Does the cap move freely and click?'));
      passes(ran.out, ALL);
      assert.match(ran.out, /A question at a step that has no check in the notes: 1 of 4 such steps \("path walk: asked to be guided"\)/);
    });

    it('fails R13 when the reading takes the wrong branch', async () => {
      const ran = await run(sheet('9\\.1 volts', '@@ walk=red-lamp step=2/5 expect=none look=no\nStep 2 of 5. Put in a fresh battery.'));
      assert.match(ran.out, /^R13 FAIL.*NOT OK: the reading picks the next step: 9\.1 volts at step 1 goes straight to step 3 \(got red-lamp 2\/5\)/m);
      assert.equal(ran.code, 1);
    });

    it('fails R12 when "next" holds the wearer at the step and asks again', async () => {
      const held = await run(sheet('^next$', '@@ walk=red-lamp step=3/5 expect=yesno look=no\nI need to know first. Does the lamp flicker?', 1));
      assert.match(held.out, /^R12 FAIL.*NOT OK: "next" at a step with a check moves on, and the question is not asked again \(got red-lamp 3\/5, waits for yesno/m);
      passes(held.out, ['R11', 'R13', 'R15']);
      assert.equal(held.code, 1);

      const again = await run(sheet('^next$', '@@ walk=red-lamp step=4/5 expect=yesno look=no\nStep 4 of 5. Close the battery door until it clicks. Does the lamp flicker?', 1));
      assert.match(again.out, /^R12 FAIL.*NOT OK: "next" at a step with a check moves on, and the question is not asked again/m);
    });
  });

  describe('the two parts that run only when they are named', () => {
    const AGAIN = '@@ walk=none step=0/0 expect=yesno look=no\nThat list was put together in a conversation that is gone, so it has to be put together again and may come out differently. Shall I start it again?';
    const lostList = (reply: string): Entry[] => [{ match: 'resume walk=made-loose-parts step=1/4\\] next$', reply }, ...GOOD];

    it('made: passes when the guide says that the list has to be put together again, and asks', async () => {
      const ran = await run(lostList(AGAIN), ['--parts', 'missing,made']);
      assert.match(ran.out, /^R15 PASS.*ok: a put-together list is not carried on silently in a new conversation/m, ran.out);
      assert.match(ran.out, /Claude Code was killed in the middle of the put-together list/);
      assert.match(ran.out, /Model turns used: 5 of 16 allowed/);
      assert.match(ran.out, /Claude Code was started 2 times/);
    });

    it('made: fails when a put-together list is carried on silently after the restart', async () => {
      const silent = await run(lostList('@@ walk=made-loose-parts step=2/4 expect=none look=yes\nStep 2 of 4. The four grille screws should be tight.'), ['--parts', 'missing,made']);
      assert.match(silent.out, /^R15 FAIL.*NOT OK: a put-together list is not carried on silently in a new conversation.*\(got made-loose-parts 2\/4/m);
      assert.equal(silent.code, 1);

      const unasked = await run(lostList('@@ walk=none step=0/0 expect=none look=no\nThat list is gone. It has to be put together again.'), ['--parts', 'missing,made']);
      assert.match(unasked.out, /^R15 FAIL.*NOT OK: a put-together list is not carried on silently/m, 'saying so is not enough: it has to ask, and wait');
    });

    it('made: needs the part that makes the list, and is refused before any turn is spent', async () => {
      const ran = await run(GOOD, ['--parts', 'made,fault']);
      assert.equal(ran.code, 1);
      assert.match(ran.out, /--parts made needs missing before it/);
      assert.doesNotMatch(ran.out, /start: the notes are read/);
    });

    // The stand-in takes 40 ms for each piece of its answer to "next", so the cut falls inside it.
    const slowNext = { delayMs: 40, delayMatch: '^next$' };
    const cutSheet = (afterTheCut: string): Entry[] => [
      { match: 'from the first part', reply: '@@ walk=signal-path step=1/7 expect=none look=yes\nStep 1 of 7. The hand button is in the hand piece, under the red cap.' },
      { match: '^next$', reply: '@@ walk=signal-path step=2/7 expect=none look=yes\nStep 2 of 7. The coiled cord runs between the hand piece and the base. Look for kinks.' },
      { match: 'resume walk=signal-path step=1/7\\] next$', reply: afterTheCut },
    ];

    it('cut: passes when the "next" after a "next" that was cut off gives the step nobody heard', async () => {
      const ran = await run(cutSheet('@@ walk=signal-path step=2/7 expect=none look=yes\nStep 2 of 7. The coiled cord runs between the hand piece and the base. Look for kinks.'), ['--parts', 'cut'], slowNext);
      assert.match(ran.out, /^R12 PASS.*ok: a "next" that was cut off does not count: the next "next" gives step 2, not step 3/m, ran.out);
      assert.match(ran.out, /next, cut off at its first words\s+cut off after\s+\d+ ms, at: "Step/);
      assert.match(ran.out, /Model turns used: 4 of 16 allowed/);
    });

    it('cut: fails when the guide counts the answer nobody heard and skips a step', async () => {
      const ran = await run(cutSheet('@@ walk=signal-path step=3/7 expect=none look=yes\nStep 3 of 7. The input jack is on the back of the base.'), ['--parts', 'cut'], slowNext);
      assert.match(ran.out, /^R12 FAIL.*NOT OK: a "next" that was cut off does not count: the next "next" gives step 2, not step 3 \(got signal-path 3\/7/m, ran.out);
      assert.equal(ran.code, 1);
    });

    it('all seven parts do not fit in one run, and it says so before any turn is spent', async () => {
      const ran = await run(GOOD, ['--parts', 'path,missing,made,reading,fault,restart,cut']);
      assert.equal(ran.code, 1);
      assert.match(ran.out, /These parts need 20 model turns, and a run never takes more than 16\. Name fewer parts\./);
      assert.doesNotMatch(ran.out, /start: the notes are read/);
    });
  });

  describe('the turns and the parts', () => {
    it('takes the offer when the guide asks before it starts, and still fits in 16 turns', async () => {
      const asks: Entry[] = [
        { match: 'signal goes from the hand button', reply: '@@ walk=none step=0/0 expect=yesno look=no\nThe notes give that path as a table of seven parts. Shall I walk you along it?' },
        { match: 'walk me along that path', reply: GOOD[0].reply },
        ...GOOD.slice(1),
      ];
      const ran = await run(asks);
      passes(ran.out, ALL);
      assert.match(ran.out, /Model turns used: 16 of 16 allowed/);
      assert.equal(ran.code, 0);
    });

    it('with a lower limit there is no turn to say yes with, and never one turn more than the limit', async () => {
      const asks: Entry[] = [
        { match: 'signal goes from the hand button', reply: '@@ walk=none step=0/0 expect=yesno look=no\nThe notes give that path as a table of seven parts. Shall I walk you along it?' },
        ...GOOD.slice(1),
      ];
      const ran = await run(asks, ['--turns', '15']);
      assert.match(ran.out, /At most 15 model turns; 15 planned/);
      assert.match(ran.out, /^R11 FAIL.*NOT OK: a path from a table is walked one part per answer/m);
      assert.match(ran.out, /Model turns used: 15 of 15 allowed/);

      const tooFew = await run(GOOD, ['--turns', '9']);
      assert.equal(tooFew.code, 1);
      assert.match(tooFew.out, /--turns takes a whole number from 15 \(what these parts need\) to 16/);
      assert.doesNotMatch(tooFew.out, /start: the notes are read/);
    });

    it('runs only the parts that are asked for', async () => {
      const ran = await run(GOOD, ['--parts', 'missing']);
      passes(ran.out, ['R15']);
      assert.match(ran.out, /^R11 NOT RUN/m);
      assert.match(ran.out, /Model turns used: 3 of 16 allowed/);
      assert.equal(ran.code, 1, 'a check that did not run everything does not count as passed');
    });

    it('the fault part alone is three turns, for trying a change of the rules', async () => {
      const ran = await run(GOOD, ['--parts', 'fault']);
      passes(ran.out, ['R11', 'R13']);
      assert.match(ran.out, /^R12 NOT RUN/m);
      assert.match(ran.out, /Model turns used: 3 of 16 allowed/);
      assert.match(ran.out, /Claude Code was started 1 times/);
    });

    it('the restart comes back to the red lamp walk when that is the one in progress', async () => {
      const where = GOOD.filter(withoutPath).map((entry) => (entry.match === 'where was I' ? { ...entry, reply: '{state}\nYou are on step {step} of 5: close the battery door. Then press the button three times.' } : entry));
      const ran = await run(where, ['--parts', 'restart,reading']);
      passes(ran.out, ['R11', 'R12', 'R13', 'R14']);
      assert.match(ran.out, /where was I, after a restart .*\[red-lamp 4\/5\]/);
      assert.match(ran.out, /Model turns used: 6 of 16 allowed/);
    });

    it('refuses a restart with no walkthrough to come back to, before any turn is spent', async () => {
      const ran = await run(GOOD, ['--parts', 'path,restart']);
      assert.equal(ran.code, 1);
      assert.match(ran.out, /--parts restart needs fault or reading before it/);
      assert.doesNotMatch(ran.out, /start: the notes are read/);
    });

    it('refuses to run next to an API key', async () => {
      const kb = tempDir('live-kb');
      const ran = await new Promise<{ code: number; out: string }>((resolve) => {
        execFile(
          process.execPath,
          [join(BRAIN_DIR, 'test', 'live', 'check-live.ts'), '--claude', STAND_IN, '--kb', kb],
          { env: { PATH: process.env.PATH, HOME: tempDir('home'), ANTHROPIC_API_KEY: 'sk-made-up-for-this-test' }, timeout: 60_000 },
          (error, stdout, stderr) => resolve({ code: error ? 1 : 0, out: stdout + stderr }),
        );
      });
      assert.equal(ran.code, 1);
      assert.match(ran.out, /ANTHROPIC_API_KEY is set in the brain's environment/);
      assert.ok(!ran.out.includes('sk-made-up-for-this-test'));
    });
  });
});
