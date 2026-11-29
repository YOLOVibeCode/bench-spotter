# bench-spotter: notes for coding agents

- `README.md` is the specification. Read it first. Its "State" table says what is built and what is proven.
- The owner asked on 2026-11-28 for the whole app before anything was tried on glasses. So every choice the first
  run on glasses has to settle is a setting, never a constant. When a "Not known yet" question is answered, write
  the answer into the README in place of the question, with the date and how it was tested. Nothing is "proven"
  until the owner has done its "proven when" line wearing the glasses.
- **This repository is public.** Never commit a key, token or password; anything from the knowledge folder; pictures,
  sound or text from a session; a person's name, an address, a computer name, a network address or a home folder
  path. Run `gitleaks` over the folder before every push.
- **Nothing of Meta's is copied in.** No code from the kit's samples, no frameworks, no long quotes of its
  documentation. The kit is referenced by address and exact version in `ios/project.yml`. Test videos and pictures are
  made by this repository's own scripts.
- Private notes for this computer are in `CLAUDE.local.md`, which is git-ignored. Read it if it exists.
- Settings that differ per computer go in git-ignored files (`*.local.*`, `.env*`, `ios/Config/Secrets.xcconfig`) or
  outside the repository (`~/.config/bench-spotter/`).

## Layout and how to test

| Folder | What | Test |
|---|---|---|
| `brain/` | The answering service and the desk client. Node 26, TypeScript run directly, no dependencies. | `cd brain && npm test` |
| `ios/Packages/SpotterCore/` | The app's logic. No hardware, no kit. Builds on the Mac. | `cd ios/Packages/SpotterCore && swift test` |
| `ios/` | The app. `project.yml` is the project; `xcodegen generate` makes the `.xcodeproj`, which is not committed. | `docs/testing.md` |
| `docs/` | Design notes, setup, the first run on glasses, testing. | |

- No test may use the owner's Claude plan. Brain A is tested against the stand-in in `brain/test/`. The one manual
  check that uses the real Claude Code is `npm run check:live`, run by hand, against the made-up folder in `brain/test/kb/`.
- Brain A must stay the owner's own unmodified Claude Code with its own login. Never read, store or forward a login
  token. Never set `ANTHROPIC_API_KEY` for it. A new paid service or a pay-per-use key needs the owner's yes first.
- Meta's kit: read `AGENTS.md` in `meta/meta-wearables-dat-ios` before writing code against it, and test with its
  Mock Device Kit. Its documentation as plain text starts at https://wearables.developer.meta.com/llms.txt and one
  guide is `…/llms.txt?product=all&version=1.1&document=products/dat/sections/guides/<name>` (for example
  `streaming`, `voice-invocations`, `build-integration-ios`). A green test on simulated glasses says nothing about
  frame rate, picture quality, sound or heat on real ones.
- Commits and pull requests carry no AI attribution lines.
- Changes go through a branch and a pull request that names the tests that ran. Merge on the owner's computer by
  pushing `main` forward, not with GitHub's merge button (see `CLAUDE.local.md`).
