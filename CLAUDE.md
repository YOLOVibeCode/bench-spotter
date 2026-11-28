# meta-glasses-guide: notes for coding agents

- `README.md` is the specification. Build in the order of its "Build order". Do not skip milestone 0: its answers
  can change the design.
- When a "Not known yet" question is answered, write the answer into the README in place of the question, with the
  date and how it was tested.
- **This repository is public.** Never commit a key, token or password; anything from the knowledge folder; pictures
  or sound from a session; a person's name, an address, a computer name or a network address. Run `gitleaks` over
  the folder before every push.
- Private notes for this computer are in `CLAUDE.local.md`, which is git-ignored. Read it if it exists.
- Settings that differ per computer go in git-ignored files (`*.local.*`, `.env*`, `Secrets.xcconfig`).
- Meta's kit: read `AGENTS.md` in `meta/meta-wearables-dat-ios` before writing code against it, and test with its
  Mock Device Kit. Its documentation as plain text starts at https://wearables.developer.meta.com/llms.txt and one
  guide is `…/llms.txt?product=all&version=1.1&document=products/dat/sections/guides/<name>` (for example
  `streaming`, `voice-invocations`, `build-integration-ios`).
- Commits and pull requests carry no AI attribution lines.
- After the first commit, changes go through a branch and a pull request that names the tests that ran.
- A new paid service or a pay-per-use key needs the owner's yes first.
