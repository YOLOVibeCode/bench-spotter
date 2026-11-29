// A small client for the brain's four calls. The desk client and the manual check use it.
// It reads the event stream byte by byte: an event ends at a blank line.

import type { Command, Detail, ErrorCode, Kind, Meta, RefusalCode, WalkPlace } from '../protocol.ts';

/** One event from `/ask`, as it came over the wire. */
export type ServerEvent =
  | { event: 'meta'; data: Meta }
  | { event: 'working'; data: Record<string, never> }
  | { event: 'text'; data: { text: string } }
  | { event: 'done'; data: { interrupted: boolean; firstTextMs: number | null; totalMs: number } }
  | { event: 'error'; data: { code: ErrorCode; say: string } };

export interface AskRequest {
  session: string;
  text: string;
  kind: Kind;
  command?: Command;
  /** A JPEG as base64. */
  image?: string;
  detail?: Detail;
  resume?: WalkPlace;
}

/** The brain said no: a status, a code and a sentence to speak. */
export class Refused extends Error {
  status: number;
  code: RefusalCode;
  say: string;

  constructor(status: number, code: RefusalCode, say: string) {
    super(say);
    this.name = 'Refused';
    this.status = status;
    this.code = code;
    this.say = say;
  }
}

/** Cuts a stream of bytes into server-sent events. Comment lines (": ping") are dropped. */
export async function* readEvents(body: AsyncIterable<Uint8Array>): AsyncGenerator<{ event: string; data: string }, void, void> {
  const decoder = new TextDecoder();
  let buffer = '';
  let event = '';
  let data: string[] = [];
  for await (const bytes of body) {
    buffer += decoder.decode(bytes, { stream: true });
    for (;;) {
      const nl = buffer.search(/\r\n|\n|\r(?!$)/);
      if (nl < 0) break;
      const line = buffer.slice(0, nl);
      buffer = buffer.slice(nl + (buffer.startsWith('\r\n', nl) ? 2 : 1));
      if (line === '') {
        if (event || data.length) yield { event: event || 'message', data: data.join('\n') };
        event = '';
        data = [];
      } else if (line.startsWith(':')) {
        // a comment: the brain's keep-alive
      } else {
        const colon = line.indexOf(':');
        const field = colon < 0 ? line : line.slice(0, colon);
        const value = colon < 0 ? '' : line.slice(colon + 1).replace(/^ /, '');
        if (field === 'event') event = value;
        else if (field === 'data') data.push(value);
      }
    }
  }
}

export class BrainClient {
  private url: string;
  private token: string;

  constructor(url: string, token: string) {
    this.url = url.replace(/\/+$/, '');
    this.token = token;
  }

  private async call(method: 'GET' | 'POST', path: string, body?: unknown, signal?: AbortSignal): Promise<Response> {
    const response = await fetch(`${this.url}${path}`, {
      method,
      headers: {
        Authorization: `Bearer ${this.token}`,
        ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
        ...(path === '/ask' ? { Accept: 'text/event-stream' } : {}),
      },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal,
    });
    if (!response.ok) {
      let code: RefusalCode = 'bad_request';
      let say = `The brain answered with status ${response.status}.`;
      try {
        const refusal = (await response.json()) as { code?: RefusalCode; say?: string };
        if (refusal.code) code = refusal.code;
        if (refusal.say) say = refusal.say;
      } catch {
        // not JSON: keep the plain sentence
      }
      throw new Refused(response.status, code, say);
    }
    return response;
  }

  async health(): Promise<{ version: string; brain: string; model: string; signedIn: boolean }> {
    return (await (await this.call('GET', '/health')).json()) as { version: string; brain: string; model: string; signedIn: boolean };
  }

  async start(session: string, resume?: WalkPlace): Promise<{ session: string; brain: string; model: string }> {
    return (await (await this.call('POST', '/start', { session, resume })).json()) as { session: string; brain: string; model: string };
  }

  async end(session: string): Promise<{ session: string; ended: boolean }> {
    return (await (await this.call('POST', '/end', { session })).json()) as { session: string; ended: boolean };
  }

  /** Sends one message and hands back the events as they arrive. Aborting the signal closes the connection. */
  async *ask(request: AskRequest, signal?: AbortSignal): AsyncGenerator<ServerEvent, void, void> {
    const response = await this.call('POST', '/ask', request, signal);
    if (!response.body) return;
    for await (const raw of readEvents(response.body as unknown as AsyncIterable<Uint8Array>)) {
      let data: unknown;
      try {
        data = JSON.parse(raw.data);
      } catch {
        continue;
      }
      yield { event: raw.event, data } as ServerEvent;
    }
  }
}
