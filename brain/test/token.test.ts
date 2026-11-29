import assert from 'node:assert/strict';
import { chmodSync, existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { after, describe, it } from 'node:test';
import { copyWith, pair, pairingLink } from '../src/pair.ts';
import { NOT_ENCRYPTED, tokenPath } from '../src/settings.ts';
import { TokenError, bearer, isTokenShaped, loadOrCreateToken, newToken, readToken, sameToken } from '../src/token.ts';
import { cleanUp, tempDir } from './support/helpers.ts';

after(cleanUp);

describe('the token', () => {
  it('is 32 random bytes, written as 64 hex characters', () => {
    const a = newToken();
    const b = newToken();
    assert.match(a, /^[0-9a-f]{64}$/);
    assert.notEqual(a, b);
    assert.ok(isTokenShaped(a));
  });

  it('is made on first start, in a file only the owner can read', () => {
    const file = join(tempDir('config'), 'nested', 'token');
    const first = loadOrCreateToken(file);
    assert.equal(first.created, true);
    assert.equal(statSync(file).mode & 0o777, 0o600);
    assert.equal(statSync(join(file, '..')).mode & 0o777, 0o700);
    assert.equal(readFileSync(file, 'utf8').trim(), first.token);
  });

  it('is read again on the next start, not made again', () => {
    const file = join(tempDir('config'), 'token');
    const first = loadOrCreateToken(file);
    const second = loadOrCreateToken(file);
    assert.equal(second.created, false);
    assert.equal(second.token, first.token);
  });

  it('a token file that others could read is tightened to mode 600', () => {
    const file = join(tempDir('config'), 'token');
    writeFileSync(file, `${newToken()}\n`, { mode: 0o644 });
    chmodSync(file, 0o644);
    readToken(file);
    assert.equal(statSync(file).mode & 0o777, 0o600);
  });

  it('a token file with rubbish in it is refused, and the rubbish is not shown', () => {
    const file = join(tempDir('config'), 'token');
    writeFileSync(file, 'short and with spaces\n');
    assert.throws(() => readToken(file), (error: unknown) => error instanceof TokenError && !error.message.includes('short and with'));
  });

  it('no file means no token', () => {
    assert.equal(readToken(join(tempDir('config'), 'token')), null);
  });

  it('is compared whole, whatever the lengths', () => {
    const token = newToken();
    assert.equal(sameToken(token, token), true);
    assert.equal(sameToken(`${token}x`, token), false);
    assert.equal(sameToken(token.slice(0, 10), token), false);
    assert.equal(sameToken('', token), false);
  });

  it('comes out of the Authorization header', () => {
    assert.equal(bearer('Bearer abc.def-123'), 'abc.def-123');
    assert.equal(bearer('bearer   abc'), 'abc');
    assert.equal(bearer('Basic abc'), null);
    assert.equal(bearer('Bearer'), null);
    assert.equal(bearer(undefined), null);
  });
});

describe('npm run pair', () => {
  it('builds the pairing link', () => {
    assert.equal(
      pairingLink('http://192.0.2.10:8791', 'abc123'),
      'benchspotter://pair?url=http%3A%2F%2F192.0.2.10%3A8791&token=abc123',
    );
  });

  it('puts the link on the clipboard and prints only that it did', async () => {
    const dir = tempDir('config');
    const file = join(dir, 'brain.json');
    writeFileSync(file, JSON.stringify({ host: '192.0.2.10', port: 8791 }));
    const copied: string[] = [];
    const printed: string[] = [];
    await pair({ file, copy: async (text) => void copied.push(text), print: (line) => printed.push(line) });

    const token = readFileSync(tokenPath(file), 'utf8').trim();
    assert.equal(copied.length, 1);
    assert.equal(copied[0], pairingLink('http://192.0.2.10:8791', token));
    const all = printed.join('\n');
    assert.ok(!all.includes(token), 'the token is never printed');
    assert.ok(!all.includes('benchspotter://'), 'the link is never printed');
    assert.match(all, /is on the clipboard/);
  });

  it('warns when the address only works on this Mac', async () => {
    const file = join(tempDir('config'), 'brain.json');
    const printed: string[] = [];
    await pair({ file, copy: async () => {}, print: (line) => printed.push(line) });
    assert.match(printed.join('\n'), /from this Mac only/);
    assert.ok(!printed.includes(NOT_ENCRYPTED), 'nothing leaves the Mac on that address');
  });

  it('prints that a history tool keeps the link', async () => {
    const file = join(tempDir('config'), 'brain.json');
    const printed: string[] = [];
    await pair({ file, copy: async () => {}, print: (line) => printed.push(line) });
    assert.ok(printed.includes('A clipboard history tool keeps the link: delete it there too.'));
  });

  it('says that the link to the brain is not encrypted, for any address but this Mac', async () => {
    const dir = tempDir('config');
    const file = join(dir, 'brain.json');
    writeFileSync(file, JSON.stringify({ host: '192.0.2.10', port: 8791 }));
    const said = async (url?: string) => {
      const printed: string[] = [];
      await pair({ file, url, copy: async () => {}, print: (line) => printed.push(line) });
      return printed.includes(NOT_ENCRYPTED);
    };
    assert.equal(await said(), true, 'the address from the settings');
    assert.equal(await said('http://mac.example.test:8791'), true, 'a name');
    assert.equal(await said('http://[fd00::1]:8791'), true);
    assert.equal(await said('https://brain.example.test'), false, 'something in front of the brain encrypts');
    assert.equal(await said('http://localhost:8791'), false);
    assert.equal(await said('http://[::1]:8791'), false);
  });

  it('refuses a settings file inside a git checkout, and makes no token there', async () => {
    const checkout = tempDir('checkout');
    mkdirSync(join(checkout, '.git'));
    mkdirSync(join(checkout, 'brain'));
    const file = join(checkout, 'brain', 'brain.local.json');
    const copied: string[] = [];
    await assert.rejects(pair({ file, copy: async (text) => void copied.push(text), print: () => {} }), /Keep the settings file outside a git checkout: the token is written beside it\./);
    assert.equal(existsSync(tokenPath(file)), false);
    assert.deepEqual(copied, []);
  });

  it('takes another address for the link', async () => {
    const file = join(tempDir('config'), 'brain.json');
    const copied: string[] = [];
    await pair({ file, url: 'https://brain.example.test', copy: async (text) => void copied.push(text), print: () => {} });
    assert.ok(copied[0].startsWith('benchspotter://pair?url=https%3A%2F%2Fbrain.example.test&token='));
    await assert.rejects(pair({ file, url: 'brain.example.test', copy: async () => {}, print: () => {} }), /must start with http/);
  });

  it('hands the link to the clipboard program on its input, not as an argument', async () => {
    const out = join(tempDir('clip'), 'clipboard.txt');
    await copyWith(process.execPath, ['-e', `process.stdin.pipe(require('node:fs').createWriteStream(${JSON.stringify(out)}))`], 'the link');
    assert.ok(existsSync(out));
    assert.equal(readFileSync(out, 'utf8'), 'the link');
    await assert.rejects(copyWith('no-such-clipboard-program', [], 'x'), /could not be run/);
  });
});
