# Architecture

What runs where, how one voice turn flows, and where state lives. For what each feature does for the user, see `README.md`. For how things look and move, see `DESIGN.md`.

## The pieces

```
 ┌──────────────── ClaudeVoice.app (Swift, claude-voice/) ────────────────┐
 │ AudioCore → Listener / Dictation (Parakeet, whisper fallback)          │
 │ Router: instant · on-device (LocalBrain) · Haiku · Sonnet              │
 │ ClaudeRunner ── claude -p (stream-json, prewarmed) ──┐                 │
 │ NotchHUD / Island · Cards · Widgets · Stage · Muse · Teleprompter      │
 │ Speaker (Kokoro via jarvis-tts) · AppHands · PermissionCenter          │
 └───────────────▲───────────────────────────────────────┼────────────────┘
                 │ files + distributed notifications     │ cwd = ~/.jarvis/workspace
                 │                                       ▼   (symlinks → runtime/)
 ┌───────────────┴───────────┐        ┌────────────────────────────────────────┐
 │ ~/.jarvis/ (state)        │◀──────▶│ Voice agent (Claude Code, headless)    │
 │ memory/ cards.json state/ │        │ runtime/CLAUDE.md + .claude/settings   │
 │ debrief/ knowledge/ logs  │        │ tools: jarvis-* CLIs, M365, Atlassian, │
 └───────────────▲───────────┘        │ Peekaboo (jarvis-hands), screenpipe    │
                 │                    └────────────────────────────────────────┘
 ┌───────────────┴──────────────────────────────────────────────────────────────┐
 │ bin/jarvis-* (Python 3.9, lib/jarvis_common.py) · LaunchAgents (launchd/):   │
 │ preflight (every 60 s) · dream (nightly memory) · screenpipe (screen memory) │
 └──────────────────────────────────────────────────────────────────────────────┘
```

| Piece | Source | Notes |
|---|---|---|
| Notch app | `claude-voice/macapp/Sources/ClaudeVoice/` | Menu-bar app, its own repo (fork of `bernabranco/claude-voice`, branch `jarvis-notch`). File map in `claude-voice/AGENTS.md`. |
| CLIs | `bin/` | Symlinked into `~/.local/bin`. The voice agent calls them by name. Each prints concise, speakable output. |
| Shared Python | `lib/jarvis_common.py` | Symlinked to `~/.local/share/jarvis/`. Logging, audit, atomic JSON, locks, settings, `run_claude`, embeddings. |
| Voice workspace | `runtime/` | Linked from `~/.jarvis/workspace`, which is the app's `projectDir`. See `runtime/README.md`. |
| Background jobs | `launchd/` | Copies of the installed plists. Edit the installed ones in `~/Library/LaunchAgents`, then copy them back. |
| Design system | `DESIGN.md` → `bin/jarvis-design-tokens` → `Theme.swift` | Tokens are generated. The lint (`bin/jarvis-design-lint`) holds the line. |
| Screen saver | `saver/` | Jarvis Glow (`saver/build.sh`). |
| Packaging | `packaging/` | `build.sh --all` builds `dist/Jarvis.app`, a `.pkg` and a `.dmg`. `install.sh --dev <checkout>` links a dev machine to a checkout. |
| Evals | `claude-voice/macapp/eval/` | KB, news, Muse, router and calibration sets. |
| Plans and logs | `plans/` | Versioned plans (`v4`…`v7`) with append-only logs. |

## One voice turn

1. **Capture.** `AudioCore` is the one audio engine. Push-to-talk (Right ⌥) or "Hey Jarvis" starts `Listener`. Speech-to-text runs on the Mac.
2. **Route.** `Router` picks the cheapest lane that can answer: instant (local rules or saved shortcuts), on-device (`LocalBrain`), Haiku or Sonnet. The `modelRouter` setting can force Sonnet.
3. **Prompt.** The app builds the system prompt from the voice prompt, the persona line, the team and product brief, and memory (`Memory.context()`). Each question starts with an **[Ambient context]** block (time, meetings, notch contents, drafts).
4. **Run.** `ClaudeRunner` keeps a warm `claude -p --input-format stream-json` process in `~/.jarvis/workspace`, with `--settings voice-settings.json` and `--mcp-config jarvis-mcp.json`, and auto permission mode when `autonomous` is on. Claude Code loads `runtime/CLAUDE.md` and `runtime/.claude/settings.json` through the symlinks.
5. **Act.** Claude calls the `jarvis-*` CLIs (`jarvis-do`, `jarvis-act`, `jarvis-card`, `jarvis-kb`, `jarvis-recall`…), the connectors, or Peekaboo. Anything outward-facing becomes a draft for the user to approve.
6. **Answer.** Speech streams to `Speaker` (Kokoro). A trailing ` ```widget ` or ` ```stage ` block is drawn in the notch and never spoken. `Trace` logs time and tokens per turn to `~/.jarvis/jarvis.log`.

The latency targets for each step are in `ROADMAP-v2.md` §2.

## State (`~/.jarvis/`, never committed)

| Path | Written by | What |
|---|---|---|
| `memory/MEMORY.md`, daily logs | `Memory.swift`, `jarvis-do remember`, `jarvis-dream` | What Jarvis remembers. It's loaded into every prompt, so it's gated (see `docs/SAFETY.md`). |
| `knowledge/` | `jarvis-learn` only | Team, product, projects, glossary, competitors. |
| `cards.json` | `jarvis-card` | Notch cards. |
| `debrief/` | `jarvis-debrief` | Meeting debriefs and drafts awaiting approval. |
| `state/` | radar, preflight, agents | `radar.json`, `meeting.json`, `agents.json`, `live.json`. |
| `actions.log` | `jarvis_common.audit` | An append-only record of every action taken for the user. |
| `jarvis.log` | app and CLIs | Activity and per-turn trace. |
| `help-kb/`, `kb-*.json`, `embed/` | `jarvis-kb` | Help-doc index and dense vectors. |
| `workspace/` | installer | The voice agent's cwd (symlinks into `runtime/`). |
| `work/` | `run_claude` | The cwd for Jarvis's own background `claude -p` runs (dream, radar…). |

Settings live in the app's `UserDefaults` (`dev.bernardo.claudevoice`). `JarvisSettings.swift` is the registry, and `jarvis-config` reads and writes it, then tells the app with the `com.jarvis.config.changed` distributed notification.

## Processes talking to each other

- **Files plus notifications**, not sockets, in most places. Writers use atomic replace (`write_json`) and `file_lock` for read-modify-write. The app watches files or listens for distributed notifications. It doesn't poll.
- **Claude Code hooks** (`jarvis-agent hook`) report the user's other coding agents into `state/agents.json` for the notch's agent cards. The hook has a hard time budget: it writes state first and enriches later.
- **Headless `claude` runs** from the CLIs go through `jarvis_common.run_claude`, with an explicit tool allow-list and cwd `~/.jarvis/work`.

## External pieces

whisper.cpp and Parakeet (FluidAudio) for speech-to-text, Kokoro-82M for the voice, Peekaboo for screen and app control (MCP `jarvis-hands`), screenpipe for screen memory, Meetily for meeting transcripts (read-only SQLite through `jarvis-meetily`), and Jev for fast browsing (`jarvis-web`). Versions and licences are listed in `README.md` → What's installed. New dependencies need a licence check, recorded in a comment where they're declared.
