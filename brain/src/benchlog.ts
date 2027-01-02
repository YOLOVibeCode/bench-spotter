// The bench log: what was said and seen at the bench, kept on the Mac when the owner switches it on.
//
//   <log folder>/2027-01-02.md             every message and answer of that day, in order, with the time
//   <log folder>/2027-01-02/10-42-13.jpg   the picture the guide looked at, beside it (setting benchLogPictures)
//   <log folder>/sheet.md                  one row per item: the latest state the guide recorded with the wearer
//   <log folder>/.gitignore                "*", so that git never picks the log up
//
// The log folder lies inside the knowledge folder, so the guide can read it back ("what did we find on the last
// one?"). The brain's own code writes it: Claude Code still gets no tool that writes. The guide marks what the
// wearer settled with a record line (stateline.ts), and this file puts it on the sheet.
//
// Plain Markdown, so the log opens in any notes app. Every file is readable by this user only.

import { appendFileSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { VERDICT_WORDS } from './protocol.ts';
import type { AskInput, BenchRecord, Meta } from './protocol.ts';

/** Which pictures are kept: every one the guide looked at, only those of an answer that recorded something, none. */
export const PICTURES = ['all', 'records', 'none'] as const;
export type Pictures = (typeof PICTURES)[number];

export const SHEET_FILE = 'sheet.md';

const FOLDER_MODE = 0o700;
const FILE_MODE = 0o600;

/** How one answer ended. */
export type Outcome = { kind: 'done' } | { kind: 'cut' } | { kind: 'error'; say: string };

/** One message and what came back. */
export interface Exchange {
  /** When the message came in. */
  at: Date;
  input: AskInput;
  /** The words the wearer heard, as the brain sent them. */
  answer: string;
  /** Where the wearer was after the answer, or null when no answer came. */
  meta: Meta | null;
  records: BenchRecord[];
  outcome: Outcome;
}

/** One row of the sheet, as it is written. */
export interface SheetRow {
  item: string;
  state: string;
  what: string;
  when: string;
  log: string;
}

export class BenchLogError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'BenchLogError';
  }
}

function two(n: number): string {
  return String(n).padStart(2, '0');
}

/** The day, in the Mac's own time zone: 2027-01-02. It names the day's file and its folder of pictures. */
export function dayOf(at: Date): string {
  return `${at.getFullYear()}-${two(at.getMonth() + 1)}-${two(at.getDate())}`;
}

/** The time of day, in the Mac's own time zone: 10:42:13. */
export function timeOf(at: Date): string {
  return `${two(at.getHours())}:${two(at.getMinutes())}:${two(at.getSeconds())}`;
}

/** Words on one line: every run of spaces and line breaks becomes one space. */
function oneLine(text: string): string {
  return text.replace(/\s+/g, ' ').trim();
}

function said(input: AskInput): string {
  if (input.kind === 'command' && input.command) return `*(${input.command})*`;
  return oneLine(input.text) || '*(no words)*';
}

function answered(e: Exchange): string {
  const words = oneLine(e.answer);
  if (e.outcome.kind === 'error') return `${words ? `${words} ` : ''}*(no answer: ${oneLine(e.outcome.say)})*`;
  if (e.outcome.kind === 'cut') return `${words ? `${words} ` : ''}*(cut off)*`;
  return words || '*(no words)*';
}

function recordLine(r: BenchRecord, heard: boolean): string {
  const head = [r.item, r.verdict ? VERDICT_WORDS[r.verdict] : 'Note'].filter(Boolean).join(' · ');
  const text = oneLine(r.text) || '-';
  const cut = heard ? '' : ` *(cut off before it was heard${r.item && r.verdict ? ', so it is not on the sheet' : ''})*`;
  return `> **${head}:** ${text}${cut}`;
}

/** The cells of one table row. "\|" is a bar inside a cell. */
function splitCells(line: string): string[] {
  const inner = line.trim().replace(/^\|/, '').replace(/(?<!\\)\|$/, '');
  const cells: string[] = [];
  let current = '';
  for (let i = 0; i < inner.length; i++) {
    const c = inner[i];
    if (c === '\\' && inner[i + 1] === '|') {
      current += '|';
      i++;
    } else if (c === '|') {
      cells.push(current.trim());
      current = '';
    } else {
      current += c;
    }
  }
  cells.push(current.trim());
  return cells;
}

function cell(text: string): string {
  return oneLine(text).replace(/\|/g, '\\|');
}

/**
 * Reads the rows of the sheet's table, rows changed or added by hand included. Null when the file has no table
 * whose first column is "Item": the brain then leaves it alone.
 */
export function parseSheet(text: string): SheetRow[] | null {
  const rows: SheetRow[] = [];
  let header = false;
  for (const line of text.split('\n')) {
    if (!line.trim().startsWith('|')) continue;
    const cells = splitCells(line);
    if (!header) {
      if (cells[0]?.toLowerCase() === 'item') header = true;
      continue;
    }
    if (cells.every((c) => /^:?-{3,}:?$/.test(c))) continue;
    if (!cells[0]) continue;
    rows.push({ item: cells[0], state: cells[1] ?? '', what: cells[2] ?? '', when: cells[3] ?? '', log: cells[4] ?? '' });
  }
  return header ? rows : null;
}

/** The whole sheet, rows in the order of their names: "U2" before "U10". */
export function renderSheet(rows: SheetRow[]): string {
  const sorted = [...rows].sort((a, b) => a.item.localeCompare(b.item, 'en', { numeric: true, sensitivity: 'base' }));
  return [
    '# Bench sheet',
    '',
    'The latest state of each item, as the guide recorded it with the wearer. Every record is also in the log of its',
    'day. The brain rewrites this table when it records a state, and keeps the rows you change or add by hand.',
    '',
    '| Item | State | What | When | Log |',
    '|---|---|---|---|---|',
    ...sorted.map((r) => `| ${cell(r.item)} | ${cell(r.state)} | ${cell(r.what)} | ${cell(r.when)} | ${cell(r.log)} |`),
    '',
  ].join('\n');
}

export interface BenchLogOptions {
  /** The log folder: a folder inside the knowledge folder. It is made when it is missing. */
  dir: string;
  pictures: Pictures;
}

export class BenchLog {
  readonly dir: string;
  readonly pictures: Pictures;

  constructor(options: BenchLogOptions) {
    this.dir = options.dir;
    this.pictures = options.pictures;
  }

  /** Makes the folder and its .gitignore. Run at the start too, so a folder that cannot be made is found at once. */
  prepare(): void {
    mkdirSync(this.dir, { recursive: true, mode: FOLDER_MODE });
    const ignore = join(this.dir, '.gitignore');
    if (!existsSync(ignore)) {
      writeFileSync(ignore, "# Written by Bench Spotter's brain: the bench log is never committed.\n*\n", { mode: FILE_MODE });
    }
  }

  /** A line in the day's log that a session started or ended. */
  session(at: Date, what: 'started' | 'ended'): void {
    this.append(at, `*${timeOf(at).slice(0, 5)} · A session ${what}.*\n\n`);
  }

  /**
   * Writes one message and its answer into the day's log, with the picture beside it when the setting keeps it,
   * and puts the states it recorded on the sheet. A state from an answer that was cut off, or that failed, is
   * written in the log but not put on the sheet: the wearer did not hear it.
   */
  exchange(e: Exchange): void {
    const day = dayOf(e.at);
    const time = timeOf(e.at);
    const heard = e.outcome.kind === 'done';
    const where = e.meta && e.meta.walk !== 'none' ? ` · ${e.meta.walk}, step ${e.meta.step} of ${e.meta.total}` : '';
    const parts = [`### ${time}${where}`, `**You:** ${said(e.input)}`, `**Guide:** ${answered(e)}`];
    const keep = this.pictures === 'all' || (this.pictures === 'records' && heard && e.records.length > 0);
    if (e.input.image && keep) parts.push(`![Picture at ${time}](${day}/${this.savePicture(day, time, e.input.image)})`);
    for (const r of e.records) parts.push(recordLine(r, heard));
    this.append(e.at, `${parts.join('\n\n')}\n\n`);

    const states = heard ? e.records.filter((r) => r.item && r.verdict) : [];
    if (states.length) this.putOnSheet(states, e.at);
  }

  private append(at: Date, text: string): void {
    this.prepare();
    const file = join(this.dir, `${dayOf(at)}.md`);
    if (!existsSync(file)) writeFileSync(file, `# Bench log, ${dayOf(at)}\n\n`, { mode: FILE_MODE });
    appendFileSync(file, text, { mode: FILE_MODE });
  }

  /** Saves the picture as it came and returns its file name. Two in one second get "-2", "-3". */
  private savePicture(day: string, time: string, image: Buffer): string {
    const folder = join(this.dir, day);
    mkdirSync(folder, { recursive: true, mode: FOLDER_MODE });
    const base = time.replaceAll(':', '-');
    let name = `${base}.jpg`;
    for (let n = 2; existsSync(join(folder, name)); n++) name = `${base}-${n}.jpg`;
    writeFileSync(join(folder, name), image, { mode: FILE_MODE, flag: 'wx' });
    return name;
  }

  private putOnSheet(records: BenchRecord[], at: Date): void {
    const file = join(this.dir, SHEET_FILE);
    let rows: SheetRow[] = [];
    if (existsSync(file)) {
      const found = parseSheet(readFileSync(file, 'utf8'));
      if (!found) throw new BenchLogError(`${SHEET_FILE} no longer holds a table that starts with "Item", so the brain did not change it`);
      rows = found;
    }
    const day = dayOf(at);
    for (const r of records) {
      if (!r.verdict) continue;
      const row: SheetRow = {
        item: r.item,
        state: VERDICT_WORDS[r.verdict],
        what: oneLine(r.text),
        when: `${day} ${timeOf(at).slice(0, 5)}`,
        log: `[${day}](${day}.md)`,
      };
      const i = rows.findIndex((x) => x.item.toLowerCase() === r.item.toLowerCase());
      if (i >= 0) rows[i] = row;
      else rows.push(row);
    }
    // Written beside it and moved into place: a sheet is never left half written.
    const temp = join(this.dir, `.${SHEET_FILE}.tmp`);
    writeFileSync(temp, renderSheet(rows), { mode: FILE_MODE });
    renameSync(temp, file);
  }
}
