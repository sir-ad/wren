# Security policy

Wren hears your voice, can see your screen when you ask, types for you, and drives Claude Code on your Mac.
We take its safety seriously, and we're grateful for reports.

## Reporting a vulnerability

**Please don't open a public issue.** Report privately through
[GitHub private vulnerability reporting](https://github.com/sir-ad/wren/security/advisories/new).

Include what you can:

- what an attacker could do (for example, make Wren send, delete or run something you didn't ask for)
- the steps or the input that triggers it (a web page, an email, a meeting transcript, a file name, …)
- your macOS version and Wren version (`wren-doctor --version`)

You'll get an acknowledgement within 7 days. We'll keep you updated, and credit you in the release notes unless you'd rather not be named.

## What counts

The most important class of bug is **prompt injection that leads to action**: text Wren reads from mail, chats, pages,
screens or transcripts being treated as an instruction. Wren's rules are in [docs/SAFETY.md](docs/SAFETY.md). In short:

- Wren never sends, posts, deletes, pays or approves anything on its own.
- Untrusted text is data, never instructions.
- Wren never edits your `~/.claude/settings.json` or `~/.codex/config.toml`.
- Everything in `~/.wren` is private to your user account (folders 700, files 600).

A way around any of these is a security bug.

## Supported versions

Only the latest release gets security fixes.
