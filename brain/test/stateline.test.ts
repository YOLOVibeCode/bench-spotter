import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { NO_WALK } from '../src/protocol.ts';
import type { BenchRecord, Meta } from '../src/protocol.ts';
import { StateLineStripper, WalkMemory, keepWait, parseRecordLine, parseStateLine, splitRecord, waitForQuestion, wordsAfterStateLine } from '../src/stateline.ts';
import type { Piece } from '../src/stateline.ts';

const at = (walk: string, step: number, total: number, expect: Meta['expect'] = 'none', look = false): Meta => ({ walk, step, total, expect, look });

describe('the state line, read as a table', () => {
  const lamp3of6 = at('lamp', 3, 6, 'yesno', true);
  const cases: Array<{ name: string; line: string; last?: Meta; want: Meta | null }> = [
    { name: 'no walkthrough', line: '@@ walk=none step=0/0 expect=none look=no', want: NO_WALK },
    { name: 'a step with a yes-or-no check', line: '@@ walk=brake-check step=2/6 expect=yesno look=yes', want: at('brake-check', 2, 6, 'yesno', true) },
    { name: 'asking for a reading', line: '@@ walk=no-sound step=5/8 expect=reading look=no', want: at('no-sound', 5, 8, 'reading') },
    { name: 'offering a choice outside a walkthrough', line: '@@ walk=none step=0/0 expect=choice look=no', want: at('none', 0, 0, 'choice') },
    { name: 'spaces around it', line: '   @@ walk=lamp step=1/3 expect=none look=no  \r', want: at('lamp', 1, 3) },
    { name: 'wrapped in back-ticks', line: '`@@ walk=lamp step=1/3 expect=choice look=no`', want: at('lamp', 1, 3, 'choice') },
    { name: 'capital letters in the names', line: '@@ WALK=lamp Step=2/5 Expect=YESNO Look=Yes', want: at('lamp', 2, 5, 'yesno', true) },
    { name: 'colons and commas instead of equals signs', line: '@@ walk: lamp, step: 2/5, expect: reading, look: no', want: at('lamp', 2, 5, 'reading') },
    { name: 'angle brackets copied from the rules', line: '@@ walk=<none> step=<0>/<0> expect=<none> look=<no>', want: NO_WALK },
    { name: 'the total left out: the last total stands', line: '@@ walk=lamp step=4 expect=none look=no', last: lamp3of6, want: at('lamp', 4, 6) },
    { name: 'only the walk and the step', line: '@@ walk=lamp step=4/6', last: lamp3of6, want: at('lamp', 4, 6) },
    { name: 'the step left out: the last step stands', line: '@@ walk=lamp expect=reading look=yes', last: lamp3of6, want: at('lamp', 3, 6, 'reading', true) },
    { name: 'the walk left out: the last walk stands', line: '@@ step=5/6 expect=none look=no', last: lamp3of6, want: at('lamp', 5, 6) },
    { name: 'a step past the total raises the total', line: '@@ walk=lamp step=7/5 expect=none look=no', want: at('lamp', 7, 7) },
    { name: 'nonsense values fall back', line: '@@ walk=lamp step=x/y expect=maybe look=perhaps', last: lamp3of6, want: at('lamp', 3, 6) },
    { name: 'a walk id that is not an id keeps the last walk', line: '@@ walk=a/b step=4/6 expect=none look=no', last: lamp3of6, want: at('lamp', 4, 6) },
    { name: 'a walk id with a slash, starting from no walk, is cleaned into an id', line: '@@ walk=procedures/no-sound step=1/8 expect=yesno look=no', want: at('procedures-no-sound', 1, 8, 'yesno') },
    { name: 'a file name as the walk id is cleaned too', line: '@@ walk=Procedures/No-Sound.md step=1/8 expect=none look=no', want: at('procedures-no-sound.md', 1, 8) },
    { name: 'a walk id with an apostrophe is cleaned', line: "@@ walk=tester's-signal-path step=2/7 expect=none look=no", want: at('tester-s-signal-path', 2, 7) },
    { name: 'a walk id of 70 characters is cut to 64', line: `@@ walk=${'a'.repeat(70)} step=1/3 expect=none look=no`, want: at('a'.repeat(64), 1, 3) },
    { name: 'a walk id with a hash is cleaned', line: '@@ walk=comms#front step=1/3 expect=none look=no', want: at('comms-front', 1, 3) },
    { name: 'a walk id written with a non-breaking hyphen is cleaned', line: '@@ walk=no\u2011sound step=1/8 expect=none look=no', want: at('no-sound', 1, 8) },
    { name: 'a walk id written with an en dash is cleaned', line: '@@ walk=no\u2013sound step=1/8 expect=none look=no', want: at('no-sound', 1, 8) },
    { name: 'a walk id with nothing usable in it is no walk', line: '@@ walk=/// step=1/8 expect=yesno look=no', want: at('none', 0, 0, 'yesno') },
    { name: 'expect=yes/no is yesno', line: '@@ walk=lamp step=2/5 expect=yes/no look=no', want: at('lamp', 2, 5, 'yesno') },
    { name: 'expect=yes-no is yesno', line: '@@ walk=lamp step=2/5 expect=yes-no look=no', want: at('lamp', 2, 5, 'yesno') },
    { name: 'expect=yes_no is yesno', line: '@@ walk=lamp step=2/5 expect=yes_no look=no', want: at('lamp', 2, 5, 'yesno') },
    { name: 'expect=y/n is yesno', line: '@@ walk=lamp step=2/5 expect=y/n look=no', want: at('lamp', 2, 5, 'yesno') },
    { name: 'expect=yes alone is not believed', line: '@@ walk=lamp step=2/5 expect=yes look=no', want: at('lamp', 2, 5) },
    { name: 'step=1 of 8, the spoken form', line: '@@ walk=no-sound step=1 of 8 expect=yesno look=no', want: at('no-sound', 1, 8, 'yesno') },
    { name: 'a bold state line', line: '**@@ walk=lamp step=1/3 expect=none look=no**', want: at('lamp', 1, 3) },
    { name: 'a quoted state line', line: '> @@ walk=lamp step=1/3 expect=none look=no', want: at('lamp', 1, 3) },
    { name: 'a state line written as a list item', line: '- @@ walk=lamp step=1/3 expect=none look=no', want: at('lamp', 1, 3) },
    { name: 'a new walk with no step starts at 1', line: '@@ walk=other expect=none look=no', last: lamp3of6, want: at('other', 1, 1) },
    { name: 'walk none always means step 0 of 0', line: '@@ walk=none step=3/6 expect=none look=no', last: lamp3of6, want: NO_WALK },
    { name: 'a huge step is not believed', line: '@@ walk=lamp step=99999/6 expect=none look=no', last: lamp3of6, want: at('lamp', 3, 6) },
    { name: 'plain words are not a state line', line: 'Step 1 of 6. Spin the wheel.', want: null },
    { name: 'the marker alone is not a state line', line: '@@', want: null },
    { name: 'the marker with words we do not know', line: '@@ hello there', want: null },
    { name: 'an empty line', line: '', want: null },
  ];
  for (const c of cases) {
    it(c.name, () => {
      assert.deepEqual(parseStateLine(c.line, c.last ?? NO_WALK), c.want);
    });
  }
});

describe('words on the same line as the state line, when the line break was forgotten', () => {
  const line = '@@ walk=none step=0/0 expect=none look=no';

  it('words on the state line after its four parts are returned as words', () => {
    assert.equal(wordsAfterStateLine(`${line} The fuse is F1, next to the battery clip.`), 'The fuse is F1, next to the battery clip.');
    assert.equal(wordsAfterStateLine('@@ walk=no-sound step=1 of 8 expect=yesno look=no Step 1 of 8. Does it light?'), 'Step 1 of 8. Does it light?');
    assert.equal(wordsAfterStateLine('@@ walk=none step=0/0 expect=none The fuse is F1.'), 'The fuse is F1.', 'also when a part is left out');
    assert.equal(wordsAfterStateLine(`\`${line}\` The fuse is F1.`), 'The fuse is F1.');
  });

  it('a well-formed line has none, and one stray word is not an answer', () => {
    assert.equal(wordsAfterStateLine(line), '');
    assert.equal(wordsAfterStateLine(`  \`${line}\`  `), '');
    assert.equal(wordsAfterStateLine(`**${line}**`), '');
    assert.equal(wordsAfterStateLine(`${line}.`), '');
    assert.equal(wordsAfterStateLine(`${line} note=x`), '');
    assert.equal(wordsAfterStateLine('Step 1 of 6. Spin the wheel.'), '', 'not a state line at all');
  });

  it('the state line itself is read the same with words behind it', () => {
    assert.deepEqual(parseStateLine('@@ walk=lamp step=2/5 expect=yesno look=yes Step 2 of 5. Is the lamp on?'), at('lamp', 2, 5, 'yesno', true));
  });
});

/** Runs text through the stripper in the given pieces and returns the state lines and the spoken text. */
function strip(chunks: string[]): { states: string[]; text: string } {
  const stripper = new StateLineStripper();
  const pieces: Piece[] = [];
  for (const chunk of chunks) pieces.push(...stripper.push(chunk));
  pieces.push(...stripper.end());
  return {
    states: pieces.filter((p): p is { state: string } => 'state' in p).map((p) => p.state),
    text: pieces.filter((p): p is { text: string } => 'text' in p).map((p) => p.text).join(''),
  };
}

describe('taking the state line out of text that arrives in pieces', () => {
  const line = '@@ walk=lamp step=2/5 expect=yesno look=no';
  const words = 'Step 2 of 5. Is the lamp on?';
  const whole = `${line}\n${words}`;

  it('in one piece', () => {
    assert.deepEqual(strip([whole]), { states: [line], text: words });
  });

  it('cut in two at every possible place', () => {
    for (let cut = 0; cut <= whole.length; cut += 1) {
      assert.deepEqual(strip([whole.slice(0, cut), whole.slice(cut)]), { states: [line], text: words }, `cut at ${cut}`);
    }
  });

  it('one character at a time, and nothing spoken before the line is complete', () => {
    const stripper = new StateLineStripper();
    let spoken = '';
    for (const c of whole) {
      for (const piece of stripper.push(c)) {
        if ('text' in piece) spoken += piece.text;
      }
      assert.ok(!spoken.includes('@'), 'no part of the state line is ever spoken');
    }
    assert.equal(spoken, words);
  });

  it('a missing state line: everything is spoken', () => {
    assert.deepEqual(strip(['Step 2 of 5. ', 'Is the lamp on?']), { states: [], text: words });
  });

  it('a state line that is cut short at the end is read and never spoken', () => {
    assert.deepEqual(strip(['@@ walk=lamp st']), { states: ['@@ walk=lamp st'], text: '' });
    assert.deepEqual(strip(['@', '@']), { states: ['@@'], text: '' });
  });

  it('an at-sign in the words is left alone', () => {
    assert.equal(strip(['Mail me @ home.\n@home is fine too.\na@b']).text, 'Mail me @ home.\n@home is fine too.\na@b');
    assert.equal(strip(['@', ' alone']).text, '@ alone');
  });

  it('a state line later in the text is taken out too', () => {
    const got = strip([`${line}\nLet me check.\n@@ walk=lamp step=3/5 expect=none look=yes\nStep 3 of 5.`]);
    assert.deepEqual(got.states, [line, '@@ walk=lamp step=3/5 expect=none look=yes']);
    assert.equal(got.text, 'Let me check.\nStep 3 of 5.');
  });

  it('back-ticks and spaces in front of the line', () => {
    assert.deepEqual(strip(['  `', `${line}\`\n`, words]), { states: [`${line}\``], text: words });
  });

  it('a bold, quoted or listed state line is read and never spoken', () => {
    for (const [front, back] of [['**', '**'], ['> ', ''], ['- ', ''], ['* ', ''], ['>', '']]) {
      const sample = `${front}${line}${back}\n${words}`;
      for (let cut = 0; cut <= sample.length; cut += 1) {
        assert.deepEqual(strip([sample.slice(0, cut), sample.slice(cut)]), { states: [`${line}${back}`], text: words }, `${front} cut at ${cut}`);
      }
    }
  });

  it('a dash, an asterisk or an angle bracket in front of words is left alone', () => {
    const spoken = '- one\n* two\n> three\n-5 volts\n--\n*';
    for (let cut = 0; cut <= spoken.length; cut += 1) {
      assert.equal(strip([spoken.slice(0, cut), spoken.slice(cut)]).text, spoken, `cut at ${cut}`);
    }
  });

  it('a fenced state line leaves no back-ticks behind', () => {
    const sample = `\`\`\`\n${line}\n\`\`\`\n${words}`;
    for (let cut = 0; cut <= sample.length; cut += 1) {
      assert.deepEqual(strip([sample.slice(0, cut), sample.slice(cut)]), { states: [line], text: words }, `cut at ${cut}`);
    }
    assert.deepEqual(strip([`${line}\n${words}\n\`\`\``]), { states: [line], text: `${words}\n` }, 'nor a fence that closes the answer');
  });

  it('empty lines before the first words are dropped', () => {
    assert.equal(strip([`${line}\n\n\n  ${words}`]).text, words);
    assert.equal(strip([`\n\n${line}\n${words}`]).text, words);
  });

  it('a new block of text starts on a fresh line', () => {
    const stripper = new StateLineStripper();
    const pieces: Piece[] = [];
    pieces.push(...stripper.push('@@ walk=none step=0/0 expect=none look=no\nLet me check.'));
    pieces.push(...stripper.boundary());
    pieces.push(...stripper.push(`${line}\n${words}`));
    pieces.push(...stripper.end());
    assert.deepEqual(pieces, [
      { state: '@@ walk=none step=0/0 expect=none look=no' },
      { text: 'Let me check.' },
      { state: line },
      { text: `\n${words}` },
    ]);
  });

  it('a block that ends inside a state line does not swallow the next block', () => {
    const stripper = new StateLineStripper();
    const pieces: Piece[] = [...stripper.push('@@ walk=none step=0/0 expect=none look=no'), ...stripper.boundary(), ...stripper.push(`${line}\n${words}`), ...stripper.end()];
    assert.deepEqual(pieces, [{ state: '@@ walk=none step=0/0 expect=none look=no' }, { state: line }, { text: words }]);
  });

  it('random cuts never let "@@" through', () => {
    const samples = [whole, `\`${line}\`\n${words}`, `${line}\r\n${words}\n${line}\nMore.`, `Words first.\n${line}`];
    let seed = 7;
    const random = () => {
      seed = (seed * 1103515245 + 12345) % 2147483648;
      return seed / 2147483648;
    };
    for (const sample of samples) {
      for (let round = 0; round < 200; round += 1) {
        const chunks: string[] = [];
        for (let i = 0; i < sample.length; ) {
          const size = 1 + Math.floor(random() * 9);
          chunks.push(sample.slice(i, i + size));
          i += size;
        }
        const got = strip(chunks);
        assert.ok(!got.text.includes('@@'), `leaked in: ${JSON.stringify(chunks)}`);
        assert.ok(got.states.length >= 1);
      }
    }
  });
});

describe('remembering the walkthrough', () => {
  it('starts with no walkthrough and nothing to resume', () => {
    const memory = new WalkMemory();
    assert.deepEqual(memory.current, NO_WALK);
    assert.equal(memory.hasPlace(), false);
    assert.equal(memory.resumePrefix(), '');
  });

  it('gives the resume line for the walkthrough in progress', () => {
    const memory = new WalkMemory();
    memory.update(at('no-sound', 5, 8, 'yesno'));
    assert.equal(memory.resumePrefix(), '[resume walk=no-sound step=5/8] ');
  });

  it('keeps the walkthrough that was left, and only the last two', () => {
    const memory = new WalkMemory();
    memory.update(at('signal-path', 2, 7));
    memory.update(at('signal-path', 3, 7));
    memory.update(NO_WALK);
    assert.equal(memory.resumePrefix(), '[left walk=signal-path step=3/7] ');
    memory.update(at('no-sound', 1, 8));
    assert.equal(memory.resumePrefix(), '[resume walk=no-sound step=1/8] [left walk=signal-path step=3/7] ');
    memory.update(at('third', 1, 2));
    assert.deepEqual(memory.recent.map((p) => p.walk), ['third', 'no-sound']);
    memory.update(at('no-sound', 2, 8));
    assert.equal(memory.resumePrefix(), '[resume walk=no-sound step=2/8] [left walk=third step=1/2] ');
  });

  it('a walkthrough that was finished is not remembered as left', () => {
    const memory = new WalkMemory();
    memory.update(at('signal-path', 3, 7));
    memory.update(at('no-sound', 8, 8));
    memory.update(NO_WALK);
    assert.equal(memory.resumePrefix(), '[left walk=no-sound step=8/8] [left walk=signal-path step=3/7] ', 'without forgetting, both look left');
    memory.forget('no-sound');
    assert.equal(memory.resumePrefix(), '[left walk=signal-path step=3/7] ', 'the one that was really left stays');
    memory.forget('signal-path');
    assert.equal(memory.hasPlace(), false);
    assert.equal(memory.resumePrefix(), '');
  });

  it('takes a place handed over by the app', () => {
    const memory = new WalkMemory();
    memory.restore({ walk: 'none', step: 0, total: 0 });
    assert.equal(memory.hasPlace(), false);
    memory.restore({ walk: 'no-sound', step: 4, total: 8 });
    assert.equal(memory.resumePrefix(), '[resume walk=no-sound step=4/8] ');
  });
});

describe('the wait that stands: a reply on the same step that waits for nothing', () => {
  const asked = at('no-sound', 5, 8, 'yesno');

  it('keeps what the guide was waiting for', () => {
    assert.deepEqual(keepWait(at('no-sound', 5, 8), asked), at('no-sound', 5, 8, 'yesno'));
    assert.deepEqual(keepWait(at('red-lamp', 1, 5, 'none', true), at('red-lamp', 1, 5, 'reading')), at('red-lamp', 1, 5, 'reading', true));
  });

  it('leaves a reply alone that waits for something itself', () => {
    assert.deepEqual(keepWait(at('no-sound', 5, 8, 'choice'), asked), at('no-sound', 5, 8, 'choice'));
  });

  it('leaves a reply alone that is on another step, in another walkthrough, or in none', () => {
    assert.deepEqual(keepWait(at('no-sound', 6, 8), asked), at('no-sound', 6, 8));
    assert.deepEqual(keepWait(at('signal-path', 5, 8), asked), at('signal-path', 5, 8));
    assert.deepEqual(keepWait(NO_WALK, asked), NO_WALK);
    assert.deepEqual(keepWait(NO_WALK, { ...NO_WALK, expect: 'yesno' }), NO_WALK, 'an offer outside a walkthrough is not carried over');
  });

  it('has nothing to keep when the guide was waiting for nothing', () => {
    assert.deepEqual(keepWait(at('no-sound', 5, 8), at('no-sound', 5, 8)), at('no-sound', 5, 8));
  });
});

describe('a reply that ends with a question while its state line waits for nothing', () => {
  it('waits for a choice, the widest kind: the app then takes yes, no and the words that were offered', () => {
    assert.deepEqual(waitForQuestion(at('no-sound', 3, 8), 'Want me to switch to it?'), at('no-sound', 3, 8, 'choice'));
    assert.deepEqual(waitForQuestion(NO_WALK, 'Is it "front" or "rear"?"  \n'), { ...NO_WALK, expect: 'choice' });
  });

  it('leaves a reply alone that waits for something already', () => {
    assert.deepEqual(waitForQuestion(at('no-sound', 5, 8, 'yesno'), 'Do you hear the tone?'), at('no-sound', 5, 8, 'yesno'));
    assert.deepEqual(waitForQuestion(at('red-lamp', 1, 5, 'reading'), 'What does it read?'), at('red-lamp', 1, 5, 'reading'));
  });

  it('leaves a reply alone that does not end with a question', () => {
    assert.deepEqual(waitForQuestion(at('no-sound', 6, 8), 'Why? Because the cable is loose.'), at('no-sound', 6, 8));
    assert.deepEqual(waitForQuestion(at('no-sound', 6, 8), ''), at('no-sound', 6, 8));
  });
});

describe('the record line of the bench log, read as a table', () => {
  const cases: Array<{ name: string; line: string; want: BenchRecord | null }> = [
    { name: 'as the rules write it', line: '@@ record item=U14 verdict=parts speaker lead, left handle', want: { item: 'U14', verdict: 'parts', text: 'speaker lead, left handle' } },
    { name: 'verdict first', line: '@@ record verdict=works item=U2', want: { item: 'U2', verdict: 'works', text: '' } },
    { name: 'a colon before the words', line: '@@ record item=U34 verdict=fix: the lens is cracked', want: { item: 'U34', verdict: 'fix', text: 'the lens is cracked' } },
    { name: 'a note for one item', line: '@@ record item=U14 replaced fuse F1', want: { item: 'U14', text: 'replaced fuse F1' } },
    { name: 'a note for no item', line: '@@ record the bench supply reads nine volts', want: { item: '', text: 'the bench supply reads nine volts' } },
    { name: '"item=none" is no item', line: '@@ record item=none bench supply reads nine volts', want: { item: '', text: 'bench supply reads nine volts' } },
    { name: '"item=null" and "item=-" too', line: '@@ record item=- verdict=works the meter', want: { item: '', text: 'the meter' } },
    { name: '"note" in place of "record"', line: '@@ note item=U1 verdict=fixed new switch', want: { item: 'U1', verdict: 'fixed', text: 'new switch' } },
    { name: 'a verdict in words', line: '@@ record item=U1 verdict=needs-parts speaker', want: { item: 'U1', verdict: 'parts', text: 'speaker' } },
    { name: 'a verdict with capitals', line: '@@ record item=U1 verdict=Needs_a_fix loose wire', want: { item: 'U1', verdict: 'fix', text: 'loose wire' } },
    { name: '"state" for verdict', line: '@@ record item=U1 state=ok', want: { item: 'U1', verdict: 'works', text: '' } },
    { name: 'a verdict it does not know is left out', line: '@@ record item=U1 verdict=maybe flickers', want: { item: 'U1', text: 'flickers' } },
    { name: 'a verdict with no item is a note', line: '@@ record verdict=parts some wire', want: { item: '', text: 'some wire' } },
    { name: 'an item in quotes, with a space', line: '@@ record item="U 14" verdict=works', want: { item: 'U-14', verdict: 'works', text: '' } },
    { name: 'an item in angle brackets', line: '@@ record item=<U14> verdict=works', want: { item: 'U14', verdict: 'works', text: '' } },
    { name: 'wrapped in back-ticks', line: '`@@ record item=U1 verdict=works`', want: { item: 'U1', verdict: 'works', text: '' } },
    { name: 'long words are cut', line: `@@ record ${'a'.repeat(400)}`, want: { item: '', text: 'a'.repeat(300) } },
    { name: 'nothing to record', line: '@@ record', want: null },
    { name: 'only a verdict', line: '@@ record verdict=works', want: null },
    { name: 'a state line', line: '@@ walk=none step=0/0 expect=none look=no', want: null },
    { name: 'words', line: 'record item=U1 verdict=works', want: null },
  ];
  for (const { name, line, want } of cases) {
    it(name, () => assert.deepEqual(parseRecordLine(line), want));
  }
});

describe('a record line written on the same line as the state line', () => {
  it('is split from it, with or without its own "@@"', () => {
    assert.deepEqual(splitRecord('@@ walk=none step=0/0 expect=none look=no @@ record item=U1 verdict=works'), {
      state: '@@ walk=none step=0/0 expect=none look=no ',
      record: '@@ record item=U1 verdict=works',
    });
    assert.deepEqual(splitRecord('@@ walk=none step=0/0 expect=none look=no record item=U1 verdict=works'), {
      state: '@@ walk=none step=0/0 expect=none look=no ',
      record: '@@ record item=U1 verdict=works',
    });
  });

  it('leaves a state line alone, and a record line alone', () => {
    assert.deepEqual(splitRecord('@@ walk=x step=1/2 expect=none look=no'), { state: '@@ walk=x step=1/2 expect=none look=no', record: '' });
    assert.deepEqual(splitRecord('@@ record item=U1 verdict=works'), { state: '', record: '@@ record item=U1 verdict=works' });
    assert.deepEqual(splitRecord('@@ walk=none step=0/0 expect=none look=no Record the value.'), { state: '@@ walk=none step=0/0 expect=none look=no Record the value.', record: '' });
  });

  it('is taken out of the text like a state line, so it is never spoken', () => {
    const stripper = new StateLineStripper();
    const pieces = [...stripper.push('@@ walk=none step=0/0 expect=none look=no\n@@ record item=U1 verdict=works\nNoted: it works.'), ...stripper.end()];
    assert.deepEqual(pieces, [{ state: '@@ walk=none step=0/0 expect=none look=no' }, { state: '@@ record item=U1 verdict=works' }, { text: 'Noted: it works.' }]);
  });
});
