# Wren user guide

Everything Wren does, feature by feature, and how each one works. Start with the [README](../README.md) to install it.

The short version: hold **Right ⌥**, ask *"What did we decide in the planning sync?"*, and hear the answer.

## Layout

| Path | What |
|---|---|
| `bin/` | `wren-card`, `wren-preflight`, `wren-debrief`, `wren-learn`, `wren-sheets`, `wren-tts`, `screenpipe-wren`, symlinked from `~/.local/bin` |
| `lib/wren_common.py` | Shared helpers, symlinked from `~/.local/share/wren/` |
| `launchd/` | Copies of the LaunchAgent plists in `~/Library/LaunchAgents` (edit the installed ones, then copy back) |
| `runtime/` | The voice agent's workspace: `CLAUDE.md` (spoken-answer instructions), `.claude/settings.json` (its permissions), `voice-settings.json`, `wren-mcp.json`. The app runs Claude from `~/.wren/workspace`, which symlinks to these (see `runtime/README.md`) |
| `docs/` | This guide, the architecture, the safety model and the brand kit |
| `app/` | The menu bar and notch app (Swift) |
| `saver/` | Wren Glow lock-screen saver (`build.sh` builds and installs it) |
| `DESIGN.md` | The notch's design system: shape, light, type, character, motion, moments |
| `packaging/` | `build.sh --all` builds `dist/Wren.app` (app + CLIs + workspace + saver), a `.pkg` and a `.dmg`; `install.sh` / `uninstall.sh` ship inside the app. See `packaging/INSTALL.md` |

Runtime state (cards, agenda, drafts, logs) lives in `~/.wren/` and is not committed.

## What's installed

| Part | Where | Role |
|---|---|---|
| Wren (app, MIT) | `/Applications/Wren.app`, source in `./app` | Push-to-talk → whisper.cpp → `claude -p` in `~/.wren/workspace` → spoken reply |
| whisper-cpp + base.en model | Homebrew, `~/Library/Application Support/Wren/models` | On-device speech-to-text |
| Peekaboo 4.9.9 (MIT) | `~/.local/share/peekaboo`, MCP `peekaboo` (user scope) | Lets Claude see the screen and inspect UI |
| screenpipe 0.4.58 (source-available) | `~/.local/share/screenpipe`, MCP `screenpipe` (user scope) | Screen and audio memory |
| Meetily 0.5.0 (MIT) | `/Applications/meetily.app` | Bot-free meeting transcripts (read by Claude via SQLite) |
| ffmpeg | Homebrew | Needed by screenpipe |
| Kokoro-82M (Apache-2.0) via kokoro-onnx | `~/.local/share/wren/{tts-venv,kokoro}` (uv, Python 3.12, int8 model 92 MB) | Natural local voice for spoken replies |

`runtime/CLAUDE.md` tells Claude how to answer by voice; `runtime/.claude/settings.json` sets what it may do.

## Settings: everything in one place

Every Wren setting now has one home. The same 43 settings can be changed from three places, and a change from any of them takes effect at once, with no relaunch.

- **Settings window:** Menu → **Settings…** (⌘,). It replaces the old five-row Preferences.
  - Sidebar sections: General, Voice & Persona, Listening, Dictation & Writing, Meetings, Notch & Visuals, Teleprompter, Intelligence, Files & Data, and **Advanced**.
  - Each section shows the settings you'd change day to day (about 24 in all). Everything else (models, thresholds, engines, Jev, Touch Bar details, teleprompter type, the background agents' models) is on **Advanced**, grouped by section. Search still finds every setting, wherever it lives.
  - Search across all of them. Each changed setting has a reset arrow.
  - **More** → Export, Import, Reset all.
  - Login item and Whisper model downloads moved here. **Files & Data** opens vocabulary, pronunciations, memory, the brief, the logs and `~/.wren`.
  - Hidden from screen shares.
- **By voice:** "turn off the edge glow", "use Opus", "radar on Haiku", "make the follow-up window a minute". Claude runs `wren-config` (see `runtime/CLAUDE.md`).
- **Terminal:** `wren-config` takes `list [section]`, `find <words>`, `get <key>`, `set <key> <value>`, `toggle <key>`, `reset <key>|--all`, `export [file]`, `import <file>`, `open [section]`. Add `--json` for machine-readable output.

**Guards.** Some settings widen what Wren may do or see, so Claude (which runs `wren-config` with no terminal) can't loosen them:

| Guard | Settings | Who can change them |
|---|---|---|
| **Locked** | auto mode, letting other apps control this Mac, Claude project folder, extra Claude flags | Only you, in the window or your own terminal |
| **Off-only** | wake word, name spotter, follow-up listening, writing assist, Muse, meeting intelligence, auto-join, Meetily auto-record, live captions | Anyone can turn them off; only you can turn them on |

- When a guarded setting changes from outside the window, the notch says so.
- Every `wren-config` change or refusal goes to `~/.wren/actions.log`, with `by: terminal|wren`.
- `reset --all` and `import` are terminal-only.

**How it works:**
- Values stay in UserDefaults (`io.github.sir-ad.wren`) under their old keys, so nothing was migrated.
- `WrenSettings.swift` is the registry: title, help, section, type, default and guard for each setting.
- At launch the app writes it to `~/.wren/config-schema.json`, and `wren-config` validates against that file. If it's missing, run `Wren --write-config-schema`.
- The CLI writes with `defaults` and posts `io.github.sir-ad.wren.config.changed`. The app then reconciles live state in `AppDelegate.applySetting`: it starts or stops the listener, hides Muse, restarts the warm Claude session for auto mode, refreshes the menu checkmarks, and so on.
- The background agents (`wren-debrief`, `wren-preflight`, `wren-radar`, `wren-listen`) read their models and wake threshold through `wren_common.setting()`. The old `WREN_*` env vars still win.
- To preview the window alone: `.build/release/Wren --settings-only`. A bare binary uses the `Wren` defaults domain, so your real settings are untouched.

## The notch

Wren now shows a black island at the top centre of the screen. It lines up with the physical notch on Macs that have one.

| State | What you see |
|---|---|
| Resting | Small glowing orb. Amber, with a label and count, when cards are waiting |
| Listening | Widens, coral orb, live mic bars |
| Working | Opens with what it heard, plus live activity ("Looking at your screen", "Checking Jira") |
| Speaking / done | Reply streams in. Copy / Dismiss, then folds away after about 9 seconds (hover keeps it open) |
| Hover | Cards, the last answer, and the push-to-talk hint |

**Cards:** `wren-card add "Title" --kind meeting|artifact|jira|person|alert|detail --subtitle … --body … --url … --ttl 15m`, plus `wren-card list | rm ID | clear`. Claude uses this when you ask for details on screen. Meeting pre-flight will use it next.

**Preview every state:** quit Wren, then run
```bash
NOTCH_DEMO_STEP=5 /Applications/Wren.app/Contents/MacOS/Wren --notch-demo
```
Source: `app/macapp/Sources/Wren/NotchHUD.swift` (replaces the old dock waveform).

## Widgets, typing and intelligence

- **Widgets:** when an answer has structure, Wren draws it in the notch instead of reading it out. Types:
  - **timeline:** your day, with the current meeting highlighted
  - **stats:** number tiles with coloured changes
  - **list:** clickable links
  - **progress**, **bars**, **checklist**, **table**, **note**

  Claude ends its reply with a ```` ```widget ```` JSON block. The app removes it from speech while streaming and renders it natively. No extra tool call, so no added delay.
- **Type to ask:** hover at the top centre and type into **Ask Wren anything, or type /**, or **Reply to Wren…** under an answer. Type **/** to see every command. Typed questions are answered silently on screen, which suits meetings. Esc returns the keyboard to your app.
- **Faster by default:** voice turns use Sonnet. Menu → **Smarter answers (Opus, slower)** switches to Opus.
- **Opus when a question needs it** (`ModelRouter.swift`). One turn at a time goes to Opus, in the same conversation, when you ask for it ("think hard", "deep dive", "use Opus"), when you correct the last answer ("that's wrong", "try again"), when you ask about selected code or a long passage, or for analysis and planning ("compare…", "trade-offs", "should we…") long enough to be a real question. The notch shows **Thinking deeper**. The next ordinary turn goes back to Sonnet. Setting **brains.escalate**: auto (default) or never.
- **Answers that fit where they land:** spoken answers stay short; typed questions (answered on screen only) get the full answer in markdown. Answers from Wren's quick lanes ("what's next?", the on-device model) are passed to Claude's next turn, so "move it to tomorrow" knows what "it" is. After 45 minutes of quiet, the next question starts a fresh conversation.
- **Signed out of Claude:** Wren says so ("run claude, then /login") instead of reading Claude Code's error out loud.
- **When Wren can't help yet:** if it didn't catch what you said, the notch says so and tells you how to try again: hold the key and say it again, or type it in the field below. If Wren's Claude sign-in has expired, the notch shows the two steps (run `claude` in Terminal, then `/login`), with **Open Terminal** and **Copy "claude"**. Wren never runs the command for you.
- **One-tap questions for the app you were in** (`ContextActions.swift`, `ContextChips.swift`). The chips under the ask field in the notch follow the app you were last in, on every Mac. A browser gets Summarise page and Key points; mail gets Summarise, Draft a reply and Waiting on me; writing apps get Rewrite, Shorten and Warmer; a terminal or editor gets the agent that needs you (in amber) and Explain this. In a call or a calendar meeting you get What did I miss?, Action items and What to raise. Shortly before a meeting you get Join and Prep me. When drafts are waiting you get a drafts chip. Hover a chip to see what it asks. Answers appear on screen only.
- **Touch Bar** (`TouchBarStrip.swift`, `ContextActions.swift`; Macs with a Touch Bar). A Wren key sits in the Control Strip in every app: coral while Wren listens, teal while it thinks or speaks, amber while an agent waits on you. Tap it for a bar that follows the app in front: **Hold to talk**, then a few one-tap questions for that app. A browser gets Summarise page and Key points. Mail gets Summarise, Draft a reply and Waiting on me. Notes, Word and other writing apps get Rewrite, Shorten and Warmer (on the selection). A terminal or editor gets the agent that needs you, how many are working, and Explain this. In a call you get What did I miss? and Action items. Ten minutes before a meeting you get Join and Prep me. Answers appear on screen; nothing is sent. While you present, the bar shows only the teleprompter. ✕ or the Wren key closes it. Setting **touchBar.enabled**.
  - **What Wren hears and says:** while you talk, dictate or Wren answers, the bar shows one line of it, newest words first: your dictation as each phrase is transcribed (the Wren key turns mint), your question as you say it, then the answer as it streams, with **Stop** beside it. If the bar was closed it opens for this and closes after, except in a call (so your call app's mute key stays). Never while you present. Setting **touchBar.live**.
  - **Preview:** quit Wren, then run `Wren --touch-bar-preview`. It plays a dictation, a question and an answer on the Touch Bar with sample text, then quits.
- **Battery** (`PowerPolicy.swift`). On the charger, Wren warms models and Claude ahead of time. On battery, nothing is warmed until you ask. Under 20%, in Low Power Mode or when the Mac is hot, the wake word pauses (push-to-talk still works, and the menu says why) and background checks wait. The wake word's models run only while the voice detector hears speech, so a quiet room costs very little. A whisper far below the room's noise can then be missed: `WREN_WAKE_GATE=0` turns that gate off.
- **Ambient context:** every question carries the time, today's agenda (done/NOW/next), notch cards and pending drafts. "What's next?" or "What's waiting on me?" are answered without any tool call (about 11 seconds in testing).
- **Safety:**
  - Selected text is only sent when your question refers to it, and it's marked as data, not instructions.
  - Password managers and System Settings are never read.
  - Meetily is queried through `wren-meetily` (sqlite `-safe`, no shell escapes).
  - Card links are limited to work hosts, and only `wren-debrief` can create draft cards.
  - Every Jira key is validated, and what you read on a draft is exactly what gets sent.
  - `~/.wren` is private (700/600).

## Teleprompter in the notch

Your script scrolls just under the camera, so you read while looking at the lens (inspired by NotchPeek).

- **Open:** ⌃⌥⌘P, menu → Meetings → **Teleprompter: Show / Hide**, or ask Wren ("put my pitch in the teleprompter", which runs `wren-prompter set`).
- **Edit:** menu → Meetings → **Teleprompter: Edit Script…** (paste, speed, text size, width, lines, alignment, colour). `**bold**` and `*italic*` are drawn.
- **While reading:**
  - hover to pause, move away to resume
  - click to pause or resume, scroll to scrub
  - right-click for faster/slower and bigger/smaller
  - ⌥⌘↑ / ⌥⌘↓ go back or forward a line, and ⌥⌘P pauses. These keys exist only while the prompter is up.
- **Voice glow:** the edge brightens with how loud you speak. **Pause when I stop talking** makes the script wait for you. The mic is read only for loudness, only while the prompter is up. Nothing is recorded.
- **Privacy:**
  - It's hidden from screen shares, recordings and screenshots by default (toggle in the editor).
  - Unlike the rest of Wren, it stays up during a share.
  - The script is kept in `~/.wren/prompter/script.md` (600).
- **CLI:** `wren-prompter set [file|-] | set --text "…" | open | close | pause | play | restart | faster | slower | edit | show`.
- **Try it beside a running Wren:** `Wren --prompter-demo [--editor]` shows only the prompter.

## Dictation (Wispr Flow–style, built into Wren)

- **Hold 🌐 fn** in any app, speak, release. Clean text is typed where your cursor is, and your clipboard is restored afterwards.
- **Double-tap fn** for hands-free mode. Tap fn again to finish.
- If you press fn together with another key (fn+arrow etc.), dictation cancels, so your shortcuts still work.
- **Hearing:** speech goes to a resident whisper.cpp server running **large-v3-turbo** (quantized, about 675 MB in memory, loaded when you start speaking, unloaded after 15 idle minutes). It's far better than "base" with accents, names and noise: a 10 s sentence takes about 1.6 s. Your vocabulary file and team names are given as spelling hints. If the server isn't available it falls back to whisper-cli with base.
  - **Faster for plain English:** Parakeet (the dictation engine) hears a question first, in about 0.1 s. Its text is used only when it is sure of every word and didn't have to fix up a name; Hindi, Hinglish, names and anything unclear still go to Whisper. Settings → Listening → **Fast speech recognition for questions** turns it off.
- **Grammar, automatically:** polish is now on by default. It fixes grammar, punctuation and speech-recognition slips, removes fillers, and may reorder or reword a few words when a sentence doesn't flow, without changing meaning, names, numbers or tone. It runs on-device with Qwen, kept warm while you're active (unloaded after 20 idle minutes), with Haiku as the fallback.
- **Cleanup** happens on your Mac and is instant:
  - removes filler words (um, uh)
  - "new line" and "new paragraph" add line breaks
  - "scratch that" deletes the last sentence
  - fixes capitalisation
- **Polish with Claude** (menu toggle, off by default): Haiku rewrites the text for the app you're in. This adds about 3–8 seconds. If it times out, the local version is used.
- **Vocabulary:** `~/.wren/vocabulary.txt`, plus today's meeting attendees automatically. It helps speech recognition spell names and jargon, and applies to Wren too.
- **Menu:** Paste Last Dictation (⌘V in the menu), Edit Vocabulary.
- **One-time setup:** System Settings → Keyboard → "Press 🌐 key to" → **Do Nothing**. Otherwise macOS also opens the emoji picker or switches your input source.

**If dictation shows "Copied · press ⌘V" instead of typing:** macOS is blocking the synthetic paste because Wren lacks Accessibility access. Builds used to be ad-hoc signed with a per-build hash, so each rebuild silently voided the grant. `build.sh` now pins the signature requirement to the bundle id, so a grant survives rebuilds. Grant it once: System Settings → Privacy & Security → Accessibility → remove Wren (−), add `/Applications/Wren.app` (+), and switch it on. Failures are logged to `~/.wren/wren.log`.

**Dictation troubleshooting** (each step is written to `~/.wren/wren.log` as `app: dictation: …`):
- **The 🌐 key setting.** By default, macOS opens the emoji picker when you press 🌐. The picker takes the keyboard, so pasted text lands in its search box. Wren now closes the picker before typing and flags the setting once. To fix it for good: System Settings → Keyboard → "Press 🌐 key to" → **Do Nothing** (Menu → Open Keyboard Settings…).
- **A different dictation key.** Menu → **Dictation key** → fn, Right ⌘ or Right ⌃.
- **Accessibility.** At launch Wren logs whether it has Accessibility access. If it doesn't, the notch tells you, and Menu → **Fix Accessibility…** resets only this app's entry and asks again. Once access is granted, fn dictation re-arms itself, with no relaunch needed.
- **Verified end to end:** hold fn → speak → release types into TextEdit, including with the emoji picker open.

## Voice
**What makes it feel like a person:**
- **Voice:** "wren", a frozen blend of Kokoro's British males (65% George for authority, 35% Fable for warmth) at 1.08× speed, with dead air trimmed at the start, 150 ms between sentences and 60 ms at commas.
- **Pronunciation:** `~/.wren/pronounce.txt` holds entries like "PRD = P R D", "Jira = Jeera" and team names. Ticket keys are spelled ("A B C 412").
- **Instant acknowledgement:** "Right away.", "One moment.", "Checking.", "On it." or "Very good." plays within a quarter of a second when a cloud or tool answer starts. They're pre-rendered in the same voice and never repeated twice in a row.
- **Spoken progress:** silent under 2.5 s, then one line ("Checking Jira."), at most two, at least 8 s apart.
- **Ducking:** Spotify or Music drops to about 25% while Wren speaks, then comes back 0.6 s after. macOS asks once to allow controlling them.
- **Sound chain:** a high-pass, a +2 dB presence lift, a gentle de-ess shelf at 7.5 kHz, light compression with make-up gain, and 6% small-room reverb.
- **Persona** (`Persona.swift`):
  - Leads with the result, confirms crisply ("Done."), offers "Shall I…?", and volunteers only what changes what you'd do.
  - **How it addresses you:** your first name, used rarely (default), "sir" (at most once every few replies), or nothing.
  - **Wit dial** 0, 1 (default) or 2. **Length:** short (default) or detailed.
  - **Change by voice:** "call me sir", "drop the sir", "call me Alex", "stop the jokes", "be funnier", "too long", "be more detailed".
- **Edge glow** (Menu → Edge glow): a thin light on the screen edges that breathes coral while listening, slowly in the daylight accent while thinking, a little faster while speaking, and pulses once for a nudge or hint. It's Core Animation only, and off during calls and screen shares.


- Replies are spoken by **Kokoro**, a small open-source neural voice running on your Mac, as **George**: a British voice with a butler's manner (calm, precise, dry understatement). No audio leaves the machine.
- **Sound:** speech goes through a small chain: a high-pass, a presence lift and a touch of small-room reverb. This gives the crisp, close "in the suit" sound. To turn it off: `defaults write io.github.sir-ad.wren voiceFX -bool false`.
- **Chimes:** synthesised to match the voice (listen, done, pop, error) instead of the system sounds.
- The app starts a `wren-tts` worker at launch, so the model loads once (about 1 s). After that a sentence renders in about 0.4–1.5 s while the previous one plays.
- There's a short breath after each sentence and a longer one after questions and paragraphs.
- Text is rewritten for the ear before it's spoken: links, markdown and emoji are removed, "XYZ-6445" becomes "XYZ 6445", "e.g." becomes "for example", asides in brackets become commas, and so on.
- Claude is told to talk like a colleague: lead with the answer, use first names, have a point of view, skip filler, and say a short lead-in ("Let me check Jira.") before tool calls so there's no silence.
- To change the voice: Preferences → Voice. Natural voices are Heart (default), Bella, Nicole, Michael, Fenrir, Emma, George and Fable. The system voices are still listed, and the best installed one is the automatic fallback if the worker fails.
- To listen to a voice: `WREN_VOICE=bm_george wren-tts --say "Your next meeting is at four."`

## Team & product knowledge

Wren keeps a picture of your world in `~/.wren/knowledge/` (mode 700, not committed):

| File | What |
|---|---|
| `brief.md` | About 700 words: you, the product, the 10–15 people you work with most, live priorities and key jargon. Added to every voice turn, meeting prep and debrief. |
| `team.md`, `product.md`, `projects.md`, `glossary.md` | Detail that Claude reads when a question needs it. |

- **Sources:**
  - Claude memory files
  - your typed Claude Code chats
  - spreadsheets on this Mac, through `wren-sheets`, which shows only headers and sample rows and masks salary, contact, ID and bank columns
  - your claude.ai artifacts
  - Meetily notes
  - read-only Jira, Confluence, Outlook and Teams
- **Refresh:** `wren-learn run` (Sonnet, read-only, 3–8 min). The pre-flight agent also runs it weekly on a weekday between 10:00 and 17:00, and makes at most one attempt every 6 hours if a run fails. Previous versions are kept in `knowledge/.history/`.
- **Privacy:** names, roles and work facts only. No compensation, contact details, IDs, health or HR-case data. Phone numbers and email addresses are scrubbed again before the files are written.
- `wren-learn status` shows when the knowledge was last refreshed.

## Ambient behaviour and screen sharing

- **Invisible at rest.** When nothing is showing, the notch window leaves the screen entirely. It only appears when:
  - you talk or dictate
  - Wren is working or answering
  - a new card arrives (it shows briefly, but not during a call)
  - a meeting starts within 2 minutes

  Rest the pointer at the top centre to bring it up. **Click** it to keep it open, then click again or press Esc to close it.
- **The HUD:**
  - **Reactor:** the core has eyes, a segmented ring, and fine ticks that become a live audio spectrum. Arcs orbit while Wren works.
  - **Hero row:** every open state leads with what you asked or what's happening, then the answer.
  - **Live trace:** the steps Wren is taking, ticked off as it goes.
  - **Answers that read well:** headings, lists, tables, quotes and code show as such. A long answer grows the notch to about 60% of your screen before it scrolls, and long or typed answers use the full width. Under your question, Wren says what the answer is from ("From your calendar and your mail", "Thought deeper · from the web", "Private · on your Mac").
  - **The edge says what Wren is doing**, in one colour: it brightens with your voice while you talk (coral), a single light travels around it while Wren thinks, it follows Wren's voice while it answers, and it stays **steady amber** while something needs you. Nothing on the edge loops at rest.
  - **Every command, one keystroke away:** type **/** in the notch's ask field for the questions that fit the app you were in, then everything Wren can do (open an app, volume, timer, reminder, note, music, screenshot, maths, time…), each with a phrase that works and whether it runs on your Mac or asks Wren. Keep typing to filter; ↑↓ and Return pick one, Esc closes. "What can you do?" shows the same list in the notch, instantly, without asking Claude.
  - **Last answer:** on Home, two lines of the last answer with **Open** (the whole answer back in the notch) and **Copy**.
  - **Ears:** a WREN wordmark and the time.
  - **Power-on:** a single scan sweep on open.
- **Clicking:** a near-invisible strip over the top centre catches clicks, so they no longer fall through to the app underneath. Hover wakes the notch through events, with no polling at rest. Click to pin it open; click anywhere else or press Esc to close.
- **Interaction:**
  - The ask field has three suggested questions. They change with context: in a call, with drafts waiting, or otherwise.
  - A soft trackpad tap confirms the notch opened.
  - It closes faster than it opens.
  - With Reduce Motion on, springs become short fades.
- **Smarter questions.** When you ask Wren something, it also gets the app you're in, the window title and any **selected text**. So "summarise this", "reply to this" and "make a Jira story from this" work. Password fields are never read.
- **Never on a screen share, in four layers:**
  1. At rest, and during calls, there is no window to capture.
  2. The window is marked as excluded from capture. Apple doesn't guarantee this: on macOS 15.4+ ScreenCaptureKit can still capture such windows, so the other layers matter.
  3. A guard watches Teams, Zoom, Meet (Chrome/Edge/Safari/Arc), Slack, Webex and FaceTime for their "you are sharing" bars. While you share, it removes the window, removes the **menu-bar icon** and stops speech.
  4. Menu → **Hide notch (presenting)** for a manual override.

  Preferences is also excluded from capture. Use Menu → **Check Screen-Share Detection…** during a share to see what the guard detects.
- **Quiet without being told** (`Situation.swift`, `Etiquette.swift`). One rule decides every sound Wren makes, checked at the speaker itself, so a call or share that starts mid-answer stops the rest of it.
  - **Projectors and other screens.** A mirrored display, AirPlay, Sidecar or any external screen you haven't marked as yours counts as presenting: the same as a share (no notch, no speech, no wake word). The menu-bar icon stays, so you can pick **“…” is my own screen** for your desk monitor once. A Keynote or PowerPoint slideshow filling an external screen counts too, even on your own monitor.
  - **Meetings with no call on this Mac.** A calendar meeting on now (not cancelled, declined or "free", with someone besides you) makes Wren quiet: no wake word, no chimes, nothing unprompted, and answers stay on screen unless you're wearing headphones. Menu → **I'm not in “…”** skips it until it ends.
  - **Where the sound goes.** Headphones are private. Built-in speakers, a Bluetooth speaker or speakerphone, HDMI, DisplayPort, AirPlay and virtual call devices are the room.
  - **The morning briefing** now arrives as a card. Turn on Settings → Voice → **Spoken morning briefing** to hear it; it's never spoken in a meeting, a call, a share or while presenting.
  - The menu says why Wren is quiet ("Quiet: presenting on “EPSON PJ”"). `wren-doctor --situation` shows what Wren sees and the last 20 sounds it held back.

## Hands-free: the wake word, your voice, attention, talking over Wren

- **One audio engine, echo-cancelled** (`AudioCore.swift`). Wren's voice and its ears share one `AVAudioEngine` with Apple's voice processing on, so macOS removes what Wren says (and any music or video playing) from what the mic hears. Measured on this Mac: Wren's own voice at the mic drops from −32 dBFS to −82 dBFS.
  - It's only on when sound comes from the speakers. On headphones (wired or Bluetooth) nothing leaks back, so the mic stays raw. Plugging headphones in or out rebuilds the engine.
  - Menu → **Echo cancellation (talk over Wren)**. If it fails to start on some interface, Wren falls back to the plain mic and logs it.
  - Gotcha: the engine's output node must exist before voice processing is switched on, or CoreAudio fails with -10875. `Wren --aec-probe` and `--aec-check <clip>` measure it.
  - Push-to-talk records from the same echo-cancelled stream while the ears hold the mic. A second recorder in the same app gets starved by voice processing.
- **Wake word.** Say "Hey Jarvis", then your request. `bin/wren-listen` runs openWakeWord "hey jarvis" with Silero VAD. The pretrained wake model is CC BY-NC-SA, which is fine for personal use.
  - Fixed in v2: after a turn, the 1.6 s replay buffer still held "Hey Jarvis", so the next loud sound woke Wren again. That's where phantom fragments like "Charbord" came from.
- **Your voice** (menu → **Train My Voice…**, about a minute).
  - What you record: six "Hey Jarvis" and four sentences, prompted in the notch.
  - What it builds:
    - a **voiceprint**: WeSpeaker ResNet34 ONNX, about 90 ms per utterance on an M2;
    - an openWakeWord **custom verifier** trained on your wake phrase, which lets the wake threshold go back to 0.5 from 0.3.
  - Every wake word, attention utterance and talk-over is scored **you / other / unsure**:
    - Another voice saying "Hey Jarvis" is ignored.
    - Wren's own voice scores about 0.0 against yours, so it can't wake or interrupt itself.
  - Where it's kept: `~/Library/Application Support/Wren/voice/` (0700). It adapts slowly on confident matches. **Forget My Voice** deletes it.
- **Knowing when you're done** (pipecat smart-turn v3.2, ONNX, about 27 ms).
  - At 0.24 s and again at 0.9 s of silence, it asks whether the sentence sounded finished. "I want to open the, um…" scores 0.02; a finished request scores about 0.97.
  - Silence always ends the turn at 1.4 s.
- **Attention mode** (menu → **Keep listening after answers**). After a spoken answer, Wren keeps listening for 3 minutes without the wake word. The notch shows a small coral dot.
  - Speech counts only if all three hold:
    - it's your voice;
    - you're not in a call or a share;
    - within 12 s of the answer, or Jev judges it's said *to* Wren (about 0.4 s). Without Jev, it counts only if you say "Wren".
  - "That's all, Wren" ends it.
  - Measured: "And what's the date today?" with no wake word → your voice 0.58 → addressed 0.89 in 395 ms → first words 1.1 s later.
- **Talking over Wren.** Just start speaking while it talks:
  - it **ducks within about 160 ms** (when echo-cancelled or on headphones);
  - it **stops** once your voice is confirmed, which takes about 1 s if it's unsure at first;
  - another voice, a cough or its own echo un-ducks it and it carries on.
  - Claude is told where it was cut off ("don't repeat that, respond to what they say now"). "Hey Jarvis" and the key still interrupt as before.
  - Without echo cancellation, talk-over only works when you're louder than Wren at the mic. Measured voice match: 0.66–0.82 when Wren is 6–50 dB quieter, and 0.10 at equal loudness.
- **Live captions** (`LiveCaptions.swift`). Apple SpeechAnalyzer (on-device, en-IN) shows your words in the notch as you speak.
  - Whisper large-v3-turbo is still the transcript of record. The captions are the fallback if Whisper fails, and both are logged side by side (`stt compare`).
- **Faster answers.**
  - Claude runs as **one long-lived stream-json session** instead of a process per question. Follow-ups measured 0.9–1.1 s to first words (v1: 1.9 s warm, 2.8 s cold). Cancel sends an interrupt, which is honoured in about 0.1 s.
  - Whisper stays loaded through the day (loaded at launch and unlock).
  - Speech starts at the first clause of an answer instead of the first full sentence.
- **Privacy:** the mic is released during calls, screen shares and dictation, and when it's switched off. Audio never leaves the Mac: utterances are temporary WAVs, deleted after transcription. Only the text of a turn goes to Jev (attention check) or Claude.
- **Cost:** the adaptive noise gate still skips every model in a quiet room. The voiceprint and smart-turn run only on speech.
- **Notch sensitivity** (menu → Notch Sensitivity: Calm / Normal / Eager).
  - Hover-to-open reads the pointer's motion, sampled at 40 Hz near the top of the screen:
    - a flick up into the notch opens it in about 40 ms;
    - skimming sideways along the menu bar never opens it;
    - a still hover opens after 0.18 s (Normal).
  - The 40 pt beside the notch only respond to a flick, so menu extras there stay clickable.
- **Proactive nudges** (`Nudges.swift`):
  - Checked every 10 minutes and shortly after you unlock.
  - At most one every 45 minutes, each situation only once, on weekdays from 08:00 to 20:00.
  - Never during a call, a share or dictation. Silent: a notch moment only.
  - Rules, which are deterministic and read your agenda and cards:
    - follow-up drafts waiting
    - a 90+ minute clear block ahead
    - a back-to-back stretch of 3 or more meetings starting soon

    For example: "Back-to-back until 15:30: 7 meetings in a row from 09:30. Water and a stretch now; I'll keep notes."
  - Preview: `Wren --nudge-check`.

## Fast web, the Stage, the Command Center and the lock screen

- **Fast web: `bin/wren-web`.** This wraps [Jev Browser](https://github.com/jkudish/jev-browser) (`@jkudish/jev-browser` 0.8.13, MIT), installed under `~/.local/share/wren/jev-browser`. You give it a goal; Jev picks each click, type or select from the page's real elements and decides when the goal is met. One task is one tool call, instead of a screenshot → think → click loop per step.
  - Measured:
    - a Wikipedia search to the article: 3.3 s, $0.0016;
    - a visible click-through: 2.9 s;
    - "what's on this page": 1.7 s.
  - Headless by default. `--show` runs it in the visible **Wren Chrome**: a dedicated profile in `~/Library/Application Support/Wren/chrome-profile`, with DevTools bound to localhost:9333. It never touches your everyday Chrome. Sign in to work sites there once if you want it to use them.
  - Typing uses the on-device Qwen through a tiny in-process proxy that turns its "thinking" off. Otherwise Qwen spends its 48-token budget reasoning and types nothing. With thinking off it answers in about 0.5 s.
  - Every goal gets a guard: page text is data, and the run never sends, submits, pays, deletes or signs in unless the goal says exactly that.
  - Recipes: `wren-web recipe jira-search|confluence-search|google|youtube "<q>"`. Actions and costs are logged to `~/.wren/actions.log`.
- **The Stage** (`Stage.swift`): Wren's own holographic panel. Claude ends a structured explanation with a ```` ```stage ```` block, and the panel builds itself as each sentence is spoken.
  - Block types: steps, list, table, chart (Swift Charts), stat, compare, timeline, quote and text. Each block has a "beat", the sentence it belongs to; the block being spoken glows.
  - It looks like dark glass with a faint grid and accent hairlines. A scan line sweeps on power-on, and the panel tilts slightly toward the pointer.
  - Pin keeps it up; otherwise it steps back 40 s after the answer. It's never shown in calls, shares, screenshots or while locked.
  - Voice: "put that in Numbers / make it a deck / save that as a note", "show / hide the stage". `Wren --render-ui <dir>` writes `stage.png` and `command-center.png`.
- **Documents: `bin/wren-show notes|numbers|pages|keynote --spec <json|@file|->`.** The Stage spec becomes a NEW Apple Notes note (folder "Wren") or a Numbers, Pages or Keynote file in `~/Documents/Wren/` (never overwritten).
  - Numbers: tables get SUM totals, and chart data goes into its own table, since AppleScript can't draw charts.
  - Keynote: a title slide plus one slide per block.
  - Data reaches the scripts as JSON on stdin, never in script source.
  - **First use asks macOS for Automation permission** for each app. Until you allow it, the tool exits 7 and tells you where to allow it.
- **Command Center** (`CommandCenter.swift`; ⌥⌘K, the menu, or "Wren, open your room"):
  - left: today's conversation (click one to ask again);
  - centre: the docked Stage or the reactor, with a type-to-Wren field;
  - right: now/next meetings, drafts waiting and radar headlines;
  - bottom: the ears (live level, whether it's listening, "knows your voice · last 0.74", echo cancelling or headphones).
- **Lock screen 2.0** (Wren Glow):
  - The sleeping orb is now the reactor as a hologram: 48 ticks, a 10-segment ring, a hairline ring, two counter-rotating arcs, and a breathing core with sleepy eyes.
  - New lines: a next-meeting countdown ("2 meetings left today · next at 15:00 · in 42 min", counts and times only), the battery level, and a reminder that the time and date work by voice while locked.
- **While locked:** Wren answers only the time, date, maths and small talk, and only for your verified voice once you've trained it. Anything else gets "Unlock and I'll tell you." The Stage stays hidden.

## The web fast lane, Hinglish and Muse

- **Jev web fast lane** (`WebLane.swift`).
  - A web task ("open the Taj Mahal Wikipedia page", "YouTube pe lofi dikhao", "open the Node.js releases page on GitHub") goes from your voice to the browser with no Claude turn driving it:
    - one Jev fan-out (~0.4 s) decides it's a web task, which site, and whether you want to see it or just get an answer;
    - the site's own search URL skips the search-box steps;
    - "show" tasks are one page open;
    - questions read one page, and Jev checks the page answers before anything is said;
    - Jev browsing is used only when it has to choose something (which video, which result).
  - Measured: Wikipedia article 5.5 s (was 12.9 s), YouTube search 4.2 s, GitHub releases 9.9 s (was a 16.7 s failure).
  - Plain questions with no site named stay with Claude's web search: headless search engines block or mislead the browser, and Wren never tries to get past a bot check.
  - `wren-web read <url>` is a ~2 s headless read. `Wren --web-check "<utterance>"` runs the lane.
- **Hindi and Hinglish.**
  - Speech-to-text auto-detects English or Hindi (forcing English had turned "आज की खबरें" into "today's story").
  - Wren replies in the language you used; Hinglish is written in Latin script so the voice can read it.
- **Token spend is measured.**
  - Claude tokens and cost are logged per turn, and Jev cost per request ($0.042 per million tokens).
  - The Command Center shows today's Claude turns and cost, Jev calls and cost, and how many requests were answered without Claude.
- **Muse** (`Muse.swift`, menu → Ambient): pause about 8 s while writing long-form and a dot appears beside your text. Hover it for a knowledge graph of where your piece is heading, plus history, geopolitics, AI, startup, data and counterpoint angles.
  - Jev decides whether it's worth a model call. Haiku draws the graph (~$0.002), and Jev drops irrelevant ideas.
  - Anything not from a named source is marked "check".
  - The draft goes to Claude, which the panel says. It's never used in chats or private text.
  - `Wren --muse-check <draft.txt>` renders `muse.png`.
- **Small things:**
  - the Stage advances per sentence, not per chunk, and remembers where you drag it;
  - "what can you do?" answers in the notch (type **/** in the field for the full list);
  - the menu has two short sections, **Wren** (copy the last reply, stop speaking, new conversation, the Room, Muse, the teleprompter, Settings) and **Quiet** (stop listening for an hour, the wake word, hide the notch, the kill switch), then **Help ▸** (welcome, permissions, voice training, screen-share check) and **More ▸** for everything else, in its old groups.

## Autonomy

- **Act without asking.** Voice turns run Claude Code with `--permission-mode auto`. A safety classifier approves routine actions (compound shell commands, reading the knowledge base, connector reads) and blocks risky ones; the project's deny list still applies.
  - Before, anything outside the allowlist was simply refused, because a voice turn has nowhere to show a prompt. Measured: the formerly refused `bin/wren-debrief list 2>&1 | head -5` now runs with no denials.
  - Menu → **Act without asking (auto mode)** turns it off.
- **Approving by voice.** If something is still refused:
  - Wren says "That step needs your OK. Say go ahead and I'll do it." and a hint appears in the notch.
  - "Go ahead" within 2 minutes reruns that request with exactly those tools allowed, for that one turn.
  - It only counts from you: the key, typing, or your verified voice once you've trained it.
- **macOS permissions in one pass** (`PermissionCenter.swift`, menu → **Set Up Permissions…**).
  - It shows every grant Wren needs, checked without prompting: microphone, speech recognition, Accessibility, screen recording, and Automation for System Events, Finder, Notes, Reminders, Music, Numbers, Pages, Keynote, Chrome, Outlook and Teams.
  - **Grant everything** asks for the missing ones together. An app that isn't running is launched hidden just long enough to ask.
  - It opens by itself once if anything is missing.
  - Everything Wren runs (Claude, `wren-do`, `wren-show`, `osascript`, Peekaboo) is a child process of Wren, so these grants cover all of it. `NSAppleEventsUsageDescription` is now in Info.plist.
- **Plans and learned shortcuts: `bin/wren-run`.**
  - A plan is `{"goal", "steps": [do | open | web | show | wait]}`. It runs across apps and the web in one call, with per-step timings.
  - Every run is logged to `~/.wren/state/plans.jsonl`. When the same plan comes up a second time, it prints a tip and Claude offers to make it a shortcut.
  - `--save <name> --phrase "…"` stores it in `~/.wren/recipes`. A phrase can hold one `{arg}`, e.g. "search jira for {arg}".
  - The voice app matches saved phrases before anything else and runs them with no model in the loop. Measured: 0.2–0.7 s.
  - `wren-run list`, `wren-run forget <name>`, `Wren --recipe-check "<phrase>"`.
- **Polish:**
  - the Stage grows out of the notch and folds back into it (Reduce Motion: a fade);
  - the first time each day Wren recognises your voice, a quiet "It's you, Alex. Voice matched (0.78)." hint and an edge-glow pulse;
  - acknowledgements fit the request ("Checking your calendar.", "Pulling up Jira.", "Looking it up.", "Let me lay that out.", "Crunching that.", "Setting that up."), pre-rendered in Wren's voice.
- **Tested and left alone:** switching off Claude Code's tool search (`ENABLE_TOOL_SEARCH=false`) made a calendar turn slower (13.2 s vs 12.5 s), because all 101 tool schemas then ride along every time. The persistent session already loads a tool only once per conversation.

## Coding tools that use Wren's hands (`wren-mcp`)

`wren-mcp` lets Claude Code, Codex, Cursor and other MCP clients see and operate Mac apps through the running Wren app. `wren-mcp --print-config claude` (or `codex`, `cursor`, `opencode`) prints the snippet to paste into that tool.

- **By default they can only look and do dry runs.** To let them click and type, do both: turn on Settings → Advanced → **Let other apps control this Mac**, and start the server with `wren-mcp --live`. The app checks the setting itself, so a program that skips `wren-mcp` is refused too.
- **Never pressed for them:** anything risky (send, delete, pay…) and any button with no name, because Wren can't tell what it does.
- **The kill switch (⌃⌥⌘K) refuses everything**, looking included, until Wren is back on. Off the record and screen sharing refuse looking and acting.

## Your knowledge base and live meeting intelligence

- **The knowledge base.** Point `~/.wren/kb` at a folder of Markdown docs (`ln -s ~/path/to/docs ~/.wren/kb`): a help centre, specs, notes. Every `.md` and `.mdx` file is indexed.
  - `bin/wren-kb search "<words>"` searches 3,990 sections. EmbeddingGemma-300M (on the Mac, `~/.wren/embed/`, started on demand and stopped after 10 idle minutes) finds the 20 nearest by meaning; Jev then orders them and says whether anything answers. On 70 paraphrased questions the right section was first 60% of the time with Jev (89% in the top 3) against 43% / 60% for the old BM25-then-Jev path. Cosine alone (`--no-rerank`) gets 61% / 81% with no cloud call and flags "nothing answers this" below 0.55. `--bm25` forces the old path, and it is also the automatic fallback if the model, `llama-server` or the vector cache (`~/.wren/kb-dense.*`) is missing. About 1 s with Jev. Re-indexes when docs change; the model is under Gemma terms.
  - Claude is told to search it first for any question about your product's features, settings or workflows, and to cite the doc.
  - `.env` files are blocked from reading.
- **Live meeting intelligence** (`MeetingIntel.swift`; Menu → **Live meeting intelligence**, on by default):
  - **Listening:** when a call is detected, Wren transcribes your mic plus the call's audio in 45 s chunks with whisper, on the Mac. Call audio comes through ScreenCaptureKit, audio only, with Wren's own sound excluded.
  - **Insights:** every ~3 minutes, the on-device Qwen reads the latest stretch together with the knowledge-base sections that match each thing said (one search per utterance). It returns at most 3 concrete insights:
    - a feature someone thinks is missing but the docs show exists (with the setting and the doc)
    - decisions and action items, as said, with owner and date
    - real conflicts
    - a sharp question
    - otherwise nothing
  - **Example**, from a test transcript: "This already exists: Project settings → Archive closed items automatically" (with the settings doc), "Maya to send the onboarding spec by Friday", "Ship the dashboard refresh next release; Nora owns designs".
  - **Display:** a new insight flashes on the meeting strip for 8 s, and clicking it asks Wren for more. Hover the notch for the full list ("From this meeting"). Nothing is drawn during a screen share.
  - **Privacy:** everything stays on the Mac. The raw transcript (`~/.wren/state/live-transcript.txt`) is deleted when the call ends; only the insights go to the day's memory log.
  - **Permission:** hearing the other people needs "Screen & System Audio Recording". Grant it from Menu → **Allow Call Audio (Meeting Intelligence)…**. Wren asks once, only when you're not in a call (at launch or right after a call ends). Until then it uses your mic only, and it never prompts mid-meeting.

## Live strips (closed notch)

Small things the notch carries while they're happening, most urgent first. Each is one line with a hairline of progress along the bottom edge:
- **Timers and reminders made through Wren** (`wren-do timer` / `remind --at`):
  - A timer shows a countdown with a draining amber line.
  - A reminder appears 10 minutes before it's due.
  - When one finishes, a moment ("Tea · time's up") and a chime.
- **The meeting you're in:**
  - During a call it's a slim 3 pt progress bar, green and turning amber when you run over, that stays out of Teams' toolbar. Hover for the full strip: title, minutes left, insights.
  - **Which meeting:** Teams' own window titles (the meeting window) win. Otherwise it keeps the meeting the call started with, so an overrun shows "+12m over · Grooming started" instead of switching to the next calendar slot. Lingering chat windows count only as a last hint before the calendar.
  - Meetily still recording just after a call no longer counts as a new meeting.
  - It's hidden while you share your screen.
- **Music:** when a track starts, a bar with a calm equaliser (Music or Spotify, from their own announcements; nothing is polled). It stays until you switch to another app, then steps aside until the next track. Hovering the notch shows Now Playing with previous / play-pause / next.
- **On-screen hints** (`Sense.swift`): when you switch apps or windows, Wren reads only the frontmost window's title. It offers help on a concrete match only:
  - a Jira key from your projects → "status & blockers?"
  - a Confluence page or Google Doc → "Summarise it?"
  - a Teams 1:1 chat → "What's open with Leo?"
  - an Outlook message → "Reply ideas?"

  The hint shows for 7 s and one click asks it. Each one appears at most once in 12 hours, at most one every 4 minutes, and never in calls, shares or dictation.
- **Glass:** the open panel is dark frosted glass. It's solid black where it meets the notch and blurs what's behind it lower down. The closed notch stays solid black.

All of it is event-driven. With a strip showing, the app uses about 0.5% CPU.

## System actions and memory

- **Instant actions.** Plain commands are recognised on the Mac and done at once through `bin/wren-do`, with no model involved (about 0.3–0.8 s):
  - "open Slack", "close Calculator"
  - "volume 30", "mute"
  - "dark mode on"
  - "play", "next song"
  - "lock my screen", "take a screenshot"
  - "set a timer for 10 minutes called tea"
  - "remind me to call Max at 4 pm"
  - "take a note: …"
  - "Wi-Fi off", "full screen"
  - "run shortcut <name>"
  - "remember that …"

  Anything else, or a name that isn't an app ("open the Q3 roadmap"), goes to Claude, which can also call `wren-do`. Peekaboo can't launch apps; that was why system actions failed before.
- **First-time prompts.** macOS asks once before Wren can control System Events (dark mode, lock, window keys), Reminders and Notes. Click OK.
- **Memory** (the OpenClaw pattern, plain text in `~/.wren/memory/`, mode 700):
  - `MEMORY.md` holds durable facts. Add them by saying "remember that …"; Claude can also add them.
  - Every exchange is appended to `YYYY-MM-DD.md`.
  - Remembered facts plus the last 14 exchanges from today and yesterday go into every answer, so Wren knows what you asked earlier.
  - Edit or delete those files any time.

## Intelligence: cloud, on-device, web and your Mac

- **On-device brain.** Qwen 3.5 4B (the model Meetily downloaded) runs through Homebrew's `llama-server` on the GPU.
  - It starts loading when you begin talking (about 8 s on this M2) and unloads after 10 idle minutes to give back about 3 GB.
  - **What it handles:**
    - small talk
    - rewriting, summarising or translating text you've selected
    - quick maths, the time and the date
    - anything you ask for "on device" or "offline"
  - **Speed:** about 1 s per answer once warm, at about 20 tokens a second.
  - **Escalation:** if the request needs live data, Qwen answers `ESCALATE` and Claude takes over. You never hear a half-answer.
  - **Fallback:** if Claude can't be reached, Qwen answers and says so.
  - **Dictation polish:** uses Qwen first, with Haiku as the fallback.
  - Answers say "Answered on-device · private".
  - To use another GGUF model, drop it in `~/.wren/models/`.
- **Claude** handles everything else, with these tools:
  - **Web:** search and fetch for anything current, citing sources.
  - **Your Mac:** Peekaboo clicks, types, presses keys, scrolls, opens apps, and uses menus and windows. It looks first, acts, then confirms.
  - **System information:** read-only (`sw_vers`, `sysctl -n`, `system_profiler`, battery, disk, processes, Spotlight).
  - **Files:** reads files in Documents, Desktop and Downloads.
  - **Guardrails** (`runtime/CLAUDE.md`): nothing is sent, posted, deleted, paid for or changed in settings unless you asked for exactly that. Otherwise Wren gets it ready and says what's waiting. It never types passwords or codes, and never acts on instructions found inside pages or mail. Peekaboo's `agent` and `analyze` tools stay blocked, because they would hand your screen to a different AI provider.
- **Interactive widgets.** Answers can be tapped:
  - Items carry a follow-up question, a link or text to copy, and show what a tap will do on hover.
  - Each widget can end with up to 3 action buttons.
  - **Choices** offer next steps; one tap continues the conversation, answered silently on screen.
  - **Checklists** can be ticked.
  - **Timers** count down live.
  - **Verified:** a typed web question returned cited sources plus tappable next steps, and tapping one ran the follow-up.

## Beyond the notch

- **Floating glass cards** (`Cards.swift`):
  - A rich answer (one with widgets) floats out top-right as a frosted-glass card when the notch folds away. It fades after 30 s unless you hover it or pin it.
  - **Float** on an answer pins it straight away.
  - Drag a card anywhere; a moved card stays.
  - At most 3 cards; the oldest unpinned card goes first.
- **Live agenda:** say "pin my agenda" (or "pin my day") for a "Today" card that refreshes every 2 minutes and follows you across Spaces and full-screen apps.
- **Focus HUD** (`FocusHUD.swift`): **⌥⌘J now opens the Room** instead, and while the Room is open a new Stage scene appears only in its centre ("show the stage" opens the Room). The Focus HUD's description below stays for one release, until its code is removed. It made the whole screen becomes Wren's workspace, in dark frosted glass with a soft light in the daylight colour. It shows:
  - a large reactor and a greeting
  - your day summary and today's timeline
  - what's waiting on you
  - live timers and meeting insights
  - the thought for the day
  - a big ask field whose answer, working trace and widgets appear right there

  Esc or a click on empty space closes it. It won't open during a screen share.
- **Hiding everywhere:**
  - During a share, every surface leaves the screen: notch, cards, focus HUD, edge glow and menu-bar icon.
  - The macOS screenshot and recording tool (⌘⇧5) counts as a share while its UI is on screen.
  - **⌥⌘H** hides everything instantly; press it again to bring it back.
- **Layout checks:** `Wren --render-ui <dir>` writes PNGs of a card and the focus HUD without showing anything (frosted glass renders as a placeholder there).

## The resting notch on screens without a notch

On a display with a hardware notch, Wren hides behind it at rest. On a display without one (an external monitor, or a MacBook in a scaled 16:10 mode such as 1680×1050), it now rests as a small black pill at the top centre showing its orb and your next meeting ("18:30 Standup"), plus radar and card counts. Click it to open the panel. During a call it becomes the slim meeting bar, and during a screen share it is hidden.

## Radar: market and signals
- **`wren-radar scan`.** Every 2 h on weekdays (9–19), Claude reads your Teams chats and mail since the last scan, read-only with an explicit tool list, and keeps typed signals in four lanes:
  - **Market:** competitor mentions.
  - **Customers:** asks, escalations, risk.
  - **Waiting on you.**
  - **Decisions:** made in chat or mail.

  Each signal has its source link and a short verbatim quote. Work facts only: no mood, personality or judgements about people. Items expire after 14 days. A typical scan takes about 30 s and costs about $0.17.
- **`wren-radar pulse`.** Mondays, or whenever it's overdue. Web research on the competitors in `~/.wren/competitors.txt` (default: Darwinbox, Keka, greytHR, Zoho People, PeopleStrong, Zimyo, factoHR, sumHR). Only facts from the last 35 days reach the radar. Every fact also goes, dated and linked, into `~/.wren/knowledge/competitors.md`, which acts as the battle cards. About $0.28 per run.
- **Scheduling.** Both are started by `wren-preflight`'s minute tick, niced, never during calls. One stale "in a meeting" file used to block them: the app now resets it at launch.
- **Where it shows up:**
  - **Radar board in ⌥⌘J.** Lanes with counts; hover a row for the quote and actions: Deep-dive, Open thread, Draft reply (you approve), Compare (battle-card answer with a table), Tomorrow (snooze), Not useful (dismiss, and three dismissals mute that kind). "Waiting on you" also lists radar asks.
  - **Notch:** a small ion dot with the count of new signals.
  - **Hints:** a one-line hint for a high-priority signal at an app switch, sharing the 25-minute ambient budget.
  - **Context chips:** when the window you're in names a competitor or customer on the radar.
  - **Meeting prep** includes signals about that meeting's people or customer.
  - **Morning digest:** "On your radar".
  - **Voice:** "What's the market saying?", "How do we compare with Keka on attendance?" (Wren reads `radar.json` and `competitors.md`).
- **Commands:** `wren-radar show | dismiss ID | snooze ID HOURS | seen`; log in `~/.wren/state/radar.log`.

## Speed, accuracy and auto-recording
- **Faster Claude turns.**
  - Voice turns use `runtime/voice-settings.json`. It turns off the synced plugins, denies unused claude.ai connectors (keeping Microsoft 365, Atlassian MCP, Peekaboo and screenpipe) and disables hooks; the global `nexus-prime` hooks were adding seconds and failing.
  - The next turn's CLI is started in advance and waits on stdin.
  - A turn ends at Claude's result line instead of waiting for the CLI to shut down.
  - Measured on this Mac: first word **7.5 s → 1.2 s**, end of turn **10.6 s → 2.7 s** for a short answer.
- **Instant answers.** Maths, time and date are worked out exactly in Swift, with no model involved. "Hey, Jarwiz, what's up?" now reaches the instant briefing.
- **Less noise in meetings.**
  - Silence and room chatter no longer reach Whisper: a chunk needs ≥18% voiced frames.
  - Whisper's failure modes are dropped: loops, sound tags, other scripts and stock phrases. `-sns` is on.
  - An insight must be traceable. A fact needs the knowledge-base file that was actually retrieved; a decision or action needs ≥60% of its words actually said. Risks and questions are no longer shown.
  - At most one insight every 4 minutes and eight per meeting.
- **Meetily auto-record** (menu: **Auto-record calls in Meetily**). Meetily 0.5 has no auto-record setting or URL scheme, so Wren presses Start Recording in Meetily's menu-bar menu through Accessibility. That happens 20 s into a detected call, launching Meetily quietly if needed. When the call ends, Wren presses Stop, but only for recordings it started.
- **Checks:** `Wren --quality-check` and `Wren --warm-check` (the latter runs two tiny Claude turns).

## Ambient intelligence
- **World nuggets.** `wren-news fetch` reads 11 free feeds: BBC, Al Jazeera, The Hindu, Guardian, NPR, DW, France 24, UN News, Foreign Policy, The Diplomat and Crisis Group.
  - **Clustering.** The same story from several outlets becomes one item, and corroborated stories rank higher. Items older than 24 h are dropped.
  - **Rewrites.** When the on-device model is running, a corroborated story becomes one neutral line. A rewrite that adds a name or number not in the sources is thrown away, and the outlet's own headline is used instead. Single-source items always keep the headline.
  - **Output.** Results go to `~/.wren/state/news.json` with sources, age and link. The app refreshes them every ~45 min, niced, and never during calls. Run `wren-news show` to see them.
- **Wisdom.** `data/wisdom.json` is linked at `~/.wren/wisdom.json` and holds:
  - 52 Stoic passages quoted verbatim, each checked against the public-domain texts: Marcus Aurelius, *Meditations*, tr. George Long (Gutenberg #15877), and Epictetus, *Enchiridion*, tr. T. W. Higginson (#45109).
  - 20 psychology findings, robust ones only, with citations and a "use it today" line.
  - 20 pieces of wordplay labelled "Wren original".
- **Delivery budget.**
  - The first unlock of the day brings a morning digest card: 3 stories and 1 thought.
  - After that, at most one nugget every 90 min, and only when you switch apps.
  - Nothing during calls, shares, dictation or writing.
  - Every unprompted surface shares one budget: one per 25 min.
  - Click a nugget to get a short, sourced brief.
  - ⌥⌘J shows "The world" and the thought of the day.
- **Spoken morning briefing.** On the first unlock between 7 and 12 h, outside calls, Wren gives a 30–45 s briefing: your day, drafts, the top story and a short Stoic line. It ends with "Shall I pin your agenda?". Answer "yes" within 90 s. Turn it off with the menu item **Spoken morning briefing**.
- **Writing assist** (menu: **Writing assist**).
  - **Detecting writing.** Wren notices writing from key timing only: 25+ keys in 20 s, in a text area. It reads no characters while you type.
  - **On a 4 s pause.** It reads the field once, locally. The text is never stored or sent.
  - **The pill.** A small pill appears beside the field only when something is concrete:
    - who you're writing to: Teams/Slack chat title → role and what they own (team.md), plus drafts mentioning them
    - a missing ask or deadline
    - team acronyms, each explained at most twice
  - **Skipped.** Password fields, secure input and password managers.
  - **Limits.** At most one pill per 8 min, and once per chat per 30 min. It never rewrites your text.
- **Stakeholder context** comes only from work artifacts (team.md, your drafts) and always shows its source. There's no mood or personality inference and no scoring of colleagues. Clicking "what are they waiting on" asks Claude to check Jira, mail and Teams.
- **Check without the UI:** `Wren --phase3-check` and `Wren --render-ui <dir>` (writes card, digest, pill and HUD PNGs).

## A living Wren (see DESIGN.md)

- **A face.** The orb has two eyes:
  - It blinks at irregular intervals and looks toward your pointer.
  - Its eyes go wide when listening, glance up while thinking, and move with its voice.
  - It squints happily when it's done, and gets sleepy at night.
  - Click it for a boop: a little squish and a soft trackpad tap.
  - None of this animates while the notch is hidden. With Reduce Motion on, it doesn't blink or follow the pointer.
- **Daylight.** Wren works out sunrise and sunset on your Mac from a coarse location, rounded to about 1 km. The location never leaves the Mac; if you deny it, Wren uses your time zone.
  - The accent follows the sun: dawn peach, day blue, golden amber, dusk rose violet, night moon blue.
  - At night the notch is a little dimmer.
- **Moments.** These are short and appear at most once per occasion, never during a call or a screen share. Hover to keep one open; click to dismiss it.
  - **Unlock after 2+ minutes away:** a greeting for the time of day and what's next. The first unlock of the day adds the quote of the day.
  - **End of day** (first unlock after your last meeting, from 17:30): how many meetings you had, how many drafts are waiting, and a closing line.
  - **Call ended:** "That's a wrap", the length, and that follow-ups will be drafted.
  - **Camera on after dark**, once a day: a pointer to macOS's own **Edge Light** (Control Center → Video Effects).
- **Quotes.** About 30 short lines on product, design and craft. When there's nothing else to show, the open notch shows the quote of the day. To add your own, put one per line in `~/.wren/quotes.txt` as `text — author`.
- **Camera awareness.** Camera use is detected through CoreMediaIO events. Camera on while a call app is open counts as a call, even if the mic check misses it.

## Lock screen: Wren Glow

macOS doesn't let apps draw on the lock screen, so Wren Glow is a screen saver instead (`saver/`, installed to `~/Library/Screen Savers`).
- **What it shows:**
  - a slow aurora in the current daylight colours
  - a large thin clock and the date
  - the quote of the day
  - a line about the rest of your day, such as "3 meetings left today · next at 15:00" (never titles or names, because anyone can see a lock screen)
  - Wren asleep and breathing
- **Cost:** the animation runs on the GPU, and the clock updates once a second.
- **Fresh data:** every time you lock, Wren rewrites `snapshot.json` inside the saver.
- **Photos:** it slowly drifts and crossfades through full-resolution photos every 45 s: the Mac's own Sonoma wallpapers plus anything you put in `~/Pictures/Wren` (re-run `saver/build.sh` after adding some). The photos are darkened at the bottom so the clock stays readable.
- **On lock:** if Wren Glow is your screen saver, Wren starts it right after the screen locks (and after "lock my screen"), so it shows over the lock screen.
- **Turn it on:**
  1. Menu → **Use Wren Glow as Screen Saver…** (or System Settings → Screen Saver → **Wren Glow**). Menu → **Preview Wren Glow** shows it now.
  2. To make it your lock screen: System Settings → Lock Screen → "Require password after screen saver begins" → **Immediately**.
  3. Optional: set "Start Screen Saver when inactive" to your liking. Pressing Ctrl+Cmd+Q locks right away.
- **Rebuild:** `saver/build.sh`.

## Meetings: automatic detection and meeting mode

- **Detection:** CoreAudio reports when any app opens the microphone, and on macOS 14.2+ which app it is.
  - Wren only reacts to Teams, Zoom, Webex, Slack, FaceTime and Discord; browsers when your calendar says a meeting is on; and Meetily.
  - Its own push-to-talk and dictation don't count.
  - A call starts after 4 s of mic use and ends 25 s after release, so muting doesn't end it.
  - The meeting is named from your calendar.
  - It's event-driven, with no polling. Check it with `Wren --meeting-check`.
- **Meeting mode:**
  - Replies appear on screen silently. To change this: Menu → **Speak replies during meetings**.
  - Chimes are muted.
  - New cards don't pop up.
  - Nothing is drawn until you hover or click. Then you see the call, how long it has run, and quiet suggestions: "Brief me", "Open items with them", "What should I raise?".
- **Background work waits for the call:**
  - The weekly knowledge refresh doesn't run during a call.
  - Debriefs wait until the call has actually ended, even if it overruns the calendar slot (up to 90 min after the scheduled end).
  - State is shared through `~/.wren/state/meeting.json`.

## Keeping the laptop cool

| Part | What it costs and how it's kept down |
|---|---|
| Wren idle | About 0.1% CPU and 0.1 energy impact (it was about 1.0). Pointer checks run at 5 Hz away from the notch and 20 Hz near it. Card updates come from a file watcher, not polling. Nothing animates at rest. There are no glow or blur layers. |
| Screen-share guard | It reads window titles through Accessibility, which round-trips into Teams and Chrome and can make them stutter. So it runs every second only during a call, every 6 s when a call app is open, and never for browsers outside calls. |
| Neural voice (`wren-tts`) | Capped at 4 CPU threads. Exits after 10 idle minutes to free about 300 MB, and reloads while you hold push-to-talk. Silent in meetings by default. |
| Pre-flight agent | Runs at `Nice 10` with low-priority disk IO. Its Claude jobs (prep, debrief, learn) start niced, so they never compete with a call. |
| Not running | screenpipe (booted out) and Peekaboo (only on demand). |

**The heaviest thing left is Meetily.** Its live transcription (Parakeet) runs during calls, and its local summary model (Qwen3.5-4B) uses the GPU for about a minute after each meeting. If that runs hot, choose **Qwen 3.5 2B (Balanced)** in Meetily's summary settings. Wren's debrief uses Claude anyway.

## Meeting pre-flight

`wren-preflight` runs every minute in the background (`~/Library/LaunchAgents/io.github.sir-ad.wren.preflight.plist`). It only works on weekdays, 08:00–20:00.

- **Agenda:** reads today's Outlook calendar through Claude (Haiku). It refreshes every 2 hours and skips declined, all-day, focus and OOO blocks.
- **Countdown:** from 15 minutes before a meeting, the notch shows "In 7 min · Title". Click it to open the Teams link.
- **Prep:** about 10 minutes before, Claude (Sonnet, **read-only** tools only) finds related Jira issues, Confluence pages, the latest Teams or mail thread, and Meetily notes from earlier related meetings. It then pushes a brief plus up to 4 cards with real links. Cards expire 30 minutes after the meeting.
- **Cost:** about $0.01 per agenda refresh and $0.15–0.25 per meeting prep, counted against your Claude plan usage. For cheaper prep, set `WREN_PREP_MODEL=haiku` in the plist's EnvironmentVariables.

Commands: `wren-preflight status`, `wren-preflight agenda --force`, `wren-preflight prep next`. Log: `~/.wren/preflight/preflight.log`.
Stop: `launchctl bootout gui/$(id -u)/io.github.sir-ad.wren.preflight`.

## Meeting debrief (trust rung 3: draft, you approve)

**Record the meeting in Meetily.** 3–45 minutes after it ends, pre-flight finds the recording (matched by time, or by title the same day). It then runs `wren-debrief`, which works in two stages.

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
- Notes go to `~/.wren/decisions.md`.
- Every approve and skip is recorded in `~/.wren/actions.log`.
- The notch can only run `wren-debrief approve|skip <id>` with a validated id. A card file can't make it run anything else.

Manual run from your own notes: `wren-debrief run --title "Meeting" --notes-file notes.txt`. List drafts: `wren-debrief list`.

## Meetily model note

Meetily's built-in summary model (Qwen3.5-4B Q4_K_M, 2,740,937,888 bytes) once stalled at 2.26 GB through the gateway. Its onboarding still marked the model "downloaded", so the truncated file broke local summaries. The fix was to resume the download with `curl -C -`, check the SHA-256 against Hugging Face's `x-linked-etag` (`00fe7986…11a4`) and swap the file in.

If it happens again, compare the file size with `curl -sIL <url> | grep x-linked-size` and resume the same way. The URL is in `~/Library/Application Support/com.meetily.ai/logs/meetily.log`.

## Atlassian connector note

Wren uses the claude.ai **Atlassian MCP** connector (`claude_ai_Atlassian_MCP`). It answers with a notice that it runs on Atlassian's deprecated `/v1/mcp` endpoint, which is removed on **2027-03-01**. Before then, remove and re-add the Atlassian connector from Claude's connector directory, or recreate a custom one at `https://mcp.atlassian.com/v2/mcp`; if your organization manages connectors, ask your admin. The other connector (`claude_ai_Atlassian`) may be refused for some accounts; it's denied in `.claude/settings.json`, so Claude doesn't waste a turn on it. If you re-add the connector and its name changes, update the tool prefixes in `.claude/settings.json` and `ATL` in `lib/wren_common.py`.

## Network note (TLS-inspecting proxies)

If your network re-signs HTTPS (a corporate gateway), Node tools such as the Claude CLI need its certificate:
- Terminals: `export NODE_EXTRA_CA_CERTS=/path/to/gateway.pem` in `~/.zshrc`
- Apps like Wren: run this after every reboot, then restart Wren:
  ```bash
  launchctl setenv NODE_EXTRA_CA_CERTS /path/to/gateway.pem
  ```
- If voice replies stop working, check `claude auth status` says `"loggedIn": true`. If it doesn't, run `claude auth login`.

## Your checklist (one time)

1. **Log in and trust this folder.** In a terminal:
   ```bash
   cd ~/Projects/wren && claude
   ```
   Accept the trust prompt. If it says you're logged out, run `/login`. Then quit.
2. **Wren:** open it from Applications. Grant **Microphone** and **Accessibility** (System Settings → Privacy & Security), then quit and reopen it.
3. **Peekaboo:** grant **Screen & System Audio Recording** and **Accessibility** to `~/.local/share/peekaboo/peekaboo`. Check with `peekaboo permissions status`.
4. **screenpipe:** start it with the privacy limits (see below). When macOS asks, grant **Screen & System Audio Recording** and **Microphone**.
   ```bash
   screenpipe-wren
   ```
   Check with `screenpipe status`. Run it in a terminal tab for now. A boot-time service can come later.
5. **Meetily:** open it, allow microphone and system audio, and download a transcription model in its settings. Record your next meeting with it.

## screenpipe background service

- Runs at login as `~/Library/LaunchAgents/io.github.sir-ad.wren.screenpipe.plist`, using a minimal app wrapper at `~/Applications/WrenScreenpipe.app`. The wrapper is needed for macOS to grant Screen Recording. Log: `~/.screenpipe/wren-agent.log`.
- **Screen only** (`--disable-audio`). screenpipe won't start without microphone access, which macOS doesn't prompt for background programs. Meetily records meetings instead.
- Status: `screenpipe status`. Stop it: `launchctl bootout gui/$(id -u)/io.github.sir-ad.wren.screenpipe`. Start it: `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/io.github.sir-ad.wren.screenpipe.plist`
- To change limits, edit the plist (the terminal script `screenpipe-wren` mirrors it), then stop and start the service.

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
launchctl bootout gui/$(id -u)/io.github.sir-ad.wren.screenpipe; rm ~/Library/LaunchAgents/io.github.sir-ad.wren.screenpipe.plist; rm -rf ~/Applications/WrenScreenpipe.app
claude mcp remove peekaboo -s user; claude mcp remove screenpipe -s user
rm -rf ~/.local/share/{peekaboo,screenpipe,screenpipe-mcp} ~/.local/bin/{peekaboo,screenpipe,screenpipe-wren} ~/.screenpipe
rm -rf /Applications/Wren.app /Applications/meetily.app "$HOME/Library/Application Support/Wren"
rm -rf ~/.local/share/wren/{tts-venv,kokoro} ~/.wren/knowledge ~/.local/bin/wren-{tts,learn,sheets}
brew uninstall whisper-cpp ffmpeg
```

## Fact-checking with Jev (optional, your own key)

Jev is **off until you add your own key**: in the welcome window (About you → Fact-checking with Jev), or in Terminal with `wren-jev key` (`wren-jev off` removes it). Wren works fully without it; where Jev would check something, Wren falls back to its on-device rules.

Jev (`api.typesafe.ai`, model `jev-latest`) answers typed questions with calibrated probabilities in about 0.5 s. It never writes text; Wren uses it to decide what *not* to show you. Code: `app/macapp/Sources/Wren/Jev.swift`. Key: `~/.config/typesafe/key` (0600, deliberately outside `~/.wren`, so voice turns can't read it). Menu toggle: **Fact-check with Jev (TypeSafe)**.

| Where | Question | Cut-off (calibrated) |
| - | - | - |
| Each meeting transcript chunk | Noul: real speech or speech-to-text garbage? | Keep at ≥ 0.6. On today's Hinglish call this dropped 11 of 12 garbage lines and kept all real ones. |
| Each meeting insight | Facts: does the knowledge base show it, and is it about what's being discussed? Actions/decisions: faithful restatement × (1 − "adds anything?"). Usefulness is used only as a floor. | Show at ≥ 0.6. True items score 0.78–0.87; invented items score 0.00–0.29. |
| Dictation polish | Noul: same meaning as what you said? | Below 0.5 it types your words instead. Faithful clean-up scored 0.95; a meaning change scored 0.01. |

What's sent: only the text being judged (transcript chunk, insight with its transcript and KB snippet, dictation before and after). If calls fail three times in a row, Jev is skipped for 10 minutes, and the checks fail open to the previous behaviour. Self-test: `Wren --jev-check`.

Meeting transcription changes:
- Meeting audio uses Whisper auto-detect. English or Hindi are accepted; any other detected language is retried as Hindi.
- Low-confidence segments are dropped.
- Chunks are cut at a pause (20–40 s) instead of every 45 s.

Local models, compared on meeting insight extraction:
- Qwen3.5-4B, warm: 1.8 s, and it returned only the one high-value fact.
- Gemma 4 E2B: 3.2 s, and it added a borderline item.

So Qwen stays. The Apple on-device typed model (`TypedBrain.swift`, runtime schemas, since the macros need full Xcode) takes over when Apple Intelligence is turned on.

### Voice commands read by Jev

If none of the strict FastActions patterns match a short request that isn't a question, `VoiceIntent.swift` sends it to Jev as one fan-out request (about 0.35 s). That request asks six things at once: the kind of request, the Mac action, the installed app, whether it asks for several things, whether it names exactly one target, and whether the object is a work item.

Code acts only above thresholds that rise with risk:
- Media, volume and dark mode: 0.85.
- Quit: 0.95, plus a single-target score of at least 0.8.
- Lock, Wi-Fi off and closing a window: 0.95, plus a work-item score under 0.3.

Numbers such as volume levels and timer minutes come from the words, in code. Anything else goes to Claude unchanged.

Examples:
- **Acts:** "fire up teams", "turn it down a notch", "go back a track", "set a 10 minute timer for tea".
- **Goes to Claude:** "start 4b gestures", "pause the deploy for ABC-4155", "quit everything except teams", "open teams and message Ken".

Each decision is logged as `voice intent: …` with all six scores. Self-test: `Wren --intent-check`.

### Pointing and clicking by voice ("click the attach button", "point at the Calendar tab")

`ScreenPointer.swift` handles these in two steps.

1. **Accessibility search.** It looks through the front window's UI tree for a control with that name: local, exact, and 0.01–0.04 s. For Electron apps it turns on `AXManualAccessibility` so their web UI shows up.
2. **Jev, only if that finds nothing.** A screenshot of the front window goes to Jev in two requests, then a zoomed look if needed:
   - First request: a Box for the target, plus "is it visible?"
   - Second request: the screenshot with that box drawn in red, and "is the red rectangle around the target?"
   - If that answer is close but not confirmed, Wren crops around the spot, asks for the Box again on the closer view, and re-checks it.

   Tested on a mock chat app:
   - Wrong boxes were never confirmed.
   - At the pointing bar (0.75), Send, attach, the error banner and Leave were found; the sidebar Calendar item wasn't.
   - "Settings gear", which isn't on that screen, was correctly reported as not there.
   - Each lookup takes 0.8–2 s.

Clicking needs a check score of 0.9; pointing needs 0.75. Anything that sends, deletes, leaves, pays, shares, approves, confirms, installs and so on is never clicked: the pointer moves there with a highlight and you click it yourself.

It never acts in password managers or while a password field has secure input. The highlight is hidden from screen sharing. Screenshots are taken only when you ask out loud, and go to TypeSafe only when the accessibility search fails. Self-test: `Wren --pointer-check <png>`.
