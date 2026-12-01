# Coding standards

These are the rules for code in this repo and in `claude-voice/`. When the code around you does something differently, match the code and flag the difference in your log. Don't fix it on the side.

## Everywhere

- **Names say what a thing is for.** Comments explain *why* (a constraint, a measured number, a bug it avoids), not what the next line does. Leave the existing comments alone; they carry history.
- **No dead code, no commented-out code, no `TODO` without an owner and a plan reference.** Delete what you replaced.
- **Fail loud and specific in tools; fail quiet and graceful in the UI.** A CLI prints one line saying what went wrong and exits non-zero. The app logs it and shows the `DESIGN.md` → Error pattern. It never shows a modal or a stack trace.
- **No author paths.** Use `HOME`, `~` or paths relative to the script (`os.path.realpath(__file__)`). Packaging rewrites `/Users/<author>` and fails the build if any are left in the workspace.
- **No secrets** in code, logs, commits, memory or test fixtures. Redact command lines before they're logged or shown (`docs/SAFETY.md`).
- **Every network call and subprocess has a timeout.** A hung helper must not hang a voice turn.
- **Dependencies:** a new one needs a reason, a licence check, an exact version pin and a comment where it's declared (see `Package.swift`). Prefer the stdlib and what's already installed.

## Swift (claude-voice)

- **Target:** macOS 14, Swift tools 5.9, SwiftUI with AppKit where SwiftUI can't do it. Use the macOS 14 API forms, such as two-parameter `onChange(of:)`.
- **Structure:** new behaviour goes in a new file, with one concern per file. Wire it into `main.swift` and `NotchHUD.swift` with as few lines as you can.
- **State:** UI state is `@MainActor`. View bodies are pure: no file reads, no sorting, no `Moment.now`, no mutation. Derive state once, when the input changes (as `NotchModel.island` does), and let views read it.
- **Concurrency:** blocking work goes on the app's work queues. Never block the main thread or the audio thread. Shared mutable statics need a lock or an actor.
- **No polling.** Use event sources: file watchers, `DistributedNotificationCenter`, `NSWorkspace` notifications, IOKit, tracking areas. Use `TimelineView` only while something is actually animating or being listened to.
- **Tokens only.** Sizes, radii, padding, type, opacity, colour and animation come from `IslandMetrics`, `Typo`, `Motion`, `HUDColor`, `HUDInk`, `HUDType`, `HUDSpace` and `HUDRadius`. A value you need that doesn't exist gets added to `DESIGN.md` first, then regenerated. Never inline a hex or a literal font size: the lint fails on both.
- **Accessibility:** every control has an `accessibilityLabel` (icon-only buttons name the action), honours Reduce Motion and Reduce Transparency, and has a hit area of at least 24 pt.
- **Settings:** a new toggle is one entry in `JarvisSettings.swift` (copy a neighbour in the same section). The Settings window, `jarvis-config` and the voice agent all get it from there.
- **Generated code:** don't hand-edit `Theme.swift` or the `BEGIN GENERATED` block in `Memory.swift`. Edit the source (`DESIGN.md`, `lib/sensitive.txt`) and run the generator.
- **Errors:** prefer throwing APIs (`FileHandle.write(contentsOf:)`) to the ObjC-exception ones. Log through the existing per-area `log` functions to `~/.jarvis/jarvis.log`. Never log transcripts, mail or chat text in full.
- **Warnings:** files you touch build with no new warnings.

## Python (bin/, lib/, tests/)

- **Runtime:** `/usr/bin/python3`, which is 3.9. The shebang is `#!/usr/bin/python3 -I` (isolated: no user site-packages and no cwd on `sys.path`). The two exceptions use the TTS venv on purpose (`jarvis-listen`, `jarvis-tts`).
- **3.9 only:** no `match`, no `X | Y` types evaluated at runtime (use `Optional[...]` or `from __future__ import annotations`), no `str.removeprefix` reliance without a check, and no 3.10+ modules.
- **Stdlib only** in `-I` scripts. Reach for `jarvis_common` before you write a helper:
  - `log()` and `audit()`: activity log, and the append-only action record (audit every action taken for the user).
  - `read_json()` and `write_json()`: tolerant read, atomic write (temp file plus `os.replace`).
  - `file_lock(name)`: wrap every read-modify-write of shared state.
  - `setting(key, default)`: read app settings. Don't parse `defaults` yourself.
  - `host_ok(url, suffixes)`: allow-list hosts before you keep or open a link.
  - `run_claude(prompt, model, tools)`: headless Claude with an explicit tool allow-list. Untrusted text means `tools=[]`.
- **CLI shape:** a docstring at the top with usage lines (it doubles as `--help`), subcommands as `cmd_<name>`, `main(argv)` returning an exit code, and output that's short and speakable (the voice agent reads it). Errors go to stderr and exit non-zero.
- **Subprocess:** argument lists, never `shell=True`; always pass `timeout=`; pass `capture_output=True` and read the result.
- **Tests:** `tests/<thread>_<area>_test.py` with `unittest`, a temporary `HOME`, no network and no real `claude` call (see `tests/s1_safety_test.py`).

## Shell

- `set -euo pipefail`, quote every expansion, `[[ ]]` for tests, and functions for anything repeated.
- Must pass `bash -n` (or `zsh -n` for zsh scripts). Installers must be safe to run twice.
- Never `rm -rf` a path built from a variable without checking that it's set and inside where you expect.

## JavaScript (jarvis-web)

- Node from Homebrew, with exact dependency versions pinned in the installer. Handle errors with one clear line and a non-zero exit. Every navigation and wait has a timeout.

## Performance budgets

These are the targets in `DESIGN.md` → Budgets: under 0.5% CPU with the notch closed and no audio, at most one timer wakeup per second at rest, at most two model loads a day, and under 1.2 GB resident with STT warm. The latency targets are in `ROADMAP-v2.md` §2. A change that moves one of these numbers says so in the log, with the before and after measurements.
