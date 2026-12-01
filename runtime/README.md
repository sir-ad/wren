# runtime/: the voice agent's workspace

These files are what Claude runs with when the user talks to Wren. They're **product**, not instructions for coding agents.

| File | Role |
|---|---|
| `CLAUDE.md` | The spoken-answer prompt: how to answer, where to look, what Wren may do. It's loaded on every voice turn. |
| `.claude/settings.json` | The voice agent's allow and deny lists, and extra directories. |
| `voice-settings.json` | Passed with `--settings`: turns off plugins and hooks and denies unused connectors. `wren-radar` uses it too. |
| `wren-mcp.json` | Passed with `--mcp-config`: Wren's own Peekaboo (`wren-hands`). |

The app runs from `~/.wren/workspace`, which symlinks to these files, so edits apply on the next turn. Why it isn't the repo root: `docs/decisions/0001-voice-runtime-workspace.md`.

Before you edit anything here:
- Read `docs/SAFETY.md`. These files decide what Wren may do on the user's Mac.
- Keep `CLAUDE.md` short. It rides in every turn's context, which costs latency and tokens.
- Test from the workspace (`docs/TESTING.md` → "Testing a voice-agent change without speaking").
- Rebuild a workspace on a new machine with `packaging/install.sh --dev ~/Projects/wren`.
