// The bench log on its own: the day's file, the pictures, the sheet. Everything goes into a temporary folder.

import assert from 'node:assert/strict';
import { existsSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { after, describe, it } from 'node:test';
import { BenchLog, BenchLogError, SHEET_FILE, dayOf, parseSheet, renderSheet, timeOf } from '../src/benchlog.ts';
import type { Exchange, Pictures } from '../src/benchlog.ts';
import { NO_WALK } from '../src/protocol.ts';
import type { AskInput, BenchRecord } from '../src/protocol.ts';
import { cleanUp, fakeJpeg, tempDir } from './support/helpers.ts';

after(cleanUp);

const AT = new Date(2027, 0, 2, 10, 42, 13);
const LATER = new Date(2027, 0, 2, 11, 5, 0);

function freshLog(pictures: Pictures = 'all'): BenchLog {
  return new BenchLog({ dir: join(tempDir('log'), 'bench-log'), pictures });
}

function question(text: string, image?: Buffer): AskInput {
  return { text, kind: 'question', detail: 'short', image };
}

function exchange(over: Partial<Exchange> = {}): Exchange {
  return {
    at: AT,
    input: question('The button feels loose.'),
    answer: 'Check the speaker lead. Is it loose?',
    meta: { walk: 'no-sound', step: 3, total: 12, expect: 'yesno', look: false },
    records: [],
    outcome: { kind: 'done' },
    ...over,
  };
}

const day = (log: BenchLog, at: Date = AT) => readFileSync(join(log.dir, `${dayOf(at)}.md`), 'utf8');
const sheet = (log: BenchLog) => readFileSync(join(log.dir, SHEET_FILE), 'utf8');
const parts: BenchRecord = { item: 'U14', verdict: 'parts', text: 'speaker lead' };

describe("the day's log", () => {
  it('writes the time, the place in the walkthrough, what was said and what was answered', () => {
    const log = freshLog();
    log.exchange(exchange());
    const text = day(log);
    assert.equal(dayOf(AT), '2027-01-02');
    assert.equal(timeOf(AT), '10:42:13');
    assert.ok(text.startsWith('# Bench log, 2027-01-02\n\n'), text);
    assert.match(text, /### 10:42:13 · no-sound, step 3 of 12\n\n\*\*You:\*\* The button feels loose\.\n\n\*\*Guide:\*\* Check the speaker lead\. Is it loose\?\n\n/);
  });

  it('adds every exchange at the end, in order, and names no walkthrough outside one', () => {
    const log = freshLog();
    log.exchange(exchange());
    log.exchange(exchange({ at: LATER, input: question('What fuse is it?'), answer: 'F1.', meta: NO_WALK }));
    const text = day(log);
    assert.ok(text.indexOf('10:42:13') < text.indexOf('### 11:05:00\n'), text);
    assert.match(text, /### 11:05:00\n\n\*\*You:\*\* What fuse is it\?\n\n\*\*Guide:\*\* F1\.\n\n$/);
    assert.equal(text.match(/^# Bench log/gm)?.length, 1, 'one heading for the day');
  });

  it('starts a new file on a new day', () => {
    const log = freshLog();
    log.exchange(exchange());
    const tomorrow = new Date(2027, 0, 3, 9, 0, 0);
    log.exchange(exchange({ at: tomorrow }));
    assert.ok(existsSync(join(log.dir, '2027-01-02.md')));
    assert.match(day(log, tomorrow), /^# Bench log, 2027-01-03\n\n### 09:00:00/);
  });

  it('writes a spoken command as the command, and keeps every answer on one line', () => {
    const log = freshLog();
    log.exchange(exchange({ input: { text: '', kind: 'command', command: 'next', detail: 'short' }, answer: 'Step 4 of 12.\nLook at the lens.' }));
    assert.match(day(log), /\*\*You:\*\* \*\(next\)\*\n\n\*\*Guide:\*\* Step 4 of 12\. Look at the lens\.\n/);
  });

  it('says when an answer was cut off or did not come', () => {
    const log = freshLog();
    log.exchange(exchange({ answer: 'Check the', outcome: { kind: 'cut' } }));
    log.exchange(exchange({ at: LATER, answer: '', meta: null, outcome: { kind: 'error', say: 'That took too long. Ask again.' } }));
    const text = day(log);
    assert.match(text, /\*\*Guide:\*\* Check the \*\(cut off\)\*/);
    assert.match(text, /### 11:05:00\n\n\*\*You:\*\* The button feels loose\.\n\n\*\*Guide:\*\* \*\(no answer: That took too long\. Ask again\.\)\*/);
  });

  it('notes when a session started and ended', () => {
    const log = freshLog();
    log.session(AT, 'started');
    log.session(LATER, 'ended');
    assert.match(day(log), /\*10:42 · A session started\.\*\n\n\*11:05 · A session ended\.\*\n\n$/);
  });

  it('makes the folder readable by this user only, with a .gitignore that keeps git out', () => {
    const log = freshLog();
    log.exchange(exchange({ input: question('Look.', fakeJpeg(2048)) }));
    assert.equal(statSync(log.dir).mode & 0o777, 0o700);
    assert.equal(readFileSync(join(log.dir, '.gitignore'), 'utf8').split('\n').filter((line) => line && !line.startsWith('#')).join(), '*');
    assert.equal(statSync(join(log.dir, '2027-01-02.md')).mode & 0o777, 0o600);
    assert.equal(statSync(join(log.dir, '2027-01-02')).mode & 0o777, 0o700);
    assert.equal(statSync(join(log.dir, '2027-01-02', '10-42-13.jpg')).mode & 0o777, 0o600);
  });
});

describe('pictures', () => {
  it('"all" keeps the picture as it came, beside the day, and links it', () => {
    const log = freshLog('all');
    const picture = fakeJpeg(4096);
    log.exchange(exchange({ input: question('Look.', picture) }));
    assert.deepEqual(readFileSync(join(log.dir, '2027-01-02', '10-42-13.jpg')), picture);
    assert.match(day(log), /!\[Picture at 10:42:13\]\(2027-01-02\/10-42-13\.jpg\)/);
  });

  it('two pictures in one second get their own names', () => {
    const log = freshLog('all');
    log.exchange(exchange({ input: question('Look.', fakeJpeg(1024)) }));
    log.exchange(exchange({ input: question('Look again.', fakeJpeg(2048)) }));
    assert.deepEqual(readdirSync(join(log.dir, '2027-01-02')).sort(), ['10-42-13-2.jpg', '10-42-13.jpg']);
    assert.equal(statSync(join(log.dir, '2027-01-02', '10-42-13-2.jpg')).size, 2048);
  });

  it('"none" keeps no picture, and "records" only the picture of an answer that recorded something and was heard', () => {
    const none = freshLog('none');
    none.exchange(exchange({ input: question('Look.', fakeJpeg(1024)), records: [parts] }));
    assert.ok(!existsSync(join(none.dir, '2027-01-02')));
    assert.doesNotMatch(day(none), /Picture/);

    const records = freshLog('records');
    records.exchange(exchange({ input: question('Look.', fakeJpeg(1024)) }));
    records.exchange(exchange({ input: question('Look.', fakeJpeg(1024)), records: [parts], outcome: { kind: 'cut' } }));
    assert.ok(!existsSync(join(records.dir, '2027-01-02')), 'no record, or not heard: no picture');
    records.exchange(exchange({ input: question('Look.', fakeJpeg(1024)), records: [parts] }));
    assert.deepEqual(readdirSync(join(records.dir, '2027-01-02')), ['10-42-13.jpg']);
  });
});

describe('records and the sheet', () => {
  it('a state goes into the log and onto the sheet, with the day it was recorded and a link to that day', () => {
    const log = freshLog();
    log.exchange(exchange({ records: [parts] }));
    assert.match(day(log), /> \*\*U14 · Needs parts:\*\* speaker lead\n/);
    assert.deepEqual(parseSheet(sheet(log)), [{ item: 'U14', state: 'Needs parts', what: 'speaker lead', when: '2027-01-02 10:42', log: '[2027-01-02](2027-01-02.md)' }]);
  });

  it('a note goes into the log only', () => {
    const log = freshLog();
    log.exchange(exchange({ records: [{ item: 'U14', text: 'replaced fuse F1' }, { item: '', text: 'the bench supply reads nine volts' }] }));
    assert.match(day(log), /> \*\*U14 · Note:\*\* replaced fuse F1\n\n> \*\*Note:\*\* the bench supply reads nine volts\n/);
    assert.ok(!existsSync(join(log.dir, SHEET_FILE)));
  });

  it('a later state of the same item takes its row, whatever the case of its name', () => {
    const log = freshLog();
    log.exchange(exchange({ records: [parts] }));
    log.exchange(exchange({ at: LATER, records: [{ item: 'u14', verdict: 'fixed', text: 'new switch fitted' }] }));
    const rows = parseSheet(sheet(log)) ?? [];
    assert.equal(rows.length, 1);
    assert.deepEqual([rows[0].state, rows[0].what, rows[0].when], ['Fixed', 'new switch fitted', '2027-01-02 11:05']);
  });

  it('sorts the rows by name the way a person counts, and keeps rows added or changed by hand', () => {
    const log = freshLog();
    log.exchange(exchange({ records: [{ item: 'U10', verdict: 'works', text: '' }] }));
    const handMade = sheet(log).replace(/\n$/, '\n| U2 | Needs a fix | unit sounds dead \\| check the speaker | 2027-01-01 | my own row |\n');
    writeFileSync(join(log.dir, SHEET_FILE), handMade);
    log.exchange(exchange({ records: [{ item: 'U9', verdict: 'fix', text: 'lens cracked' }] }));
    const rows = parseSheet(sheet(log)) ?? [];
    assert.deepEqual(rows.map((r) => r.item), ['U2', 'U9', 'U10']);
    assert.equal(rows[0].what, 'unit sounds dead | check the speaker', 'a bar inside a cell survives');
    assert.equal(rows[0].log, 'my own row');
    assert.match(sheet(log), /\| unit sounds dead \\\| check the speaker \|/);
  });

  it('a state from an answer that was cut off or failed is in the log, marked, and not on the sheet', () => {
    const log = freshLog();
    log.exchange(exchange({ records: [parts, { item: 'U14', text: 'a note' }], outcome: { kind: 'cut' } }));
    log.exchange(exchange({ at: LATER, records: [parts], outcome: { kind: 'error', say: 'Something went wrong.' } }));
    assert.match(day(log), /> \*\*U14 · Needs parts:\*\* speaker lead \*\(cut off before it was heard, so it is not on the sheet\)\*/);
    assert.match(day(log), /> \*\*U14 · Note:\*\* a note \*\(cut off before it was heard\)\*/);
    assert.ok(!existsSync(join(log.dir, SHEET_FILE)));
  });

  it('leaves a sheet alone that no longer has its table, and says why, after writing the log', () => {
    const log = freshLog();
    log.exchange(exchange({ records: [parts] }));
    writeFileSync(join(log.dir, SHEET_FILE), '# My own notes now\n\nNo table here.\n');
    assert.throws(() => log.exchange(exchange({ at: LATER, records: [parts] })), (error: unknown) => error instanceof BenchLogError && /sheet\.md no longer holds a table/.test(error.message));
    assert.equal(sheet(log), '# My own notes now\n\nNo table here.\n');
    assert.match(day(log), /### 11:05:00/, 'the log itself was written first');
    assert.deepEqual(readdirSync(log.dir).filter((name) => name.endsWith('.tmp')), [], 'no half-written sheet is left');
  });

  it('renders a sheet that reads back to the same rows', () => {
    const rows = [
      { item: 'U1', state: 'Works', what: '', when: '2027-01-02 10:00', log: '[2027-01-02](2027-01-02.md)' },
      { item: 'U3', state: 'Needs parts', what: 'a | b', when: '2027-01-02 10:01', log: '' },
    ];
    assert.deepEqual(parseSheet(renderSheet(rows)), rows);
    assert.equal(parseSheet('# nothing\n'), null);
    assert.deepEqual(parseSheet('| Item | State |\n|---|---|\n'), []);
  });
});
