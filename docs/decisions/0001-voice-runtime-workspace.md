# 0001: The voice agent runs from its own workspace, not the repo root

**Date:** 2026-11-30 · **Status:** accepted

## Context

The app runs `claude -p` with `projectDir` as its working directory, so that folder's `CLAUDE.md` and `.claude/settings.json` become the voice agent's prompt and permissions. Until now `projectDir` was the repo root (`~/Projects/jarvis`). That meant:

- The root `CLAUDE.md` had to be the **spoken-answer persona**, so every coding agent that opened the repo was told to answer in under 30 words, push notch cards and use `jarvis-do`.
- There was nowhere to put coding rules that Claude Code would load without the voice agent loading them too. Claude Code reads `CLAUDE.md` in the working directory **and in every parent folder**, so a `runtime/` subfolder of the repo would still inherit a root coding guide.
- Coding agents also inherited the voice agent's permissions.

## Decision

- The voice files live in `runtime/` in the repo: `CLAUDE.md`, `.claude/settings.json`, `voice-settings.json` and `jarvis-mcp.json`.
- The app's `projectDir` is `~/.jarvis/workspace`, a real folder **outside the repo**, holding symlinks to those files (plus `bin`, `lib` and `launchd`). Edits in `runtime/` are live on the next turn. No `CLAUDE.md` exists above it (`~/.jarvis`, `~`).
- The repo root's `CLAUDE.md` and `AGENTS.md` are for coding agents. `.claude/settings.json` at the root is the coders' permissions and hooks.
- Packaged installs are unchanged in shape: `packaging/build.sh` copies `runtime/*` flat into the bundled workspace, and `install.sh` copies it to `~/Library/Application Support/…/workspace`. `install.sh --dev` now builds the symlinked `~/.jarvis/workspace` instead of pointing at the checkout.

## Consequences

- Claude Code treats `~/.jarvis/workspace` as a new folder. Its allow list is ignored until the user runs `claude` there once and accepts the trust dialog. Agents can't do that for the user.
- `bin/jarvis-radar` finds `voice-settings.json` in the workspace first, then in `runtime/`.
- **Never set `projectDir` back to the repo root**, or the voice agent will load the coding guide.
