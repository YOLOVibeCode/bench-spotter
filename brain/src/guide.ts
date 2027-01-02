// The rules for the guide (prompt/guide.md) and the lines the brain writes to Claude.
// The command phrases live in ONE table, inside the rules. The code reads them from there, so the phrase the
// brain sends for "next" is always the phrase the rules explain.

import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { COMMANDS } from './protocol.ts';
import type { AskInput, Command } from './protocol.ts';

export const GUIDE_FILE = join(import.meta.dirname, '..', 'prompt', 'guide.md');

export type Phrases = Record<Command, string>;

export interface Guide {
  /** The file handed to Claude Code as the rules. */
  file: string;
  phrases: Phrases;
}

/** Reads the command table out of the rules. Fails with a clear sentence when a command has no phrase. */
export function readPhrases(guideText: string): Phrases {
  const found = new Map<string, string>();
  for (const line of guideText.split('\n')) {
    if (!line.trimStart().startsWith('|')) continue;
    const cells = line.split('|').map((cell) => cell.trim());
    const command = cells[1];
    const phrase = cells[2];
    if ((COMMANDS as readonly string[]).includes(command) && phrase) found.set(command, phrase);
  }
  const phrases = {} as Phrases;
  for (const command of COMMANDS) {
    const phrase = found.get(command);
    if (!phrase) throw new Error(`The rules for the guide have no phrase for the command "${command}" in their COMMANDS table.`);
    phrases[command] = phrase;
  }
  return phrases;
}

export function loadGuide(file: string = GUIDE_FILE): Guide {
  let text: string;
  try {
    text = readFileSync(file, 'utf8');
  } catch {
    throw new Error(`The rules for the guide could not be read (${file}).`);
  }
  return { file, phrases: readPhrases(text) };
}

export const LONG_PREFIX = '[detail=long] ';

/**
 * The line sent when a session starts. It names the files to read first, and, when the bench log is on, the
 * folder of the log inside the notes.
 */
export function primeLine(primeFiles: string[], benchLog: string = ''): string {
  const line = primeFiles.length ? `[prime] ${primeFiles.join(', ')}` : '[prime]';
  return benchLog ? `${line}\n[bench log] ${benchLog}` : line;
}

/**
 * The words Claude gets for one `/ask`. A command becomes its fixed phrase; a question or a reply goes as it is.
 * `resumePrefix` is the `[resume …]` line for a new conversation, or empty.
 */
export function composeText(input: AskInput, phrases: Phrases, resumePrefix: string = ''): string {
  // Square brackets at the start are the brain's own. The wearer's words never start with one.
  const spoken = input.text.replace(/^\s*\[/, '(');
  const words = input.kind === 'command' && input.command ? phrases[input.command] : spoken;
  const long = input.detail === 'long' || input.command === 'more';
  return `${resumePrefix}${long ? LONG_PREFIX : ''}${words}`;
}
