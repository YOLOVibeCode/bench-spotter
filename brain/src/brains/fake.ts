// The fake brain: fixed answers and one scripted walkthrough, with no Claude at all.
// It is what the iPhone app's tests run against, and a way to try the app or the desk client on a new computer.
// Its script is written out in docs/brain.md. Change both together.

import { BrainError, SAY, VERDICT_WORDS } from '../protocol.ts';
import type { AskInput, BenchRecord, BrainEvent, ErrorCode, Expect, Meta, Verdict, WalkPlace } from '../protocol.ts';
import { sleep } from './brain.ts';
import type { Brain, Health } from './brain.ts';

export const FAKE_WALK = 'lamp-check';

interface Step {
  say: string;
  more: string;
  short: string;
  expect: Expect;
  look: boolean;
}

/** The scripted walkthrough: checking a desk lamp. Step 2 is a yes-or-no check, and "yes" skips step 3. */
export const FAKE_STEPS: readonly Step[] = [
  {
    say: 'Step 1 of 5. Unplug the lamp before you touch it, because it runs on mains power. Say next when it is unplugged.',
    more: 'Step 1 of 5 is about safety. The lamp runs on mains power, and the bulb holder is live while it is plugged in. Pull the plug out of the wall, not just the switch. Wait a moment if the bulb was on, because it can be hot. Then say next.',
    short: 'unplug the lamp',
    expect: 'none',
    look: false,
  },
  {
    say: 'Step 2 of 5. Check the bulb. Is it screwed in firmly?',
    more: 'Step 2 of 5 is a check. Hold the bulb by the glass and turn it gently to the right. If it turns more than a little, it was loose. A loose bulb is the most common reason a lamp does not light. Tell me yes if it was firm, or no if it was loose.',
    short: 'check that the bulb is firm',
    expect: 'yesno',
    look: false,
  },
  {
    say: 'Step 3 of 5. Screw the bulb in until it is snug, not hard.',
    more: 'Step 3 of 5 is the fix for a loose bulb. Turn the bulb to the right until it stops. Snug is enough. Forcing it can break the glass or the holder. Then say next.',
    short: 'screw the bulb in',
    expect: 'none',
    look: false,
  },
  {
    say: 'Step 4 of 5. Look at the switch on the cord, and say look when you have it in view.',
    more: 'Step 4 of 5 is a look at the switch. Find the switch on the cord, between the plug and the lamp. Hold it so the glasses can see it, and say look. I will tell you whether a picture came through. Then say next.',
    short: 'look at the switch on the cord',
    expect: 'none',
    look: true,
  },
  {
    say: 'Step 5 of 5. Plug the lamp in and switch it on. Does it light?',
    more: 'Step 5 of 5 is the last test. Plug the lamp back into the wall. Switch it on. Tell me yes if it lights, or no if it stays dark. That ends the walkthrough either way.',
    short: 'plug it in and try it',
    expect: 'yesno',
    look: false,
  },
];

const TOTAL = FAKE_STEPS.length;

interface FakeSession {
  /** 0 outside the walkthrough; otherwise the step, 1 to 5. */
  step: number;
  /** The steps given so far, for "go back". */
  history: number[];
  /** The step where the walkthrough was left, for coming back to it. */
  left: number | null;
  /** The long form of the last answer, for "tell me more". */
  lastMore: string;
  /** "fake reading" or "fake choice" was the last message: the reply to it is not the answer to a step's check. */
  asked: boolean;
  /** The "fake error <code> once" switches that have fired. */
  fired: Set<string>;
  running: { cancelled: boolean } | null;
}

const CODES: readonly ErrorCode[] = ['not_signed_in', 'busy', 'timeout', 'brain_restarted', 'bad_request'];

export interface FakeOptions {
  /** Milliseconds between two pieces of text. */
  delayMs?: number;
}

function saidYes(text: string): boolean {
  return /\b(yes|yeah|yep|yup|correct|it is|it does|it did|firm|lights)\b/i.test(text) && !saidNo(text);
}

function saidNo(text: string): boolean {
  return /\b(no|nope|not|isn't|doesn't|didn't|loose|dark)\b/i.test(text);
}

const LONG_FILLER =
  ' The fake brain has no notes and does not look at the picture. It gives the same kind of answer every time. That makes it useful for tests. A real answer would come from your notes. This is the end of the long answer.';

export class FakeBrain implements Brain {
  readonly name = 'fake' as const;
  readonly model = 'fake';
  private sessions = new Map<string, FakeSession>();
  private delayMs: number;

  constructor(options: FakeOptions = {}) {
    this.delayMs = options.delayMs ?? 40;
  }

  async start(session: string, resume?: WalkPlace): Promise<void> {
    if (this.sessions.has(session)) return;
    const fresh: FakeSession = { step: 0, history: [], left: null, lastMore: '', asked: false, fired: new Set(), running: null };
    if (resume && resume.walk === FAKE_WALK && resume.step >= 1 && resume.step <= TOTAL) {
      fresh.step = resume.step;
      fresh.history = [resume.step];
    }
    this.sessions.set(session, fresh);
  }

  has(session: string): boolean {
    return this.sessions.has(session);
  }

  async cancel(session: string): Promise<void> {
    const running = this.sessions.get(session)?.running;
    if (running) running.cancelled = true;
  }

  /** The fake brain holds nothing open, so a session that rests stays as it is. */
  async rest(_session: string): Promise<void> {}

  async end(session: string): Promise<void> {
    await this.cancel(session);
    this.sessions.delete(session);
  }

  async health(): Promise<Health> {
    return { signedIn: true };
  }

  async shutdown(): Promise<void> {
    for (const session of [...this.sessions.keys()]) await this.end(session);
  }

  async *ask(session: string, input: AskInput): AsyncGenerator<BrainEvent, void, void> {
    const s = this.sessions.get(session);
    if (!s) {
      yield { type: 'error', code: 'bad_request', say: SAY.noSession };
      return;
    }
    const ticket = { cancelled: false };
    s.running = ticket;
    try {
      // Switches for tests, said as a question: "fake error timeout", "fake error brain_restarted once",
      // "fake working", "fake slow", "fake silence". ("fake reading" and "fake choice" are answers: see answer.)
      const trigger = input.kind === 'command' ? null : /\bfake (error|working|slow|silence)\b(?:\s+([a-z_]+))?(?:\s+([a-z]+))?/i.exec(input.text);
      if (trigger && trigger[1].toLowerCase() === 'error') {
        const code = CODES.find((c) => c === trigger[2]) ?? 'busy';
        // "once": the error comes the first time only. The same words again are answered, after "working",
        // the way a brain answers that had to start its conversation again.
        const once = trigger[3]?.toLowerCase() === 'once' || trigger[2]?.toLowerCase() === 'once';
        if (!once || !s.fired.has(code)) {
          if (once) s.fired.add(code);
          await sleep(this.delayMs);
          yield { type: 'error', code, say: `This is the fake error ${code.replaceAll('_', ' ')}.` };
          return;
        }
        yield { type: 'working' };
      }
      if (trigger && trigger[1].toLowerCase() === 'working') {
        yield { type: 'working' };
        if (await this.pause(ticket, this.delayMs * 8)) return yield { type: 'done', interrupted: true };
      }
      if (trigger && trigger[1].toLowerCase() === 'silence') {
        if (await this.pause(ticket, 12_000)) return yield { type: 'done', interrupted: true };
      }
      const slow = trigger?.[1].toLowerCase() === 'slow';

      // An answer that is cancelled does not count: the walkthrough stays where it was before the message, so a
      // "next" that was cut off does not make the next "next" skip a step.
      const kept = { step: s.step, history: [...s.history], left: s.left, lastMore: s.lastMore, asked: s.asked };
      const answer = this.answer(s, input, slow);
      await sleep(this.delayMs);
      if (ticket.cancelled) {
        Object.assign(s, kept);
        return yield { type: 'done', interrupted: true };
      }
      yield { type: 'meta', meta: answer.meta };
      if (answer.record) yield { type: 'record', record: answer.record };
      for (const piece of answer.text.match(/\S+\s*/g) ?? []) {
        if (await this.pause(ticket, slow ? this.delayMs * 4 : this.delayMs)) {
          Object.assign(s, kept);
          const back = this.meta(s);
          if (JSON.stringify(back) !== JSON.stringify(answer.meta)) yield { type: 'meta', meta: back };
          return yield { type: 'done', interrupted: true };
        }
        yield { type: 'text', text: piece };
      }
      yield { type: 'done', interrupted: false };
    } finally {
      if (s.running === ticket) s.running = null;
    }
  }

  /** Waits, in small slices, so a cancel is noticed quickly. Returns true when the answer was cancelled. */
  private async pause(ticket: { cancelled: boolean }, ms: number): Promise<boolean> {
    const until = Date.now() + ms;
    while (!ticket.cancelled && Date.now() < until) await sleep(Math.min(20, Math.max(1, until - Date.now())));
    return ticket.cancelled;
  }

  private meta(s: FakeSession): Meta {
    if (s.step === 0) return { walk: 'none', step: 0, total: 0, expect: 'none', look: false };
    const step = FAKE_STEPS[s.step - 1];
    return { walk: FAKE_WALK, step: s.step, total: TOTAL, expect: step.expect, look: step.look };
  }

  private goTo(s: FakeSession, step: number, lead = ''): { meta: Meta; text: string } {
    s.step = step;
    s.history.push(step);
    s.lastMore = FAKE_STEPS[step - 1].more;
    return { meta: this.meta(s), text: `${lead}${FAKE_STEPS[step - 1].say}` };
  }

  private finish(s: FakeSession, text: string): { meta: Meta; text: string } {
    s.step = 0;
    s.history = [];
    s.left = null;
    s.lastMore = text;
    return { meta: this.meta(s), text };
  }

  /** Moves on from the current step. `outcome` is the answer to its check, or null for a plain "next". */
  private advance(s: FakeSession, outcome: 'yes' | 'no' | null): { meta: Meta; text: string } {
    if (s.step === 2) {
      if (outcome === 'no') return this.goTo(s, 3, 'The bulb was loose. ');
      return this.goTo(s, 4, outcome === 'yes' ? 'Good, the bulb is firm, so step 3 is skipped. ' : 'Taking the bulb as firm. ');
    }
    if (s.step === 5) {
      if (outcome === 'no') return this.finish(s, 'Then the fault is past this list. Leave the lamp unplugged and tag it. The walkthrough is finished.');
      return this.finish(s, outcome === 'yes' ? 'Good, the lamp works. The walkthrough is finished.' : 'Taking it that the lamp lights. The walkthrough is finished.');
    }
    return this.goTo(s, s.step + 1);
  }

  private answer(s: FakeSession, input: AskInput, slow: boolean): { meta: Meta; text: string; record?: BenchRecord } {
    const inWalk = s.step > 0;
    const none = 'No walkthrough is in progress.';
    // The reply to "fake reading" or "fake choice" is answered as a plain question, further down.
    const afterSwitch = s.asked;
    s.asked = false;

    if (input.kind === 'command') {
      switch (input.command) {
        case 'next':
          return inWalk ? this.advance(s, null) : { meta: this.meta(s), text: none };
        case 'back': {
          if (!inWalk) return { meta: this.meta(s), text: none };
          if (s.history.length < 2) return { meta: this.meta(s), text: `This is the first step. ${FAKE_STEPS[s.step - 1].say}` };
          s.history.pop();
          const before = s.history.pop() as number;
          return this.goTo(s, before, 'Going back. ');
        }
        case 'where': {
          if (!inWalk) {
            const text = s.left ? `${none} You left the lamp check at step ${s.left}.` : none;
            return { meta: this.meta(s), text };
          }
          const after = s.step < TOTAL ? `After it comes: ${FAKE_STEPS[s.step].short}.` : 'It is the last step.';
          return { meta: this.meta(s), text: `You are on step ${s.step} of ${TOTAL}: ${FAKE_STEPS[s.step - 1].short}. ${after}` };
        }
        case 'more':
          return { meta: this.meta(s), text: s.lastMore || 'There is nothing to say more about yet.' };
        case 'look': {
          if (!input.image) return { meta: { ...this.meta(s), look: true }, text: 'No picture came with that. Look at the part and say look again.' };
          const size = `A picture of ${Math.max(1, Math.round(input.image.length / 1024))} kilobytes came through.`;
          return { meta: { ...this.meta(s), look: false }, text: inWalk ? `${size} That looks right for step ${s.step}.` : size };
        }
        case 'leave': {
          if (!inWalk) return { meta: this.meta(s), text: none };
          s.left = s.step;
          const text = `Leaving the lamp check. I will remember step ${s.step}.`;
          s.step = 0;
          s.history = [];
          return { meta: this.meta(s), text };
        }
        default:
          throw new BrainError('bad_request', SAY.badCommand);
      }
    }

    const text = input.text;
    // "fake record U12 parts": a record for the bench log, as the real guide marks one. The walkthrough stays.
    const marks = /\bfake record\s+([A-Za-z0-9._#/-]+)(?:\s+(works|fixed|fix|parts)\b)?/i.exec(text);
    if (marks) {
      const verdict = marks[2]?.toLowerCase() as Verdict | undefined;
      const record: BenchRecord = { item: marks[1], text: 'recorded by the fake brain' };
      if (verdict) record.verdict = verdict;
      const say = `Noted: ${marks[1]}${verdict ? `, ${VERDICT_WORDS[verdict].toLowerCase()}` : ''}.`;
      s.lastMore = say;
      return { meta: this.meta(s), text: say, record };
    }
    const asks = /\bfake (reading|choice)\b/i.exec(text);
    if (asks) {
      // The two waits the walkthrough does not have. The walkthrough stays where it is.
      const reading = asks[1].toLowerCase() === 'reading';
      const say = reading ? 'What does the label on the bulb say?' : 'Do you want the short list or the long one?';
      s.asked = true;
      s.lastMore = say;
      return { meta: { ...this.meta(s), expect: reading ? 'reading' : 'choice' }, text: say };
    }
    if (/\b(back to|return to|resume)\b/i.test(text) && s.left) {
      const step = s.left;
      s.left = null;
      s.history = [];
      return this.goTo(s, step, 'Back to the lamp check. ');
    }
    if (/\b(guide|walk) me\b/i.test(text)) {
      s.left = null;
      s.history = [];
      return this.goTo(s, 1);
    }
    if (!afterSwitch && inWalk && input.kind === 'reply' && FAKE_STEPS[s.step - 1].expect === 'yesno') {
      if (saidYes(text)) return this.advance(s, 'yes');
      if (saidNo(text)) return this.advance(s, 'no');
      return { meta: this.meta(s), text: `I did not catch a yes or a no. ${FAKE_STEPS[s.step - 1].say}` };
    }

    // A plain question, also in the middle of the walkthrough: answered, and the walkthrough stays where it was.
    const picture = input.image
      ? `A picture of ${Math.max(1, Math.round(input.image.length / 1024))} kilobytes came with your question.`
      : 'No picture came with your question.';
    const asked = `You asked: ${text.slice(0, 80).trim()}`;
    const short = `This is the fake brain. ${picture} ${asked}`;
    const long = `${short}${/[.!?]$/.test(asked) ? '' : '.'}${LONG_FILLER}`;
    s.lastMore = long;
    // "fake slow" is the long answer at a quarter of the speed: about nine seconds, long enough to interrupt.
    return { meta: this.meta(s), text: slow || input.detail === 'long' ? long : short };
  }
}
