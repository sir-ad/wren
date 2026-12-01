# runtime/: the voice agent's workspace

These files are what Claude runs with when the user talks to Wren. They're **product**, not instructions for coding agents.

| File | Role |
|---|---|
| `CLAUDE.md` | The spoken-answer prompt: how to answer, where to look, what Wren may do. It's loaded on every voice turn. |
| `.claude/settings.json` | The voice agent's allow and deny lists, and extra directories. |
| `voice-settings.json` | Passed with `--settings`: turns off plugins and hooks and denies unused connectors. `wren-radar` uses it too. |
| `wren-mcp.json` | Passed with `--mcp-config`: Wren's own Peekaboo (`wren-hands`). |

The app runs from `~/.wren/workspace`, which symlinks to these files, so edits apply on the next turn. It isn't the repo root because Claude Code loads every parent folder's `CLAUDE.md`, and the voice agent must only see its own.

Before you edit anything here:
- Read `docs/SAFETY.md`. These files decide what Wren may do on the user's Mac.
- Keep `CLAUDE.md` short. It rides in every turn's context, which costs latency and tokens.
- Test from the workspace: run a real turn from `~/.wren/workspace` and ask something that exercises the rule you changed.
- Rebuild a workspace on a new machine with `packaging/install.sh --dev ~/Projects/wren`.
