# Installing Wren

Wren is one app, `Wren.app`. It contains:

- the notch assistant (push-to-talk, "Hey Jarvis", fn dictation, cards, focus HUD)
- every `wren-*` command-line tool and the shared Python library
- the voice-mode workspace (`runtime/CLAUDE.md`, its `.claude/settings.json`, the Peekaboo MCP config), installed flat into the workspace folder
- the background jobs (meeting pre-flight, optional screenpipe)
- the Wren Glow screen saver
- the "Wren for Work" vision page (menu → **Wren Vision…**, or `wren-vision`)

## Requirements

- macOS 13 or later, Apple Silicon recommended
- [Homebrew](https://brew.sh)
- [Claude Code](https://claude.com/claude-code) CLI, signed in
- Optional: Peekaboo (screen control), Meetily (meeting transcripts), screenpipe (screen memory)

## Install

Pick one:

- **Installer package:** open `Wren-<version>.pkg` and follow the steps.
- **Disk image:** open `Wren-<version>.dmg` and double-click **Install Wren**.
- **Terminal:** run `Wren.app/Contents/Resources/install.sh`.

The installer:

1. copies `Wren.app` to `/Applications` (or `~/Applications`)
2. copies the workspace to `~/Library/Application Support/Wren/workspace`
3. links the tools into `~/.local/bin`
4. installs whisper.cpp, ffmpeg, llama.cpp and uv with Homebrew if they're missing
5. builds the Python voice environment (Kokoro voice, openWakeWord)
6. downloads about 800 MB of models (whisper base.en and large-v3-turbo, Kokoro)
7. installs the screen saver and LaunchAgents, then launches Wren

It's safe to run again. Your data in `~/.wren` is never touched.

Useful flags: `--no-deps`, `--no-models`, `--no-launchd`, `--no-saver`, `--no-open`, `--yes`, and `--dev ~/Projects/wren` to run from a source checkout.

## First run

1. Allow **Microphone** and **Accessibility** when asked.
2. System Settings → Keyboard → "Press 🌐 key to" → **Do Nothing**.
3. Hold **Right ⌥** and ask something.

## Uninstall

```bash
/Applications/Wren.app/Contents/Resources/uninstall.sh
```

Add `--purge` to also delete the models, the voice environment and `~/.wren`.

## Building from source

```bash
packaging/build.sh --all
```

This writes `dist/Wren.app`, `dist/Wren-<version>.pkg` and `dist/Wren-<version>.dmg`. The builds are ad-hoc signed, so Gatekeeper warns on other Macs: right-click → Open the first time, or sign and notarize with a Developer ID.
