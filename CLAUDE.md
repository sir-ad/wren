# Jarvis: coding guide for Claude Code

This file is for coding agents. The voice agent's prompt is `runtime/CLAUDE.md`. If Claude Code loads that file because you opened something in `runtime/`, it describes how Jarvis talks to the user. It isn't how you should behave.

@AGENTS.md

## Claude Code specifics

- **Plan mode** for anything over 3 files, any UI, or any safety path. Get the plan approved before you edit.
- **Subagents** for sweeps: use Explore to find things across `main.swift`, `NotchHUD.swift` or `bin/`, so file dumps stay out of your context. Do small, known lookups yourself.
- **Hooks** in `.claude/settings.json` lint each file you edit: the design lint for Swift, a Python 3.9 compile for scripts. When a hook reports a problem, fix it in the same change. Don't work around it.
- **Skills** for UI work, when they're installed: `impeccable` (critique, audit, polish) and `design:accessibility-review`. Both check against `DESIGN.md`. Past audits live in `.impeccable/audit/`.
- **Permissions** here are for coding. The voice agent's permissions are in `runtime/.claude/settings.json`. Change those only when the task is about what Jarvis may do, and say so in the log.
- **Memory:** don't save facts that this repo already records (code, plans, logs, `DESIGN.md`).
