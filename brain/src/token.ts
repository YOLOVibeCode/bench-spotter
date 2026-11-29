// The token every call must carry. It is made on first start, kept in a file only the owner can read,
// and never printed: not by the brain, not by "npm run pair", not by the desk client.

import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { chmodSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';

const TOKEN_SHAPE = /^[A-Za-z0-9._~-]{16,256}$/;

export class TokenError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'TokenError';
  }
}

/** A new token: 32 random bytes, written as 64 hex characters. */
export function newToken(): string {
  return randomBytes(32).toString('hex');
}

export function isTokenShaped(value: string): boolean {
  return TOKEN_SHAPE.test(value);
}

/** Reads the token file. Returns null when there is none. Tightens the file to mode 600 when it is looser. */
export function readToken(file: string): string | null {
  let text: string;
  try {
    text = readFileSync(file, 'utf8');
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return null;
    throw new TokenError(`The token file could not be read: ${file}`);
  }
  const token = text.trim();
  if (!isTokenShaped(token)) {
    throw new TokenError(`The token file does not hold a usable token: ${file}. Delete it and start the brain again to make a new one.`);
  }
  if ((statSync(file).mode & 0o077) !== 0) chmodSync(file, 0o600);
  return token;
}

/** Reads the token, or makes one on first start (folder mode 700, file mode 600). */
export function loadOrCreateToken(file: string): { token: string; created: boolean } {
  const existing = readToken(file);
  if (existing) return { token: existing, created: false };
  mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
  const token = newToken();
  try {
    writeFileSync(file, `${token}\n`, { mode: 0o600, flag: 'wx' });
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'EEXIST') {
      const raced = readToken(file);
      if (raced) return { token: raced, created: false };
    }
    throw new TokenError(`The token file could not be written: ${file}`);
  }
  chmodSync(file, 0o600);
  return { token, created: true };
}

/** Compares in constant time. Both sides are hashed first, so the length of the token does not show either. */
export function sameToken(given: string, expected: string): boolean {
  const a = createHash('sha256').update(given, 'utf8').digest();
  const b = createHash('sha256').update(expected, 'utf8').digest();
  return timingSafeEqual(a, b);
}

/** Takes the token out of an "Authorization: Bearer …" header. */
export function bearer(header: string | undefined): string | null {
  if (!header) return null;
  const match = /^Bearer\s+(\S+)\s*$/i.exec(header);
  return match ? match[1] : null;
}
