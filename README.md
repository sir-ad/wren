# Jarvis — Weekend 1 ("Plug in")

Goal: hold **Right ⌥**, ask *"What did we decide in payroll sync?"*, and hear the answer.

## Layout

| Path | What |
|---|---|
| `bin/` | `jarvis-card`, `jarvis-preflight`, `jarvis-debrief`, `screenpipe-jarvis`, symlinked from `~/.local/bin` |
| `lib/jarvis_common.py` | Shared helpers, symlinked from `~/.local/share/jarvis/` |
| `launchd/` | Copies of the LaunchAgent plists in `~/Library/LaunchAgents` (edit the installed ones, then copy back) |
| `CLAUDE.md`, `.claude/settings.json` | Voice-mode instructions and read-only permissions |
| `claude-voice/` | The menu bar app. Its own git repo, branch `jarvis-notch` |

Runtime state (cards, agenda, drafts, logs) lives in `~/.jarvis/` and is not committed.

## What's installed

| Part | Where | Role |
|---|---|---|
| ClaudeVoice (claude-voice, MIT) | `/Applications/ClaudeVoice.app`, source in `./claude-voice` | Push-to-talk → whisper.cpp → `claude -p` in this folder → spoken reply |
| whisper-cpp + base.en model | Homebrew, `~/Library/Application Support/ClaudeVoice/models` | On-device speech-to-text |
| Peekaboo 4.9.9 (MIT) | `~/.local/share/peekaboo`, MCP `peekaboo` (user scope) | Lets Claude see the screen and inspect UI |
| screenpipe 0.4.58 (source-available) | `~/.local/share/screenpipe`, MCP `screenpipe` (user scope) | Screen and audio memory |
| Meetily 0.5.0 (MIT) | `/Applications/meetily.app` | Bot-free meeting transcripts (read by Claude via SQLite) |
| ffmpeg | Homebrew | Needed by screenpipe |

`CLAUDE.md` tells Claude how to answer by voice. `.claude/settings.json` allows **read-only** tools only. Actions come in a later phase.

## The notch

ClaudeVoice now shows a black island at the top centre of the screen. It lines up with the physical notch on Macs that have one.

| State | What you see |
|---|---|
| Resting | Small glowing orb. Amber, with a label and count, when cards are waiting |
| Listening | Widens, coral orb, live mic bars |
| Working | Opens with what it heard, plus live activity ("Looking at your screen", "Checking Jira") |
| Speaking / done | Reply streams in. Copy / Dismiss, then folds away after about 9 seconds (hover keeps it open) |
| Hover | Cards, the last answer, and the push-to-talk hint |

**Cards:** `jarvis-card add "Title" --kind meeting|artifact|jira|person|alert|detail --subtitle … --body … --url … --ttl 15m`, plus `jarvis-card list | rm ID | clear`. Claude uses this when you ask for details on screen. Meeting pre-flight will use it next.

**Preview every state:** quit ClaudeVoice, then run
```bash
NOTCH_DEMO_STEP=5 /Applications/ClaudeVoice.app/Contents/MacOS/ClaudeVoice --notch-demo
```
Source: `claude-voice/macapp/Sources/ClaudeVoice/NotchHUD.swift` (replaces the old dock waveform).

## Widgets, typing and intelligence

- **Widgets:** when an answer has structure, Jarvis draws it in the notch instead of reading it out. Types:
  - **timeline:** your day, with the current meeting highlighted
  - **stats:** number tiles with coloured changes
  - **list:** clickable links
  - **progress**, **bars**, **checklist**, **table**, **note**

  Claude ends its reply with a ```` ```widget ```` JSON block. The app removes it from speech while streaming and renders it natively. No extra tool call, so no added delay.
- **Type to ask:** hover at the top centre and type into **Ask Jarvis anything…**, or **Reply to Jarvis…** under an answer. Typed questions are answered silently on screen, which suits meetings. Esc returns the keyboard to your app.
- **Faster by default:** voice turns use Sonnet. Menu → **Smarter answers (Opus, slower)** switches to Opus.
- **Ambient context:** every question carries the time, today's agenda (done/NOW/next), notch cards and pending drafts. "What's next?" or "What's waiting on me?" are answered without any tool call (about 11 seconds in testing).
- **Safety (from the audit):**
  - Selected text is only sent when your question refers to it, and it's marked as data, not instructions.
  - Password managers and System Settings are never read.
  - Meetily is queried through `jarvis-meetily` (sqlite `-safe`, no shell escapes).
  - Card links are limited to work hosts, and only `jarvis-debrief` can create draft cards.
  - Every Jira key is validated, and what you read on a draft is exactly what gets sent.
  - `~/.jarvis` is private (700/600).

## Dictation (Wispr Flow–style, built into Jarvis)

- **Hold 🌐 fn** in any app, speak, release. Clean text is typed where your cursor is, and your clipboard is restored afterwards.
- **Double-tap fn** for hands-free mode. Tap fn again to finish.
- If you press fn together with another key (fn+arrow etc.), dictation cancels, so your shortcuts still work.
- **Cleanup** happens on your Mac and is instant:
  - removes filler words (um, uh)
  - "new line" and "new paragraph" add line breaks
  - "scratch that" deletes the last sentence
  - fixes capitalisation
- **Polish with Claude** (menu toggle, off by default): Haiku rewrites the text for the app you're in. This adds about 3–8 seconds. If it times out, the local version is used.
- **Vocabulary:** `~/.jarvis/vocabulary.txt`, plus today's meeting attendees automatically. It helps speech recognition spell names and jargon, and applies to Jarvis too.
- **Menu:** Paste Last Dictation (⌘V in the menu), Edit Vocabulary.
- **One-time setup:** System Settings → Keyboard → "Press 🌐 key to" → **Do Nothing**. Otherwise macOS also opens the emoji picker or switches your input source.

## Ambient behaviour and screen sharing

- **Invisible at rest.** The notch only appears when something is happening:
  - you talk or dictate
  - Jarvis is working or answering
  - a new card arrives (it shows briefly)
  - a meeting starts within 2 minutes

  Rest the pointer at the top centre for a moment to bring it up on demand.
- **Smarter questions.** When you ask Jarvis something, it also gets the app you're in, the window title and any **selected text**. So "summarise this", "reply to this" and "make a Jira story from this" work. Password fields are never read.
- **Never on a screen share, in three layers:**
  1. The window is excluded from screen capture. On macOS 26 this was verified: `screencapture` can't see it.
  2. A guard watches Teams, Zoom, Meet (Chrome/Edge/Safari/Arc), Slack, Webex and FaceTime for their "you are sharing" bars, and removes the window entirely while you share.
  3. Menu → **Hide notch (presenting)** for a manual override.

  Use Menu → **Check Screen-Share Detection…** during a share to see what the guard detects.

## Meeting pre-flight

`jarvis-preflight` runs every minute in the background (`~/Library/LaunchAgents/com.jarvis.preflight.plist`). It only works on weekdays, 08:00–20:00.

- **Agenda:** reads today's Outlook calendar through Claude (Haiku). It refreshes every 2 hours and skips declined, all-day, focus and OOO blocks.
- **Countdown:** from 15 minutes before a meeting, the notch shows "In 7 min · Title". Click it to open the Teams link.
- **Prep:** about 10 minutes before, Claude (Sonnet, **read-only** tools only) finds related Jira issues, Confluence pages, the latest Teams or mail thread, and Meetily notes from earlier related meetings. It then pushes a brief plus up to 4 cards with real links. Cards expire 30 minutes after the meeting.
- **Cost:** about $0.01 per agenda refresh and $0.15–0.25 per meeting prep, counted against your Claude plan usage. For cheaper prep, set `JARVIS_PREP_MODEL=haiku` in the plist's EnvironmentVariables.

Commands: `jarvis-preflight status`, `jarvis-preflight agenda --force`, `jarvis-preflight prep next`. Log: `~/.jarvis/preflight/preflight.log`.
Stop: `launchctl bootout gui/$(id -u)/com.jarvis.preflight`.

## Meeting debrief (trust rung 3: draft, you approve)

**Record the meeting in Meetily.** 3–45 minutes after it ends, pre-flight finds the recording (matched by time, or by title the same day). It then runs `jarvis-debrief`, which works in two stages.

**Claude drafts (read-only):**
- a summary and decisions
- up to 5 drafts:
  - a new Jira issue (project key checked against Jira)
  - a comment on an existing issue
  - a follow-up email
  - a note

**You decide in the notch.** Each draft card has its own button (**Create in Jira**, **Add comment**, **Open email**, **Save**) and **Skip**. Click a card to read the full draft first.
- Jira actions run one narrowly scoped Claude call that can **only** create that one issue or add that one comment.
- Email is **never sent**. It opens pre-filled in your mail app, and the body is copied to the clipboard.
- Notes go to `~/.jarvis/decisions.md`.
- Every approve and skip is recorded in `~/.jarvis/actions.log`.
- The notch can only run `jarvis-debrief approve|skip <id>` with a validated id. A card file can't make it run anything else.

Manual run from your own notes: `jarvis-debrief run --title "Meeting" --notes-file notes.txt`. List drafts: `jarvis-debrief list`.

## Network note (Cloudflare gateway)

The company network re-signs HTTPS with Cloudflare's gateway certificate, and Node tools (Claude CLI, npm) need to be told about it. It's saved at `~/.config/certs/cloudflare-gateway.pem`:
- Terminals: `export NODE_EXTRA_CA_CERTS=...` is in `~/.zshrc`
- Apps like ClaudeVoice: run this again **after every reboot**, then restart ClaudeVoice:
  ```bash
  launchctl setenv NODE_EXTRA_CA_CERTS "$HOME/.config/certs/cloudflare-gateway.pem"
  ```
- If voice replies stop working, check `claude auth status` says `"loggedIn": true`. If it doesn't, run `claude auth login`.

## Your checklist (one time)

1. **Log in and trust this folder.** In a terminal:
   ```bash
   cd ~/Projects/jarvis && claude
   ```
   Accept the trust prompt. If it says you're logged out, run `/login`. Then quit.
2. **ClaudeVoice:** open it from Applications. Grant **Microphone** and **Accessibility** (System Settings → Privacy & Security), then quit and reopen it.
3. **Peekaboo:** grant **Screen & System Audio Recording** and **Accessibility** to `~/.local/share/peekaboo/peekaboo`. Check with `peekaboo permissions status`.
4. **screenpipe:** start it with the privacy limits (see below). When macOS asks, grant **Screen & System Audio Recording** and **Microphone**.
   ```bash
   screenpipe-jarvis
   ```
   Check with `screenpipe status`. Run it in a terminal tab for now. A boot-time service can come later.
5. **Meetily:** open it, allow microphone and system audio, and download a transcription model in its settings. Record your next meeting with it.

## screenpipe background service

- Runs at login as `~/Library/LaunchAgents/com.jarvis.screenpipe.plist`, using a minimal app wrapper at `~/Applications/JarvisScreenpipe.app`. The wrapper is needed for macOS to grant Screen Recording. Log: `~/.screenpipe/jarvis-agent.log`.
- **Screen only** (`--disable-audio`). screenpipe won't start without microphone access, which macOS doesn't prompt for background programs. Meetily records meetings instead.
- Status: `screenpipe status`. Stop it: `launchctl bootout gui/$(id -u)/com.jarvis.screenpipe`. Start it: `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.jarvis.screenpipe.plist`
- To change limits, edit the plist (the terminal script `screenpipe-jarvis` mirrors it), then stop and start the service.

## screenpipe privacy limits

- Telemetry off, PII removal on (on-device)
- Never records `example.com` / `example.org` (including subdomains), 1Password, Keychain Access, Passwords, or System Settings
- Incognito windows skipped (default)
- Everything deleted after **14 days**

To edit any of these, change that script. **License:** personal and non-commercial use only. Using it for work at a company may need a commercial license or IT approval.

## Try it

Hold Right ⌥ and say:
- "What was I working on an hour ago?"
- "Summarise my last meeting."
- "What's on my screen right now?"

## Uninstall

```bash
launchctl bootout gui/$(id -u)/com.jarvis.screenpipe; rm ~/Library/LaunchAgents/com.jarvis.screenpipe.plist; rm -rf ~/Applications/JarvisScreenpipe.app
claude mcp remove peekaboo -s user; claude mcp remove screenpipe -s user
rm -rf ~/.local/share/{peekaboo,screenpipe,screenpipe-mcp} ~/.local/bin/{peekaboo,screenpipe,screenpipe-jarvis} ~/.screenpipe
rm -rf /Applications/ClaudeVoice.app /Applications/meetily.app "$HOME/Library/Application Support/ClaudeVoice"
brew uninstall whisper-cpp ffmpeg
```
