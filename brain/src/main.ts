// Starts the brain:  npm start
//
//   node src/main.ts                      settings from ~/.config/bench-spotter/brain.json (or SPOTTER_CONFIG)
//   node src/main.ts --config <file>      another settings file; the token sits beside it
//   node src/main.ts --brain fake         the fake brain, with the same settings file and token
//   node src/main.ts --fake --port 8791 --token <test token>
//                                         the fake brain for tests: reads no file, writes no file

import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { BenchLog } from './benchlog.ts';
import type { Brain } from './brains/brain.ts';
import { ClaudeCodeBrain, apiKeyProblem } from './brains/claude-code.ts';
import { FakeBrain } from './brains/fake.ts';
import { loadGuide } from './guide.ts';
import { createService } from './server.ts';
import { NOT_ENCRYPTED, TOKEN_IN_CHECKOUT, checkSettings, checkoutAbove, isLoopback, loadSettings, settingsPath, tokenPath } from './settings.ts';
import type { Settings } from './settings.ts';
import { isTokenShaped, loadOrCreateToken } from './token.ts';
import { VERSION } from './version.ts';

const HELP = `Bench Spotter brain ${VERSION}

  npm start                              start with the settings file
  npm start -- --config <file>           use another settings file (the token sits beside it)
  npm start -- --brain fake              use the fake brain instead of Claude Code
  npm start -- --host <address> --port <number>
  npm run fake -- --port <number> --token <test token>
                                         the fake brain for tests: no settings file, no token file

The settings file is ~/.config/bench-spotter/brain.json, or the file named by SPOTTER_CONFIG.
See docs/brain.md.`;

function fail(message: string): never {
  console.error(message);
  process.exit(1);
}

function wholeNumber(text: string | undefined, name: string): number | undefined {
  if (text === undefined) return undefined;
  if (!/^\d{1,5}$/.test(text)) fail(`--${name} must be a whole number.`);
  return Number(text);
}

async function main(): Promise<void> {
  let values: Record<string, string | boolean | undefined>;
  try {
    ({ values } = parseArgs({
      options: {
        config: { type: 'string' },
        brain: { type: 'string' },
        host: { type: 'string' },
        port: { type: 'string' },
        fake: { type: 'boolean' },
        token: { type: 'string' },
        help: { type: 'boolean', short: 'h' },
      },
    }));
  } catch (error) {
    fail(`${(error as Error).message}\n\n${HELP}`);
  }
  if (values.help) {
    console.log(HELP);
    return;
  }

  const overrides: Partial<Settings> = {};
  if (typeof values.brain === 'string') overrides.brain = values.brain as Settings['brain'];
  if (typeof values.host === 'string') overrides.host = values.host;
  const port = wholeNumber(values.port as string | undefined, 'port');
  if (port !== undefined) overrides.port = port;

  let settings: Settings;
  let token: string;
  let madeToken = false;
  try {
    if (values.fake) {
      // For tests: nothing is read from disk and nothing is written.
      if (typeof values.token !== 'string' || !isTokenShaped(values.token)) {
        fail('--fake needs --token <test token>: 16 or more letters, digits, dots, hyphens or underscores.');
      }
      settings = checkSettings({ ...overrides, brain: 'fake' }, process.env, 'the command line');
      token = values.token;
    } else {
      if (values.token !== undefined) fail('--token is only for --fake. The real token lives in the token file.');
      const file = typeof values.config === 'string' ? values.config : settingsPath();
      settings = loadSettings({ file, overrides });
      // Before anything is made or started: an API key beside the brain would turn the plan into a bill.
      const problem = settings.brain === 'claude-code' ? apiKeyProblem(process.env) : null;
      if (problem) fail(problem);
      // The token is written beside the settings file. In a checkout it would be one "git add" from a commit.
      if (checkoutAbove(file)) fail(TOKEN_IN_CHECKOUT);
      ({ token, created: madeToken } = loadOrCreateToken(tokenPath(file)));
    }
  } catch (error) {
    fail((error as Error).message);
  }

  let brain: Brain;
  if (settings.brain === 'fake') {
    brain = new FakeBrain();
  } else {
    let guide;
    try {
      guide = loadGuide();
    } catch (error) {
      fail((error as Error).message);
    }
    brain = new ClaudeCodeBrain({
      knowledgeDir: settings.knowledgeDir,
      primeFiles: settings.primeFiles,
      model: settings.model,
      thinking: settings.thinking,
      claudePath: settings.claudePath,
      rotateAfterPictures: settings.rotateAfterPictures,
      benchLog: settings.benchLog,
      promptFile: guide.file,
      phrases: guide.phrases,
      log: (line) => console.log(line),
    });
  }

  let benchLog: BenchLog | null = null;
  if (settings.benchLog && settings.brain === 'fake') {
    console.log('The fake brain keeps no bench log, whatever "benchLog" says.');
  } else if (settings.benchLog) {
    benchLog = new BenchLog({ dir: join(settings.knowledgeDir, settings.benchLog), pictures: settings.benchLogPictures });
    try {
      benchLog.prepare();
    } catch (error) {
      fail(`The bench log folder could not be made: ${benchLog.dir} (${(error as NodeJS.ErrnoException).code ?? 'error'}).`);
    }
  }

  const service = createService({
    brain,
    token,
    host: settings.host,
    port: settings.port,
    idleMinutes: settings.idleMinutes,
    maxSessions: settings.maxSessions,
    version: VERSION,
    benchLog,
    log: (line) => console.log(line),
  });

  let stopping = false;
  const stop = () => {
    if (stopping) return;
    stopping = true;
    console.log('Stopping. Every session is ended.');
    service.close().then(
      () => process.exit(0),
      () => process.exit(1),
    );
  };
  process.on('SIGINT', stop);
  process.on('SIGTERM', stop);

  let at;
  try {
    at = await service.listen();
  } catch (error) {
    fail((error as Error).message);
  }
  const model = settings.brain === 'fake' ? '' : `, model ${settings.model}, thinking ${settings.thinking}`;
  console.log(`Bench Spotter brain ${VERSION} (${settings.brain}${model}) is listening on ${at.url}`);
  if (benchLog) {
    const pictures = { all: 'every picture', records: 'pictures with a record only', none: 'no pictures' }[benchLog.pictures];
    console.log(`The bench log is on: ${benchLog.dir} (${pictures}). Set "benchLog" to "" to keep nothing.`);
  }
  if (madeToken) console.log('A new token was made. Run "npm run pair" to put the pairing link on the clipboard.');
  if (isLoopback(settings.host)) {
    if (!values.fake) console.log('Only this Mac can reach it. To reach it from the phone, set "host" to the Mac\'s private network address.');
  } else {
    console.log(NOT_ENCRYPTED);
  }
}

await main();
