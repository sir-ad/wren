# Architecture

What runs where, how one voice turn flows, and where state lives. For what each feature does for the user, see `README.md`. For how things look and move, see `DESIGN.md`.

## The pieces

```
 ┌──────────────── Wren.app (Swift, app/) ────────────────┐
 │ AudioCore → Listener / Dictation (Parakeet, whisper fallback)          │
 │ Router: instant · on-device (LocalBrain) · Haiku · Sonnet              │
 │ ClaudeRunner ── claude -p (stream-json, prewarmed) ──┐                 │
 │ NotchHUD / Island · Cards · Widgets · Stage · Muse · Teleprompter      │
 │ Speaker (Kokoro via wren-tts) · AppHands · PermissionCenter          │
 └───────────────▲───────────────────────────────────────┼────────────────┘
                 │ files + distributed notifications     │ cwd = ~/.wren/workspace
                 │                                       ▼   (symlinks → runtime/)
 ┌───────────────┴───────────┐        ┌────────────────────────────────────────┐
 │ ~/.wren/ (state)        │◀──────▶│ Voice agent (Claude Code, headless)    │
 │ memory/ cards.json state/ │        │ runtime/CLAUDE.md + .claude/settings   │
 │ debrief/ knowledge/ logs  │        │ tools: wren-* CLIs, M365, Atlassian, │
 └───────────────▲───────────┘        │ Peekaboo (wren-hands), screenpipe    │
                 │                    └────────────────────────────────────────┘
 ┌───────────────┴──────────────────────────────────────────────────────────────┐
 │ bin/wren-* (Python 3.9, lib/wren_common.py) · LaunchAgents (launchd/):   │
 │ preflight (every 60 s) · dream (nightly memory) · screenpipe (screen memory) │
 └──────────────────────────────────────────────────────────────────────────────┘
```

| Piece | Source | Notes |
|---|---|---|
| Notch app | `app/macapp/Sources/Wren/` | Menu-bar app, its own repo (fork of `bernabranco/claude-voice`, branch `wren-notch`). File map in `app/AGENTS.md`. |
| CLIs | `bin/` | Symlinked into `~/.local/bin`. The voice agent calls them by name. Each prints concise, speakable output. |
| Shared Python | `lib/wren_common.py` | Symlinked to `~/.local/share/wren/`. Logging, audit, atomic JSON, locks, settings, `run_claude`, embeddings. |
| Voice workspace | `runtime/` | Linked from `~/.wren/workspace`, which is the app's `projectDir`. See `runtime/README.md`. |
| Background jobs | `launchd/` | Copies of the installed plists. Edit the installed ones in `~/Library/LaunchAgents`, then copy them back. |
| Design system | `DESIGN.md` → `bin/wren-design-tokens` → `Theme.swift` | Tokens are generated. The lint (`bin/wren-design-lint`) holds the line. |
| Screen saver | `saver/` | Wren Glow (`saver/build.sh`). |
| Packaging | `packaging/` | `build.sh --all` builds `dist/Wren.app`, a `.pkg` and a `.dmg`. `install.sh --dev <checkout>` links a dev machine to a checkout. |
| Evals | `app/macapp/eval/` | KB, news, Muse, router and calibration sets. |
| Plans and logs | `plans/` | Versioned plans (`v4`…`v7`) with append-only logs. |

## One voice turn

1. **Capture.** `AudioCore` is the one audio engine. Push-to-talk (Right ⌥) or "Hey Jarvis" starts `Listener`. Speech-to-text runs on the Mac.
2. **Route.** `Router` picks the cheapest lane that can answer: instant (local rules or saved shortcuts), on-device (`LocalBrain`), Haiku or Sonnet. The `modelRouter` setting can force Sonnet.
3. **Prompt.** The app builds the system prompt from the voice prompt, the persona line, the team and product brief, and memory (`Memory.context()`). Each question starts with an **[Ambient context]** block (time, meetings, notch contents, drafts).
4. **Run.** `ClaudeRunner` keeps a warm `claude -p --input-format stream-json` process in `~/.wren/workspace`, with `--settings voice-settings.json` and `--mcp-config wren-mcp.json`, and auto permission mode when `autonomous` is on. Claude Code loads `runtime/CLAUDE.md` and `runtime/.claude/settings.json` through the symlinks.
5. **Act.** Claude calls the `wren-*` CLIs (`wren-do`, `wren-act`, `wren-card`, `wren-kb`, `wren-recall`…), the connectors, or Peekaboo. Anything outward-facing becomes a draft for the user to approve.
6. **Answer.** Speech streams to `Speaker` (Kokoro). A trailing ` ```widget ` or ` ```stage ` block is drawn in the notch and never spoken. `Trace` logs time and tokens per turn to `~/.wren/wren.log`.

The latency targets for each step are in `ROADMAP-v2.md` §2.

## State (`~/.wren/`, never committed)

| Path | Written by | What |
|---|---|---|
| `memory/MEMORY.md`, daily logs | `Memory.swift`, `wren-do remember`, `wren-dream` | What Wren remembers. It's loaded into every prompt, so it's gated (see `docs/SAFETY.md`). |
| `knowledge/` | `wren-learn` only | Team, product, projects, glossary, competitors. |
| `cards.json` | `wren-card` | Notch cards. |
| `debrief/` | `wren-debrief` | Meeting debriefs and drafts awaiting approval. |
| `state/` | radar, preflight, agents | `radar.json`, `meeting.json`, `agents.json`, `live.json`. |
| `actions.log` | `wren_common.audit` | An append-only record of every action taken for the user. |
| `wren.log` | app and CLIs | Activity and per-turn trace. |
| `kb/`, `kb-*.json`, `embed/` | `wren-kb` | Your docs folder (or a link to it), its index and dense vectors. |
| `workspace/` | installer | The voice agent's cwd (symlinks into `runtime/`). |
| `work/` | `run_claude` | The cwd for Wren's own background `claude -p` runs (dream, radar…). |

Settings live in the app's `UserDefaults` (`io.github.sir-ad.wren`). `WrenSettings.swift` is the registry, and `wren-config` reads and writes it, then tells the app with the `io.github.sir-ad.wren.config.changed` distributed notification.

## Processes talking to each other

- **Files plus notifications**, not sockets, in most places. Writers use atomic replace (`write_json`) and `file_lock` for read-modify-write. The app watches files or listens for distributed notifications. It doesn't poll.
- **Claude Code hooks** (`wren-agent hook`) report the user's other coding agents into `state/agents.json` for the notch's agent cards. The hook has a hard time budget: it writes state first and enriches later.
- **Headless `claude` runs** from the CLIs go through `wren_common.run_claude`, with an explicit tool allow-list and cwd `~/.wren/work`.

## External pieces

whisper.cpp and Parakeet (FluidAudio) for speech-to-text, Kokoro-82M for the voice, Peekaboo for screen and app control (MCP `wren-hands`), screenpipe for screen memory, Meetily for meeting transcripts (read-only SQLite through `wren-meetily`), and Jev for fast browsing (`wren-web`). Versions and licences are listed in `README.md` → What's installed. New dependencies need a licence check, recorded in a comment where they're declared.
