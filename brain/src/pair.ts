// npm run pair
// Puts the pairing link on the clipboard:  benchspotter://pair?url=<brain address>&token=<token>
// It prints that it did so, and nothing else. The token is never printed.

import { spawn } from 'node:child_process';
import { parseArgs } from 'node:util';
import { NOT_ENCRYPTED, TOKEN_IN_CHECKOUT, brainUrl, checkoutAbove, isLoopback, loadSettings, settingsPath, tokenPath } from './settings.ts';
import { loadOrCreateToken } from './token.ts';

export function pairingLink(url: string, token: string): string {
  return `benchspotter://pair?url=${encodeURIComponent(url)}&token=${encodeURIComponent(token)}`;
}

/** Hands text to a clipboard program on its standard input, so it never shows in a process list. */
export function copyWith(program: string, args: string[], text: string): Promise<void> {
  return new Promise((resolve, reject) => {
    const child = spawn(program, args, { stdio: ['pipe', 'ignore', 'ignore'] });
    child.on('error', () => reject(new Error(`The clipboard program "${program}" could not be run.`)));
    child.on('close', (code) => {
      if (code === 0) resolve();
      else reject(new Error(`The clipboard program "${program}" failed.`));
    });
    child.stdin.on('error', () => {});
    child.stdin.end(text);
  });
}

export interface PairOptions {
  /** The settings file. The token sits beside it. */
  file: string;
  /** The address to put in the link, when it is not http://host:port from the settings. */
  url?: string;
  copy?: (text: string) => Promise<void>;
  print?: (line: string) => void;
  env?: Record<string, string | undefined>;
}

export async function pair(options: PairOptions): Promise<void> {
  const print = options.print ?? ((line: string) => console.log(line));
  const copy = options.copy ?? ((text: string) => copyWith('pbcopy', [], text));
  // The address comes from the settings. Pairing must not fail because the notes folder moved, so only
  // the address is read here, with the fake brain's lighter checks.
  const settings = loadSettings({ file: options.file, env: options.env, overrides: { brain: 'fake' } });
  const url = options.url ?? brainUrl(settings);
  if (!/^https?:\/\/[^\s/]+/.test(url)) throw new Error('The address must start with http:// or https://');
  // The token is written beside the settings file. In a checkout it would be one "git add" from a commit.
  if (checkoutAbove(options.file)) throw new Error(TOKEN_IN_CHECKOUT);
  const { token, created } = loadOrCreateToken(tokenPath(options.file));
  await copy(pairingLink(url, token));
  if (created) print('A new token was made.');
  print(`The pairing link for ${url} is on the clipboard. Paste it into the app, under Settings.`);
  print('It holds the token, so copy something else afterwards to clear the clipboard.');
  print('A clipboard history tool keeps the link: delete it there too.');
  const address = new URL(url);
  if (isLoopback(address.hostname)) {
    print('Note: that address reaches the brain from this Mac only (the simulator can use it).');
    print('For the phone, set "host" in the settings to the Mac\'s private network address and run this again.');
  } else if (address.protocol === 'http:') {
    print(NOT_ENCRYPTED);
  }
}

async function main(): Promise<void> {
  const { values } = parseArgs({
    options: { config: { type: 'string' }, url: { type: 'string' }, help: { type: 'boolean', short: 'h' } },
  });
  if (values.help) {
    console.log('npm run pair [-- --url <brain address>] [-- --config <settings file>]\nPuts the pairing link on the clipboard. It never prints the token.');
    return;
  }
  await pair({ file: values.config ?? settingsPath(), url: values.url });
}

if (import.meta.main) {
  main().catch((error) => {
    console.error((error as Error).message);
    process.exit(1);
  });
}
