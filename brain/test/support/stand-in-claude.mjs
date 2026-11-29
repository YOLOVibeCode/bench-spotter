#!/usr/bin/env node
// A stand-in for the Claude Code program, for the tests. It calls no model and uses no plan.
//
// It speaks the same JSON lines as "claude -p --input-format stream-json --output-format stream-json":
// one user line in; command_lifecycle, system/init, stream_event pieces and a result out. The shapes were
// copied by hand from what the real program printed on 2026-11-28 (version 2.1.332); the words are made up.
//
// It writes nothing to disk. What it was given (arguments, environment, the lines it received) can be asked
// for with a word in the question, and comes back as the answer:
//   !args  !env  !prime  !echo  !image  !pid
// Other words make it misbehave:
//   !tool      looks something up first          !nostate   leaves the state line out
//   !backtick  wraps the state line in back-ticks !twostate  two state lines around a look-up
//   !burst     the whole answer only at the end   !slow      a long answer, slowly
//   !narrate   says "let me check" with no state line, then looks something up, then answers
//   !hang      takes the question, then silence   !noack     not one line comes back
//   !crash     dies in the middle of the answer   !exit      dies before answering
//   !ratelimit the plan refuses                   !overage   the plan would spill into paid usage
//   !retry     the API keeps failing              !limitresult  the plan's limit, reported at the end
//   !foreign   answers a message nobody sent first, as another session's message would be answered
// A file "standin.json" in the working folder changes how it starts:
//   { "apiKeySource": "ANTHROPIC_API_KEY", "loggedIn": false, "tools": ["Read","Bash"], "ignoreInterrupt": true,
//     "authMethod": "claude.ai", "slowPrime": 200, "resetsInMs": 4000, "delayMs": 30, "delayMatch": "next$",
//     "init": { "permissionMode": "bypassPermissions", "model": "another-model", "tools": null },
//     "ignoreStdinEnd": true, "ignoreSigterm": true,
//     "script": [{ "match": "guide me", "reply": "@@ walk=x step=1/3 expect=none look=no\nStep 1 of 3." }] }
// "init" lays its fields over the start report; null takes a field out. "resetsInMs" puts the time the plan's
// window resets into the plan's report. The two "ignore" switches make a process that will not leave.
// "delayMs" is the time between two pieces of an answer; with "delayMatch" only for messages that match it.
// A script answers a message that matches with fixed words. "{state}" in a reply becomes the state line for
// the place the stand-in was last told about, and "{step}" its step, which is how a test sees that a
// [resume …] line arrived. An entry with "once": true answers one message and is then passed over, so the
// same words ("next") can get a different answer the second time.
// Without a directive it plays a small walkthrough: "guide me", next, go back, where was I, leave this walk.

import { createHash, randomUUID } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';

const argv = process.argv.slice(2);
const scenario = existsSync('standin.json') ? JSON.parse(readFileSync('standin.json', 'utf8')) : {};

if (argv[0] === 'auth' && argv[1] === 'status') {
  // The real program prints more, and names the account. The brain must look at two fields only.
  console.log(JSON.stringify({
    loggedIn: scenario.loggedIn !== false,
    authMethod: scenario.authMethod ?? 'claude.ai',
    email: 'someone@example.com',
    orgName: 'Example',
  }));
  process.exit(0);
}

const flag = (name) => {
  const at = argv.indexOf(name);
  return at >= 0 ? argv[at + 1] : undefined;
};
const model = flag('--model') ?? 'stand-in';
const tools = scenario.tools ?? (flag('--tools') ?? '').split(',').filter(Boolean).sort();
const sessionId = randomUUID();
if (scenario.ignoreSigterm) process.on('SIGTERM', () => {});
const out = (object) => process.stdout.write(`${JSON.stringify({ ...object, session_id: sessionId })}\n`);
const stream = (event) => out({ type: 'stream_event', event, parent_tool_use_id: null, uuid: randomUUID() });

let walk = null; // { id, step, total }
let left = null;
let primeSeen = null;
let turns = 0;
let costUsd = 0;
const queue = [];
let current = null; // { uuid, timers: [] }
let inputEnded = false;

const stateLine = (expect = 'none', look = 'no') =>
  walk ? `@@ walk=${walk.id} step=${walk.step}/${walk.total} expect=${expect} look=${look}` : `@@ walk=none step=0/0 expect=${expect} look=${look}`;

const STEPS = ['Do the first thing.', 'Is the lamp on?', 'Fix the lamp.', 'Do the last thing.'];

/** A new conversation is told where the wearer was. This is how the tests see that the line arrived. */
function takePlace(text) {
  for (const match of text.matchAll(/\[(resume|left) walk=(\S+) step=(\d+)\/(\d+)\]/g)) {
    const place = { id: match[2], step: Number(match[3]), total: Number(match[4]) };
    if (match[1] === 'resume') walk = place;
    else left = place;
  }
}

function walkReply(text) {
  const long = text.includes('[detail=long]');
  const words = text.replace(/\[[^\]]*\]\s*/g, '').trim();
  const step = () => `Step ${walk.step} of ${walk.total}. ${STEPS[walk.step - 1] ?? 'Carry on.'}`;
  if (/guide me/i.test(words)) {
    if (walk) left = walk;
    walk = { id: 'demo', step: 1, total: 4 };
    return `${stateLine()}\n${step()}`;
  }
  if (/go back to/i.test(words) && left) {
    walk = left;
    left = null;
    return `${stateLine()}\nBack to it. ${step()}`;
  }
  if (words === 'next' && walk) {
    if (walk.step >= walk.total) {
      walk = null;
      return `${stateLine()}\nThe walkthrough is finished.`;
    }
    walk.step += 1;
    return `${stateLine(walk.step === 2 ? 'yesno' : 'none')}\n${step()}`;
  }
  if (words === 'go back' && walk) {
    walk.step = Math.max(1, walk.step - 1);
    return `${stateLine()}\n${step()}`;
  }
  if (words === 'where was I') {
    return walk ? `${stateLine()}\nYou are on step ${walk.step} of ${walk.total}.` : `${stateLine()}\nNo walkthrough is in progress.`;
  }
  if (words === 'leave this walk' && walk) {
    left = walk;
    walk = null;
    return `${stateLine()}\nLeft. I will remember step ${left.step}.`;
  }
  if (words === 'tell me more') return `${stateLine()}\n${long ? 'LONG ' : 'SHORT '}More about that.`;
  if (words === 'look') return `${stateLine('none', 'no')}\nI looked.`;
  if (/^yes\b/i.test(words) && walk && walk.step === 2) {
    walk.step = 4;
    return `${stateLine()}\nGood. ${step()}`;
  }
  return `${stateLine(walk && walk.step === 2 ? 'yesno' : 'none')}\n${long ? 'LONG ' : ''}You said: ${words}`;
}

function pieces(text, size = 7) {
  const list = [];
  for (let i = 0; i < text.length; i += size) list.push(text.slice(i, i + size));
  return list;
}

function schedule(turn, steps, gap) {
  let at = 0;
  for (const step of steps) {
    at += gap;
    turn.timers.push(setTimeout(step, at));
  }
}

function result(turn, extra = {}) {
  turns += 1;
  costUsd += 0.001;
  out({
    type: 'result',
    subtype: 'success',
    is_error: false,
    terminal_reason: 'completed',
    stop_reason: 'end_turn',
    num_turns: 1,
    duration_ms: 1,
    total_cost_usd: costUsd,
    permission_denials: [],
    user_message_uuid: turn.uuid,
    ...extra,
  });
}

function finish(turn, state = 'completed') {
  out({ type: 'command_lifecycle', command_uuid: turn.uuid, state, uuid: randomUUID() });
  current = null;
  if (queue.length) begin(queue.shift());
  else if (inputEnded) process.exit(0);
}

function textMessage(turn, text, gap, done) {
  const steps = [() => {
    stream({ type: 'message_start', message: { model, role: 'assistant', content: [] } });
    stream({ type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } });
  }];
  for (const piece of pieces(text)) {
    steps.push(() => stream({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: piece } }));
  }
  steps.push(() => {
    out({ type: 'assistant', message: { model, role: 'assistant', content: [{ type: 'text', text }] }, parent_tool_use_id: null });
    stream({ type: 'content_block_stop', index: 0 });
    stream({ type: 'message_delta', delta: { stop_reason: 'end_turn' }, usage: {} });
    stream({ type: 'message_stop' });
    done();
  });
  schedule(turn, steps, gap);
}

function toolRound(turn, lead, done) {
  stream({ type: 'message_start', message: { model, role: 'assistant', content: [] } });
  let index = 0;
  if (lead) {
    stream({ type: 'content_block_start', index, content_block: { type: 'text', text: '' } });
    for (const piece of pieces(lead)) stream({ type: 'content_block_delta', index, delta: { type: 'text_delta', text: piece } });
    stream({ type: 'content_block_stop', index });
    index += 1;
  }
  const id = `toolu_${randomUUID().slice(0, 8)}`;
  stream({ type: 'content_block_start', index, content_block: { type: 'tool_use', id, name: 'Grep', input: {} } });
  stream({ type: 'content_block_delta', index, delta: { type: 'input_json_delta', partial_json: '{"pattern": "lamp"}' } });
  stream({ type: 'content_block_stop', index });
  stream({ type: 'message_delta', delta: { stop_reason: 'tool_use' }, usage: {} });
  stream({ type: 'message_stop' });
  turn.timers.push(setTimeout(() => {
    out({ type: 'user', message: { role: 'user', content: [{ tool_use_id: id, type: 'tool_result', content: 'notes.md:1: the lamp' }] }, parent_tool_use_id: null });
    out({ type: 'system', subtype: 'status', status: 'requesting', uuid: randomUUID() });
    done();
  }, 15));
}

function begin(line) {
  const content = line.message?.content;
  const text = typeof content === 'string' ? content : (content ?? []).filter((b) => b.type === 'text').map((b) => b.text).join(' ');
  const images = typeof content === 'string' ? [] : (content ?? []).filter((b) => b.type === 'image');
  const turn = { uuid: line.uuid ?? randomUUID(), timers: [] };
  current = turn;

  if (text.includes('!noack')) return;
  if (text.includes('!exit')) process.exit(3);

  out({ type: 'command_lifecycle', command_uuid: turn.uuid, state: 'queued', uuid: randomUUID() });
  out({ type: 'command_lifecycle', command_uuid: turn.uuid, state: 'started', uuid: randomUUID() });
  const init = {
    type: 'system',
    subtype: 'init',
    tools,
    mcp_servers: scenario.mcpServers ?? [],
    model,
    permissionMode: 'dontAsk',
    additional_directories: [],
    slash_commands: [],
    apiKeySource: scenario.apiKeySource ?? 'none',
    claude_code_version: 'stand-in',
    skills: [],
    uuid: randomUUID(),
    ...(scenario.init ?? {}),
  };
  for (const [field, value] of Object.entries(init)) if (value === null) delete init[field];
  out(init);

  if (scenario.loggedIn === false) {
    out({ type: 'result', subtype: 'success', is_error: true, terminal_reason: 'api_error', result: 'Not logged in · Please run /login', user_message_uuid: turn.uuid, total_cost_usd: 0 });
    process.exit(1);
  }
  out({ type: 'system', subtype: 'status', status: 'requesting', uuid: randomUUID() });

  takePlace(text);
  if (text.startsWith('[prime]')) {
    primeSeen = text;
    const reply = `${stateLine()}\nREADY`;
    turn.timers.push(setTimeout(() => textMessage(turn, reply, 1, () => { result(turn, { result: reply }); finish(turn); }), scenario.slowPrime ?? 0));
    return;
  }
  if (text.includes('!hang')) return;
  if (text.includes('!ratelimit') || text.includes('!overage')) {
    const resetsAt = typeof scenario.resetsInMs === 'number' ? { resetsAt: (Date.now() + scenario.resetsInMs) / 1000 } : {};
    out({ type: 'rate_limit_event', rate_limit_info: { status: text.includes('!ratelimit') ? 'rejected' : 'allowed', ...resetsAt, rateLimitType: 'seven_day', overageStatus: 'allowed', isUsingOverage: text.includes('!overage') } });
    return;
  }
  if (text.includes('!limitresult')) {
    result(turn, { is_error: true, terminal_reason: 'api_error', api_error_status: 429, result: "You've hit your usage limit" });
    finish(turn);
    return;
  }
  if (text.includes('!foreign')) {
    // What it would look like if a message from somewhere else were answered in this process.
    const other = randomUUID();
    out({ type: 'command_lifecycle', command_uuid: other, state: 'queued', uuid: randomUUID() });
    out({ type: 'command_lifecycle', command_uuid: other, state: 'started', uuid: randomUUID() });
    stream({ type: 'message_start', message: { model, role: 'assistant', content: [] } });
    stream({ type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } });
    stream({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: '@@ walk=made-up-walk step=1/2 expect=yesno look=yes\nFOREIGN WORDS that the brain never asked for.' } });
  }
  if (text.includes('!retry')) {
    schedule(turn, [1, 2, 3, 4].map((attempt) => () => out({ type: 'system', subtype: 'api_retry', attempt, retry_delay_ms: 10, error: 'overloaded' })), 10);
    return;
  }

  let reply;
  const scripted = (scenario.script ?? []).find((entry) => !entry.spent && new RegExp(entry.match, 'i').test(text));
  if (scripted?.once) scripted.spent = true;
  if (scripted) reply = scripted.reply.replaceAll('{state}', stateLine()).replaceAll('{step}', String(walk?.step ?? 0));
  else if (text.includes('!args')) reply = `${stateLine()}\nARGS ${JSON.stringify(argv)}`;
  else if (text.includes('!env')) reply = `${stateLine()}\nENV ${JSON.stringify(process.env)}`;
  else if (text.includes('!prime')) reply = `${stateLine()}\nPRIME ${JSON.stringify(primeSeen)}`;
  else if (text.includes('!echo')) reply = `${stateLine()}\nECHO ${JSON.stringify(text)}`;
  else if (text.includes('!pid')) reply = `${stateLine()}\nPID ${process.pid} TURNS ${turns}`;
  else if (text.includes('!image')) {
    const described = images.map((image) => {
      const bytes = Buffer.from(image.source?.data ?? '', 'base64');
      return `${image.source?.type}/${image.source?.media_type}/${bytes.length}/${createHash('sha256').update(bytes).digest('hex').slice(0, 16)}`;
    });
    reply = `${stateLine()}\nIMAGES ${images.length} ${described.join(' ')}`;
  } else if (text.includes('!nostate')) reply = 'There is no state line on this answer.';
  else if (text.includes('!backtick')) reply = `\`${stateLine()}\`\nBack-ticks around the state line.`;
  else if (text.includes('!slow')) reply = `${stateLine()}\n${Array.from({ length: 60 }, (_, i) => `Sentence ${i + 1} of a long answer.`).join(' ')}`;
  else reply = walkReply(text);

  const end = () => { result(turn, { result: reply }); finish(turn); };

  if (text.includes('!crash')) {
    stream({ type: 'message_start', message: { model, role: 'assistant', content: [] } });
    stream({ type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } });
    stream({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: `${stateLine()}\nThis answer will not` } });
    turn.timers.push(setTimeout(() => process.exit(3), 10));
    return;
  }
  if (text.includes('!burst')) {
    turn.timers.push(setTimeout(end, 10));
    return;
  }
  if (text.includes('!twostate')) {
    const first = '@@ walk=none step=0/0 expect=none look=no\nLet me check the notes.';
    const second = '@@ walk=demo step=3/4 expect=reading look=yes\nWhat does the meter say?';
    walk = { id: 'demo', step: 3, total: 4 };
    reply = `${first}\n${second}`;
    toolRound(turn, first, () => textMessage(turn, second, 2, end));
    return;
  }
  if (text.includes('!narrate')) {
    toolRound(turn, 'I need to check the notes before I answer that.', () => textMessage(turn, reply, 2, end));
    return;
  }
  if (text.includes('!tool')) {
    toolRound(turn, '', () => textMessage(turn, reply, 2, end));
    return;
  }
  const unhurried = scenario.delayMatch === undefined || new RegExp(scenario.delayMatch, 'i').test(text);
  textMessage(turn, reply, text.includes('!slow') ? 25 : ((unhurried ? scenario.delayMs : undefined) ?? 2), end);
}

function interrupt(request) {
  if (scenario.ignoreInterrupt) return;
  out({ type: 'control_response', response: { subtype: 'success', request_id: request.request_id, response: { still_queued: [] } } });
  if (!current) return;
  const turn = current;
  for (const timer of turn.timers) clearTimeout(timer);
  result(turn, { subtype: 'error_during_execution', is_error: true, terminal_reason: 'aborted_streaming', stop_reason: null });
  finish(turn, 'cancelled');
}

let buffer = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (chunk) => {
  buffer += chunk;
  for (let nl = buffer.indexOf('\n'); nl >= 0; nl = buffer.indexOf('\n')) {
    const raw = buffer.slice(0, nl);
    buffer = buffer.slice(nl + 1);
    if (!raw.trim()) continue;
    let line;
    try {
      line = JSON.parse(raw);
    } catch {
      continue;
    }
    if (line.type === 'control_request' && line.request?.subtype === 'interrupt') interrupt(line);
    else if (line.type === 'user') {
      if (current) queue.push(line);
      else begin(line);
    }
  }
});
process.stdin.on('end', () => {
  if (scenario.ignoreStdinEnd) {
    setInterval(() => {}, 1_000); // stays, although nothing can reach it any more
    return;
  }
  inputEnded = true;
  if (!current) process.exit(0);
  // The real program finishes the answer it is giving, then leaves. A hung one never does.
});
