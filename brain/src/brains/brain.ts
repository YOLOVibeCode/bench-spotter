// One small interface for every brain, so one can replace another.

import type { AskInput, BrainEvent, WalkPlace } from '../protocol.ts';
import type { BrainName } from '../settings.ts';

export interface Health {
  /** True when the brain can answer: Claude Code is signed in with the plan. The fake brain is always ready. */
  signedIn: boolean;
}

export interface Brain {
  readonly name: BrainName;
  readonly model: string;

  /**
   * Starts the conversation for a session and has it read the notes it will need. Resolves when it is ready.
   * Starting a session that is already live does nothing. Rejects with BrainError.
   * `resume` is a place the app remembered, for when the brain itself was restarted.
   */
  start(session: string, resume?: WalkPlace): Promise<void>;

  has(session: string): boolean;

  /**
   * Answers one message. The events end with exactly one `done` or one `error`.
   * `meta` comes before any `text`. One answer at a time per session: the service cancels the old one first.
   */
  ask(session: string, input: AskInput): AsyncGenerator<BrainEvent, void, void>;

  /** Stops the answer that is running for this session, if there is one. Its events end with `done`, interrupted. */
  cancel(session: string): Promise<void>;

  /**
   * Called for a session nobody has called for a while. The brain may close what the session holds open; it
   * keeps what a later message needs to carry on: the walkthrough in progress and the one that was left.
   */
  rest(session: string): Promise<void>;

  /** Ends the conversation. Nothing of it is left. */
  end(session: string): Promise<void>;

  health(): Promise<Health>;

  /** Ends every session. Called when the service stops. */
  shutdown(): Promise<void>;
}

/** A small waiting line between whoever produces events and the generator that hands them on. */
export class EventQueue<T> {
  private items: T[] = [];
  private waiters: Array<(item: T) => void> = [];

  push(item: T): void {
    const waiter = this.waiters.shift();
    if (waiter) waiter(item);
    else this.items.push(item);
  }

  next(): Promise<T> {
    if (this.items.length) return Promise.resolve(this.items.shift() as T);
    return new Promise((resolve) => this.waiters.push(resolve));
  }
}

export function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
