// The desk client: how it reads a typed line, how it reads the event stream, and its one-question form
// run as a real program against the fake brain.

import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { after, describe, it } from 'node:test';
import { readEvents } from '../src/desk/client.ts';
import { classify, promptFor, readPicture, typedPath } from '../src/desk/spotter.ts';
import { NO_WALK } from '../src/protocol.ts';
import type { Meta } from '../src/protocol.ts';
import { BRAIN_DIR, TEST_TOKEN, cleanUp, collect, fakeJpeg, startService, tempDir, waitFor } from './support/helpers.ts';
import type { Running } from './support/helpers.ts';

const running: Running[] = [];
after(async () => {
  for (const r of running) await r.service.close();
  cleanUp();
});

const inWalk: Meta = { walk: 'lamp-check', step: 2, total: 5, expect: 'none', look: false };
const asked: Meta = { ...inWalk, expect: 'yesno' };

describe('what a typed line means', () => {
  it('walkthrough words are commands inside a walkthrough', () => {
    for (const [line, command] of [['next', 'next'], ['Next.', 'next'], ['done', 'next'], ['okay', 'next'], ['go back', 'back'], ['Where was I?', 'where'], ['leave this walk', 'leave']] as const) {
      assert.deepEqual(classify(line, inWalk), { what: 'ask', kind: 'command', command, text: line }, line);
    }
  });

  it('outside a walkthrough the same words are just words', () => {
    for (const line of ['next', 'done', 'okay', 'go back', 'where was I', 'leave this walk']) {
      assert.deepEqual(classify(line, NO_WALK), { what: 'ask', kind: 'question', text: line }, line);
    }
  });

  it('"tell me more" and "look" work anywhere', () => {
    assert.deepEqual(classify('tell me more', NO_WALK), { what: 'ask', kind: 'command', command: 'more', text: 'tell me more' });
    assert.deepEqual(classify('Look!', NO_WALK), { what: 'ask', kind: 'command', command: 'look', text: 'Look!' });
  });

  it('"say that again" is answered here, and "goodbye" ends the session', () => {
    assert.deepEqual(classify('Say that again.', inWalk), { what: 'again' });
    assert.deepEqual(classify('goodbye', NO_WALK), { what: 'goodbye' });
    assert.deepEqual(classify('end session', inWalk), { what: 'goodbye' });
  });

  it('after the guide asked something, the line is a reply', () => {
    assert.deepEqual(classify('yes', asked), { what: 'ask', kind: 'reply', text: 'yes' });
    assert.deepEqual(classify('three point three volts', { ...inWalk, expect: 'reading' }), { what: 'ask', kind: 'reply', text: 'three point three volts' });
    assert.deepEqual(classify('next', asked), { what: 'ask', kind: 'command', command: 'next', text: 'next' }, 'a command stays a command');
  });

  it('anything else is a question, and "next" inside a sentence is not a command', () => {
    assert.deepEqual(classify('what is this connector for?', NO_WALK), { what: 'ask', kind: 'question', text: 'what is this connector for?' });
    assert.deepEqual(classify('next to it is a red wire', inWalk), { what: 'ask', kind: 'question', text: 'next to it is a red wire' });
  });

  it('the one-question form takes the walkthrough words as commands', () => {
    assert.deepEqual(classify('next', NO_WALK, null), { what: 'ask', kind: 'command', command: 'next', text: 'next' });
  });
});

describe('the prompt', () => {
  it('shows the walkthrough, the step and what the guide waits for', () => {
    assert.equal(promptFor(NO_WALK), '> ');
    assert.equal(promptFor(inWalk), '[lamp-check 2/5] > ');
    assert.equal(promptFor(asked), '[lamp-check 2/5, yes or no?] > ');
    assert.equal(promptFor({ ...NO_WALK, expect: 'choice' }), '[which one?] > ');
  });
});

describe('reading the event stream', () => {
  async function parse(chunks: string[]): Promise<Array<{ event: string; data: string }>> {
    const encoder = new TextEncoder();
    async function* bytes() {
      for (const chunk of chunks) yield encoder.encode(chunk);
    }
    return collect(readEvents(bytes()));
  }

  it('an event ends at a blank line; comment lines are dropped', async () => {
    const got = await parse([': open\n\nevent: meta\ndata: {"walk":"none"}\n\n: ping\n\nevent: text\ndata: {"text":"Hi"}\n\n']);
    assert.deepEqual(got, [{ event: 'meta', data: '{"walk":"none"}' }, { event: 'text', data: '{"text":"Hi"}' }]);
  });

  it('works whatever way the bytes are cut', async () => {
    const stream = 'event: text\r\ndata: {"text":"one"}\r\n\r\nevent: done\ndata: {"interrupted":false}\n\n';
    for (let size = 1; size <= 9; size += 1) {
      const chunks: string[] = [];
      for (let i = 0; i < stream.length; i += size) chunks.push(stream.slice(i, i + size));
      assert.deepEqual(await parse(chunks), [{ event: 'text', data: '{"text":"one"}' }, { event: 'done', data: '{"interrupted":false}' }], `pieces of ${size}`);
    }
  });

  it('joins data that spans lines', async () => {
    assert.deepEqual(await parse(['event: x\ndata: a\ndata: b\n\n']), [{ event: 'x', data: 'a\nb' }]);
  });
});

describe('attaching a picture', () => {
  it('takes a JPEG and refuses anything else', () => {
    const dir = tempDir('pictures');
    const good = join(dir, 'board.jpg');
    writeFileSync(good, fakeJpeg(1234));
    assert.equal(Buffer.from(readPicture(good), 'base64').length, 1234);
    const text = join(dir, 'notes.txt');
    writeFileSync(text, 'not a picture');
    assert.throws(() => readPicture(text), /has to be a JPEG/);
    assert.throws(() => readPicture(join(dir, 'missing.jpg')), /could not be read/);
    const big = join(dir, 'big.jpg');
    writeFileSync(big, fakeJpeg(4 * 1024 * 1024 + 1));
    assert.throws(() => readPicture(big), /larger than four megabytes/);
  });
});

describe('a path typed after /look', () => {
  it('takes a path with ~, with quotes, and with a backslash before a space', () => {
    const home = '/home/someone';
    assert.equal(typedPath('/pictures/board.jpg', home), '/pictures/board.jpg');
    assert.equal(typedPath('  pictures/front panel.jpg ', home), 'pictures/front panel.jpg', 'a bare path with a space, as before');
    assert.equal(typedPath('~/board.jpg', home), '/home/someone/board.jpg');
    assert.equal(typedPath('~', home), '/home/someone');
    // Dragging a file into the Mac's terminal types a backslash in front of each space.
    assert.equal(typedPath('/pictures/front\\ panel\\ 2.jpg', home), '/pictures/front panel 2.jpg');
    assert.equal(typedPath("/pictures/it\\'s\\ here.jpg", home), "/pictures/it's here.jpg");
    assert.equal(typedPath('"/pictures/front panel.jpg"', home), '/pictures/front panel.jpg');
    assert.equal(typedPath("'/pictures/front panel.jpg'", home), '/pictures/front panel.jpg');
    assert.equal(typedPath("'~/front panel.jpg'", home), '/home/someone/front panel.jpg');
    assert.equal(typedPath('~/front\\ panel.jpg', home), '/home/someone/front panel.jpg');
    assert.equal(typedPath('~someone/board.jpg', home), '~someone/board.jpg', 'another person\'s home folder is not guessed');
  });

  it('a picture is read from each of those forms', () => {
    const dir = tempDir('my pictures');
    const file = join(dir, 'front panel.jpg');
    writeFileSync(file, fakeJpeg(2_048));
    for (const typed of [file, file.replaceAll(' ', '\\ '), `"${file}"`, `'${file}'`]) {
      assert.equal(Buffer.from(readPicture(typedPath(typed)), 'base64').length, 2_048, typed);
    }
  });
});

interface Ran {
  code: number;
  out: string;
  err: string;
  lines: Array<{ event: string; data: Record<string, unknown>; status?: number }>;
}

/** Runs bin/spotter as a program, with its settings and token in a temporary folder. */
function spotter(args: string[], config: string): Promise<Ran> {
  return new Promise((resolve) => {
    execFile(
      process.execPath,
      [join(BRAIN_DIR, 'bin', 'spotter'), ...args],
      { env: { PATH: process.env.PATH, HOME: tempDir('home'), SPOTTER_CONFIG: config }, timeout: 20_000 },
      (error, stdout, stderr) => {
        const lines = stdout.split('\n').filter((line) => line.startsWith('{')).map((line) => JSON.parse(line));
        resolve({ code: error ? ((error as { code?: number }).code ?? 1) : 0, out: stdout, err: stderr, lines });
      },
    );
  });
}

async function withFake(): Promise<{ config: string; url: string }> {
  const r = await startService();
  running.push(r);
  const dir = tempDir('config');
  const port = Number(new URL(r.url).port);
  writeFileSync(join(dir, 'brain.json'), JSON.stringify({ brain: 'fake', host: '127.0.0.1', port }));
  writeFileSync(join(dir, 'token'), `${TEST_TOKEN}\n`);
  chmodSync(join(dir, 'token'), 0o600);
  return { config: join(dir, 'brain.json'), url: r.url };
}

describe('spotter --once, as a program against the fake brain', () => {
  it('prints the events as JSON lines and never the token', async () => {
    const { config } = await withFake();
    const ran = await spotter(['--once', 'what is this connector for?'], config);
    assert.equal(ran.code, 0, ran.err);
    assert.equal(ran.lines[0].event, 'meta');
    assert.deepEqual(ran.lines[0].data, { walk: 'none', step: 0, total: 0, expect: 'none', look: false });
    assert.equal(ran.lines[ran.lines.length - 1].event, 'done');
    const text = ran.lines.filter((line) => line.event === 'text').map((line) => line.data.text).join('');
    assert.equal(text, 'This is the fake brain. No picture came with your question. You asked: what is this connector for?');
    assert.ok(!ran.out.includes(TEST_TOKEN) && !ran.err.includes(TEST_TOKEN));
    assert.equal(ran.out.split('\n').filter(Boolean).length, ran.lines.length, 'nothing but JSON lines on the output');
  });

  it('sends a picture file with --image', async () => {
    const { config } = await withFake();
    const picture = join(tempDir('pictures'), 'board.jpg');
    writeFileSync(picture, fakeJpeg(40 * 1024));
    const ran = await spotter(['--once', 'what colour is the wire?', '--image', picture], config);
    assert.equal(ran.code, 0, ran.err);
    const text = ran.lines.filter((line) => line.event === 'text').map((line) => line.data.text).join('');
    assert.match(text, /A picture of 40 kilobytes came with your question\./);
  });

  it('walks a procedure over several calls when it is given a session', async () => {
    const { config } = await withFake();
    const meta = (ran: Ran) => ran.lines.find((line) => line.event === 'meta')?.data;
    const start = await spotter(['--once', 'guide me through the lamp', '--session', 'desk-1'], config);
    assert.deepEqual(meta(start), { walk: 'lamp-check', step: 1, total: 5, expect: 'none', look: false });
    const next = await spotter(['--once', 'next', '--session', 'desk-1'], config);
    assert.deepEqual(meta(next), { walk: 'lamp-check', step: 2, total: 5, expect: 'yesno', look: false });
    const reply = await spotter(['--once', 'yes', '--kind', 'reply', '--session', 'desk-1'], config);
    assert.equal(meta(reply)?.step, 4);
    const where = await spotter(['--command', 'where', '--session', 'desk-1', '--end'], config);
    assert.equal(meta(where)?.step, 4);
    const after = await spotter(['--command', 'where', '--session', 'desk-1', '--end'], config);
    assert.equal(meta(after)?.walk, 'none', 'the session was ended, so this is a new one');
  });

  it('takes the address from --url', async () => {
    const { config, url } = await withFake();
    writeFileSync(config, JSON.stringify({ brain: 'fake', port: 1 }));
    const ran = await spotter(['--once', 'hello', '--url', url], config);
    assert.equal(ran.code, 0, ran.err);
  });

  it('a wrong token is a refusal: one error line, exit code 1', async () => {
    const { config } = await withFake();
    writeFileSync(join(config, '..', 'token'), 'another-token-0123456789\n');
    const ran = await spotter(['--once', 'hello'], config);
    assert.equal(ran.code, 1);
    assert.deepEqual(ran.lines, [{ event: 'error', data: { code: 'unauthorized', say: 'The brain did not accept the token. Pair the app with the brain again.' }, status: 401 }]);
    assert.ok(!ran.out.includes('another-token'));
  });

  it('an error event gives exit code 1', async () => {
    const { config } = await withFake();
    const ran = await spotter(['--once', 'fake error busy'], config);
    assert.equal(ran.code, 1);
    assert.deepEqual(ran.lines, [{ event: 'error', data: { code: 'busy', say: 'This is the fake error busy.' } }]);
  });

  it('says what to do when there is no token file, or no brain', async () => {
    // A port that was free a moment ago: nothing listens there.
    const gone = await startService();
    const port = Number(new URL(gone.url).port);
    await gone.service.close();
    const dir = tempDir('config');
    writeFileSync(join(dir, 'brain.json'), JSON.stringify({ brain: 'fake', port }));
    const noToken = await spotter(['--once', 'hello'], join(dir, 'brain.json'));
    assert.equal(noToken.code, 1);
    assert.match(noToken.err, /There is no token file .*Start the brain once/);

    writeFileSync(join(dir, 'token'), `${TEST_TOKEN}\n`);
    const noBrain = await spotter(['--once', 'hello'], join(dir, 'brain.json'));
    assert.equal(noBrain.code, 1);
    assert.match(noBrain.err, /The brain is not running at that address/);
  });

  it('refuses options it does not know, and shows the help', async () => {
    const { config } = await withFake();
    const bad = await spotter(['--once', 'hello', '--command', 'jump'], config);
    assert.equal(bad.code, 1);
    assert.match(bad.err, /--command must be one of: next, back, where, more, look, leave/);
    const help = await spotter(['--help'], config);
    assert.equal(help.code, 0);
    assert.match(help.out, /say that again/);
  });
});

/** Runs bin/spotter in its typing mode. `feed` writes the lines; it is given what was printed so far. */
function typing(args: string[], config: string, feed: (write: (line: string) => void, printed: () => string) => Promise<void>, env: Record<string, string> = {}): Promise<{ code: number | null; out: string }> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [join(BRAIN_DIR, 'bin', 'spotter'), ...args], {
      env: { PATH: process.env.PATH, HOME: tempDir('home'), SPOTTER_CONFIG: config, ...env },
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    let out = '';
    child.stdout.on('data', (chunk: Buffer) => (out += chunk.toString('utf8')));
    child.stderr.on('data', (chunk: Buffer) => (out += chunk.toString('utf8')));
    const giveUp = setTimeout(() => child.kill('SIGKILL'), 20_000);
    child.on('close', (code) => {
      clearTimeout(giveUp);
      resolve({ code, out });
    });
    feed((line) => child.stdin.write(`${line}\n`), () => out).then(() => child.stdin.end(), reject);
  });
}

describe('the typing mode, as a program against the fake brain', () => {
  it('a walkthrough typed line by line, with /look, say that again and goodbye', async () => {
    const { config } = await withFake();
    const picture = join(tempDir('my pictures'), 'cord switch.jpg');
    writeFileSync(picture, fakeJpeg(3 * 1024));
    const ran = await typing([], config, async (write, printed) => {
      // Each line is typed when the prompt for it is there, as a person would.
      const prompt = (ending: string) => waitFor(() => printed().endsWith(ending), 10_000);
      await prompt('\n> ');
      write('guide me through the lamp');
      await prompt('[lamp-check 1/5] > ');
      write('next');
      await prompt('[lamp-check 2/5, yes or no?] > ');
      write('yes');
      await prompt('[lamp-check 4/5] > ');
      write(`/look ${picture.replaceAll(' ', '\\ ')}`);
      await prompt('The picture goes with your next line.\n[lamp-check 4/5] > ');
      write('look');
      await waitFor(() => /That looks right for step 4\.\n {2}\(first words after \d+ ms\)\n\[lamp-check 4\/5\] > $/.test(printed()), 10_000);
      write('say that again');
      await waitFor(() => printed().split('That looks right for step 4.').length === 3, 10_000);
      write('goodbye');
    });
    assert.equal(ran.code, 0, ran.out);
    assert.match(ran.out, /The brain is ready \(fake, fake\)\./);
    assert.match(ran.out, /Step 1 of 5\. Unplug the lamp/);
    assert.match(ran.out, /Step 2 of 5\. Check the bulb\. Is it screwed in firmly\?/);
    assert.match(ran.out, /step 3 is skipped\. Step 4 of 5\./, '"yes" went as a reply');
    assert.match(ran.out, /A picture of 3 kilobytes came through\. That looks right for step 4\./);
    assert.match(ran.out, /The session is ended\.\n$/);
    assert.ok(!ran.out.includes(TEST_TOKEN));
  });

  it('the same with every line piped in at once, as from a file', async () => {
    const { config } = await withFake();
    const picture = join(tempDir('pictures'), 'switch.jpg');
    writeFileSync(picture, fakeJpeg(3 * 1024));
    const ran = await typing([], config, async (write) => {
      for (const line of ['guide me through the lamp', 'next', 'yes', `/look "${picture}"`, 'look', 'say that again', '/look', '/nothing', 'goodbye', 'this line comes after the session ended']) write(line);
    });
    assert.equal(ran.code, 0, ran.out);
    assert.match(ran.out, /Step 1 of 5\. Unplug the lamp/);
    assert.match(ran.out, /step 3 is skipped\. Step 4 of 5\./);
    assert.match(ran.out, /The picture goes with your next line\./);
    const seen = 'A picture of 3 kilobytes came through. That looks right for step 4.';
    assert.equal(ran.out.split(seen).length - 1, 2, 'the answer to "look", and once more for "say that again"');
    assert.match(ran.out, /Name a picture file: \/look <file\.jpg>/);
    assert.match(ran.out, /Unknown\. \/help shows the words\./);
    assert.match(ran.out, /The session is ended\.\n$/);
    assert.doesNotMatch(ran.out, /this line comes after/);
  });

  it('says what is wrong with a picture and carries on', async () => {
    const { config } = await withFake();
    const ran = await typing([], config, async (write) => {
      write('/look /no/such/picture.jpg');
      write('look');
      write('/quit');
    });
    assert.equal(ran.code, 0, ran.out);
    assert.match(ran.out, /The picture could not be read: \/no\/such\/picture\.jpg/);
    assert.match(ran.out, /No picture came with that\./);
  });

  it('--say hands each sentence to the speech program', async () => {
    const { config } = await withFake();
    // A stand-in for the Mac's "say", first on the PATH: it writes what it is given to a file.
    const bin = tempDir('bin');
    const heard = join(tempDir('heard'), 'sentences.txt');
    mkdirSync(bin, { recursive: true });
    writeFileSync(join(bin, 'say'), '#!/bin/sh\ncat >> "$HEARD"\necho >> "$HEARD"\n');
    chmodSync(join(bin, 'say'), 0o755);
    const sentences = () => (existsSync(heard) ? readFileSync(heard, 'utf8').split('\n').filter(Boolean) : []);
    const ran = await typing(['--say'], config, async (write) => {
      write('what is this connector for?');
      await waitFor(() => sentences().length === 3, 10_000);
      write('goodbye');
    }, { PATH: `${bin}:${process.env.PATH}`, HEARD: heard });
    assert.equal(ran.code, 0, ran.out);
    assert.deepEqual(sentences(), ['This is the fake brain.', 'No picture came with your question.', 'You asked: what is this connector for?']);
  });
});
