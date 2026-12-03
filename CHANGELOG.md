# Changelog

Notable changes to Wren. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions are dates
(`YYYY.MM.DD`), as the installer builds them.

## [Unreleased]

The first open-source release.

### Changed
- A new look across the notch, the welcome and every window: warm ink on black, thin hairlines instead of
  heavy fills, one teal accent, crisper SF Pro text, and a serif voice for the moments that matter (the lowercase
  "wren" wordmark, greetings, clocks and stats). Labels such as "Now" and "Next" are no longer shouted in capitals.
- Quicker voice turns: Parakeet hears plain-English questions in about 0.1 s instead of Whisper's 1–4 s (Whisper still
  handles Hindi, Hinglish, names and anything Parakeet is unsure of; setting `turn.fastSTT`). The Jev lane hint now starts
  before the voice-command check, and recall runs while the hint lands instead of after it.

### Added
- `./install`: one command from a fresh clone to a working Wren (`--dev` for contributors, `--check` to only look).
- `wren-doctor`: checks everything Wren needs and says how to fix what's missing (`--json` for tools).
- A first-launch welcome: setup check, permissions, talk keys and wake word, optional work details, privacy promises,
  then the notch tour. Menu → **Welcome to Wren…** reopens it.
- Optional "Your work" settings (`work.company`, `work.about`, `work.atlassianSite`, `work.jiraProjects`), a Markdown
  knowledge base at `~/.wren/kb`, `~/.wren/competitors.txt` and `~/.wren/screenpipe-block.txt`.
- A brand kit drawn from code (`scripts/brand/render.swift`): the app icon (the app had none), mark, lockups, banner,
  social preview and palette, in `docs/brand/`.
- `wren-jev`: add, check or remove your own Jev key. Jev is now **off until you add a key** (welcome window or
  `wren-jev key`); no key is ever assumed, and the voice agent can't turn it on.
- Open-source project files: license, contributing guide, code of conduct, security policy, third-party notices,
  issue and pull-request templates, and CI with a secret scan.

### Changed
- The project is now **Wren** (previously a personal build called Jarvis, with an app called ClaudeVoice). CLIs are
  `wren-*`, data lives in `~/.wren`, and the bundle id is `io.github.sir-ad.wren`. The installer offers to carry an old
  `~/.jarvis` and its settings over.
- The wake word stays "Hey Jarvis" (the pretrained model); Wren also understands its own name once you're talking.
- The app and the tools live in one repository.

### Removed
- Built-in company-specific behaviour (a fixed Jira site and project keys, competitor list, knowledge-base layout and
  blocked domains). All of it is now optional settings.
