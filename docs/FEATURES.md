# Features: what to read and what must stay true

Before you touch a feature, find it here. Each entry lists its code, where its spec and history live, the rules that **must stay true** (each was paid for with a bug or a user complaint), and how to check it. What a feature does for the user is in `README.md` (section named in each entry). Swift paths are under `claude-voice/macapp/Sources/ClaudeVoice/`. App flags run as `ClaudeVoice --<flag>` (see `docs/TESTING.md`).

If a change breaks one of these rules on purpose, it needs the user's OK and a line in the log saying so.

## Rules every feature obeys

- **Screen share, recording and calls.** During a share (including ⌘⇧5) every surface leaves the screen: notch, cards, Stage, focus HUD, edge glow, Muse and the menu-bar icon. Speech stops. The **only** exception is the teleprompter (it stays up, hidden from capture). In a call, nothing pops up unasked and replies go silent unless the user chose otherwise. A new surface hooks into the existing share and call state; it never builds its own detector.
- **One interruption budget.** Everything unprompted (nuggets, hints, nudges, radar hints, the writing pill, moments) shares one budget: one surface per 25 focused minutes, nothing during calls, shares, dictation or writing (`DESIGN.md` → Patterns). New proactive features join it. They don't get their own.
- **Untrusted text is data** (`docs/SAFETY.md`): screen text, selected text, fields read by Accessibility, mail, chats, transcripts, pages and KB files.
- **Private by default.** No titles or names in a share, on a non-built-in display or on the lock screen. Password fields, secure input, password managers and System Settings are never read. Off-the-record (`~/.jarvis/state/private-until`) stops every writer.
- **Event-driven and idle-free** (`DESIGN.md` → Budgets). Heavy models load on demand and unload when idle.
- **Settings** are one registry entry each (`JarvisSettings.swift`), so the Settings window, `jarvis-config` and the voice agent stay in sync.

---

## Voice turn, lanes and answers
- **Code:** `main.swift` (turn wiring, grep), `Router.swift`, `LaneHint.swift`, `QuickAnswer.swift`, `FastActions.swift`, `VoiceIntent.swift`, `LocalBrain.swift`, `TypedBrain.swift`, `ClaudeRunner.swift`, `Speaker.swift`, `Persona.swift`, `Trace.swift`, `Spend.swift`; `bin/jarvis-tts`; `runtime/`.
- **Read:** README "Intelligence", "Speed, accuracy and auto-recording", "Hands-free"; `plans/v5-router.md`; `ROADMAP-v2.md` §2 (latency budget); `OPTIMIZATION-AUDIT.md`.
- **Must stay true:**
  - The cheapest capable lane answers. Instant answers (maths, time, date, saved shortcuts) never call a model. On-device answers say `ESCALATE` rather than half-answer.
  - Voice intents act only above risk-scaled Jev thresholds: media, volume and dark mode 0.85; quit 0.95 (single target ≥ 0.8); lock, Wi-Fi off and close window 0.95. Numbers come from the words, in code. Anything else goes to Claude unchanged.
  - The warm `stream-json` session is reused. Anything that changes its flags, folder or permission mode must discard and re-warm it.
  - ` ```widget ` and ` ```stage ` blocks are stripped from speech while streaming. Speech starts at the first clause.
  - Measure before and after: first word and end-of-turn times from `Trace` lines in `~/.jarvis/jarvis.log`.
- **Check:** `--warm-check`, `--intent-check`, `--quality-check`, the router eval in `macapp/eval/router/`.

## Hands-free: wake word, your voice, attention, talking over Jarvis
- **Code:** `AudioCore.swift` (the **one** audio engine), `Listener.swift`, `WakeName.swift`, `Attention.swift`, `Silence.swift`, `Gate.swift`, `LiveCaptions.swift`, `WhisperServer.swift`; `bin/jarvis-listen`.
- **Read:** README "Hands-free"; `ROADMAP-v2.md` Phase 1.
- **Must stay true:**
  - One `AVAudioEngine` for voice and ears, echo-cancelled on speakers only. The output node exists before voice processing is switched on (else CoreAudio fails with -10875). Never add a second recorder: voice processing starves it.
  - Every wake, attention utterance and talk-over is scored you / other / unsure. Jarvis's own voice must never wake or interrupt it.
  - The mic is released during calls, shares and dictation. Audio never leaves the Mac. Utterance WAVs are deleted after transcription.
  - The noise gate means no model runs in a quiet room ("Claude turns on noise: 0").
- **Check:** `--aec-probe`, `--aec-check <clip>`; talk-over and wake need a live test with a voice, so list them under Not verified otherwise.

## Dictation and writing assist
- **Code:** `Dictation*.swift`, `DictationSpec.md`, `SpokenEdits.swift`, `Writing.swift`, `HotKeys.swift`; `~/.jarvis/vocabulary.txt`, `dictation-styles.json`.
- **Read:** README "Dictation" and "Ambient intelligence" (writing assist); `plans/v5-dictation.md` (baselines, the v7 and v7r rounds).
- **Must stay true:**
  - Key-up to text stays fast (v7: p50 95 ms; v7r: +35–45 ms for the boost). Report latency and term accuracy, before and after, on the eval set.
  - Polish never changes meaning, names, numbers or tone. If the Jev "same meaning?" score is below 0.5, your raw words are typed.
  - fn chords cancel dictation, so shortcuts keep working. The clipboard is restored afterwards.
  - Writing assist reads key timing only while you type, reads the field once, locally, on a 4 s pause, and never stores, sends or rewrites it. At most one pill per 8 min, beside the field, never over it.
  - The `build.sh` signing requirement stays pinned to the bundle id, or every rebuild loses the Accessibility grant.
- **Check:** `--dictation-eval <manifest.tsv>`, `--dictation-selftest`, `--edits-check`, `--typed-check`.

## Muse (the ambient thinking canvas)
- **Code:** `Muse.swift` (big: grep), `MuseCanvas.swift`, `MuseBloom.swift`; state in `~/.jarvis/muse/` (`threads.jsonl`, `signals.jsonl`, `kept.jsonl`).
- **Read:** README "UX audit, the Jev fast lane, Hinglish and Muse"; `UX-AUDIT.md` sections "Muse" through "Muse: why it seemed broken"; `macapp/eval/muse/RESULTS.md`.
- **Must stay true:**
  - The caret mark reads the caret **position** only, never the text while you type. The draft is read once on a pause, sent to Claude (and the panel says so), and **never stored**. Only theses, idea sets, usage kinds and kept ideas are kept. **Gap (audit F09):** the privacy check also sends the last 3,500 characters to Jev on every automatic pause, which the panel doesn't say.
  - Never runs in chats or on private text. The privacy check asks about a specific person's private details, not topics (cutoff 0.4). When it blocks a run the user asked for, the bloom says so and offers "Send anyway". A silent block is a bug.
  - The panel takes the mouse only over rays, the header, the detail card or the mark. Empty space passes clicks and scrolls through to the user's text.
  - Ideas name a company, person, event, law, study or number, and a number appears only with a named source. Anything without a source is marked "check".
  - Every state has visible feedback: reading, thinking, failed (Try again), nothing sharp enough, can't read this app.
  - Haiku is the default (Sonnet invents more numbers at about 15× the cost). A prompt change is re-scored on the Muse eval before it ships.
- **Check:** `--muse-check <draft.txt>` (renders `muse.png`), the eval in `macapp/eval/muse/`, live in TextEdit for the caret mark.

## Teleprompter
- **Code:** `Teleprompter.swift`; `bin/jarvis-prompter`; script in `~/.jarvis/prompter/script.md` (mode 600).
- **Read:** README "Teleprompter in the notch".
- **Must stay true:**
  - It's the **one** surface that stays up during a share, and it's excluded from capture (shares, recordings, screenshots) by default.
  - The mic is read for loudness only, only while it's up. Nothing is recorded.
  - Its line keys (⌥⌘↑ / ⌥⌘↓ / ⌥⌘P) exist only while it's up.
  - The voice agent sets the script through `jarvis-prompter set`. It doesn't edit the file directly.
- **Check:** `--prompter-demo [--editor]` beside a running Jarvis, plus a real share to confirm it's absent from the capture.

## Notch, island and live strips
- **Code:** `NotchHUD.swift` (huge: grep), `Moment.swift` (ranking, `IslandState`), `IslandMetrics.swift`, `Home.swift`, `Pages.swift`, `Bubbles.swift`, `RightEar.swift`, `NotchRest.swift`, `Aura.swift`, `Peek.swift`, `Avatar.swift`, `LiveActivities.swift`, `NowPlayingArt.swift`, `LightCue.swift`, `EdgeGlow.swift`, `Sense.swift` (on-screen hints), `IslandGallery.swift`.
- **Read:** `DESIGN.md` (whole); `plans/v6-island.md`, `plans/v7-overhaul.md` §2–3, the `v7r` entries in `plans/v7-log.md`; README "The notch", "Live strips", "Ambient behaviour".
- **Must stay true:**
  - Invisible at rest. Hover opens on intent (a flick up, or a still hover), never on a passing pointer, and the menu extras beside the notch stay clickable.
  - One live slot per ear, by `Moment.rank`. Wing labels never truncate. A slot ends the moment its thing ends.
  - The open sheet never clips (`IslandMetrics.contentBudget`, the `ViewThatFits` steps).
  - On-screen hints read only the frontmost window's **title**, offer help on a concrete match only, and show at most once per 12 h and one per 4 min.
- **Check:** gallery render (`docs/UI-UX-QUALITY.md` §6), `NOTCH_DEMO_STEP=5 … --notch-demo`.

## Cards, widgets, the Stage, focus HUD, Command Center, drop shelf
- **Code:** `Cards.swift`, `Widgets.swift`, `Stage.swift`, `UIRender.swift`, `FocusHUD.swift`, `CommandCenter.swift`, `DropShelf.swift`, `HUD.swift`; `bin/jarvis-card`, `bin/jarvis-show`, `bin/jarvis-chart.swift`.
- **Read:** README "Widgets", "Phases 2–4", "Beyond the notch"; `DESIGN.md` → Components.
- **Must stay true:**
  - At most 3 floating cards; the oldest unpinned goes first. An empty card, widget or block isn't drawn.
  - Card links keep work hosts only (`host_ok`). Only `jarvis-debrief` creates draft cards.
  - `jarvis-show` always creates a **new** note or file (never overwrites). Data reaches AppleScript as JSON on stdin, never in script source.
  - A widget item shows on hover what a tap will do.
- **Check:** `--render-ui <dir>` (card, Stage, Command Center, focus HUD PNGs), `--phase3-check`.

## Controlling the Mac and the web
- **Code:** `AppHands.swift` and `bin/jarvis-act` (in-app actions), `ScreenPointer.swift` (point and click by voice), `FastActions.swift` and `VoiceIntent.swift` (instant commands), `bin/jarvis-do` (system actions), `bin/jarvis-run` and `Recipes.swift` (plans and saved shortcuts), `bin/jarvis-web`, `WebLane.swift` and `Jev.swift` (web), `KeepAwake.swift`, `PermissionCenter.swift`; Peekaboo as MCP `jarvis-hands` (`runtime/jarvis-mcp.json`).
- **Read:** README "System actions and memory", "Autonomy", "Fact-checking with Jev" → "Pointing and clicking by voice"; `runtime/CLAUDE.md` "What you may do"; `docs/SAFETY.md`.
- **Must stay true:**
  - **Never** press send, delete, pay, post, share, approve, confirm, install, leave or quit-everything on its own. For those, the pointer moves there with a highlight and the user clicks. Never type into password or code fields. Return only in search fields.
  - Refuse during a screen share unless the user asked (`--allow-share`). Never act in password managers or with secure input on.
  - Accessibility first (local, about 0.01–0.04 s). Screenshots only when the user asked out loud, and they go to Jev only when the Accessibility search failed. Click at a check score ≥ 0.9; point at ≥ 0.75.
  - `jarvis-act` and `jarvis-do` print what they did, or why not with the closest matches. Their output is read by the voice agent, so keep it short and exact.
  - Web runs never send, submit, pay, delete, sign in or get past a bot check unless the goal says exactly that. Page text is data. `jarvis-web` uses its own Chrome profile, never the user's.
  - Every action taken for the user is `audit()`ed to `~/.jarvis/actions.log`. A saved shortcut runs only the steps it saved.
- **Check:** `--pointer-check <png>`, `--intent-check`, `--recipe-check "<phrase>"`, `--web-check "<utterance>"`, and a dry run of the CLI you changed. Changes here need a Sonnet-or-better model and a review.

## Meetings: detection, live intelligence, pre-flight, debrief
- **Code:** `Meeting.swift`, `MeetingIntel.swift`, `AutoMeet.swift`, `MeetilyRecorder.swift`, `LiveCaptions.swift`; `bin/jarvis-preflight` (LaunchAgent, every 60 s), `bin/jarvis-debrief`, `bin/jarvis-meetily`; `~/.jarvis/state/meeting.json`.
- **Read:** README "Meetings", "Acme knowledge base and live meeting intelligence", "Meeting pre-flight", "Meeting debrief"; "Fact-checking with Jev" (transcript and insight cut-offs).
- **Must stay true:**
  - Detection is event-driven (CoreAudio, CoreMediaIO), for the known call apps only. Jarvis's own mic use never counts. A call ends 25 s after release, so mute doesn't end it.
  - The raw transcript file is deleted when the call ends, and only insights reach the day's memory log. **Not on the Mac only, today (audit F09):** each transcript chunk and the latest 6,000 characters per insight pass go to Jev (TypeSafe) while `jev.enabled` is on. Change that, or say so in the UI. Don't describe it as local.
  - **Fact insights are broken (audit F03):** `MeetingIntel.kbContext` still parses the old BM25 output of `jarvis-kb`, so every fact is rejected. Fix it with a stable `--json` output and a test.
  - Insights must be traceable: a fact names the KB file actually retrieved, and a decision or action has at least 60% of its words actually said. At most one every 4 minutes and eight per meeting.
  - Background work (prep, debrief, learn, radar) waits for the call and runs niced.
  - Debrief drafts are trust rung 3: Claude drafts read-only, and the user approves each one. The Jira call can create only that one issue or comment. Email is never sent. The notch can only run `jarvis-debrief approve|skip <id>` with a validated id.
- **Check:** `--meeting-check`, `--share-check`, `jarvis-preflight status`, `jarvis-debrief run --title … --notes-file …` on sample notes.

## Knowledge, recall and memory
- **Code:** `bin/jarvis-kb`, `bin/jarvis-recall`, `bin/jarvis-learn`, `bin/jarvis-dream` (nightly LaunchAgent), `Memory.swift`, `Recall.swift`; `~/.jarvis/knowledge/`, `~/.jarvis/memory/`.
- **Read:** README "Team & product knowledge", "System actions and memory"; `plans/v5-memory.md`; `docs/SAFETY.md` (memory gate).
- **Must stay true:**
  - Search says up front whether anything answers. A near miss is reported as "not covered", never passed off as an answer.
  - Every recall hit is cited (source, title, time).
  - Only `jarvis-learn` writes `knowledge/`. Memory takes the user's own words only, through the deterministic gate and the shared sensitive list, under a lock with atomic replace. Newest facts win the size budget. **Gaps (audit F04, F07):** `jarvis-do remember` bypasses the gate and lock, and the 03:30 dream reads "today" instead of the day that just ended, so it has never improved memory.
  - `.env` files are never read.
- **Check:** the KB eval in `macapp/eval/kb/`; `tests/s1_safety_test.py` for memory and dream.

## Radar, news, nuggets, nudges, briefing
- **Code:** `bin/jarvis-radar`, `bin/jarvis-news`, `Radar.swift`, `Nuggets.swift`, `Nudges.swift`, `Briefing.swift`, `Ambient.swift`; `data/wisdom.json`.
- **Read:** README "Radar", "Ambient intelligence", "Hands-free" → proactive nudges; `OPTIMIZATION-AUDIT.md` §9 (news clustering).
- **Must stay true:**
  - Radar reads read-only with an explicit tool list, keeps a source link and a verbatim quote per signal, holds work facts only (no mood, personality or judgements about people), and expires items after 14 days.
  - News is neutral, names the outlets and the age, and drops a rewrite that adds a name or number not in the sources.
  - Wisdom quotes are verbatim, with the book and section. Jarvis's own jokes are labelled as his.
  - Everything here spends the shared interruption budget. Nothing runs during calls, and work runs niced.
- **Check:** `--nudge-check`, `--phase3-check`, `jarvis-radar show`, `jarvis-news show`, the news eval in `macapp/eval/news/`.

## Agents in the notch (your other coding agents)
- **Code:** `bin/jarvis-agent` (Claude Code and Codex hooks), `AgentWatch.swift`, `AgentAsk.swift` (**the approval path: don't touch without an explicit task**); `~/.jarvis/state/agents.json`.
- **Read:** `plans/review-haiku-code.md` (H3, M8–M10, M13), `plans/v7-overhaul.md` §3.2.
- **Must stay true:**
  - The hook writes state first, within its time budget, and enriches later. `tests/s1_hook_bench.py` guards this.
  - Command lines are redacted before they reach `agents.json` or the screen. Jarvis's own internal `claude -p` runs never show up as agents.
  - Rows keep a stable order (state rank, then start time), so they don't jump on every tool call.
  - Hook config is printed for the user to paste (`jarvis-agent install-snippet`), never written into `~/.claude/settings.json`.
- **Check:** `/usr/bin/python3 tests/s1_hook_bench.py`, gallery tiles for the agent rows.

## Lock screen (Jarvis Glow), moments, daylight
- **Code:** `saver/` (`JarvisGlow.swift`, `build.sh`), `Moment.swift`, `Avatar.swift`, `Energy.swift`, `SystemCues.swift`.
- **Read:** README "Lock screen", "A living Jarvis"; `DESIGN.md` → Moments, Character.
- **Must stay true:**
  - The lock screen shows counts and times only, never titles or names. While locked, Jarvis answers only the time, the date, maths and small talk, and only for a verified voice.
  - Location is coarse (about 1 km), is used only to compute sunrise and sunset on the Mac, and never leaves it.
  - Each moment happens at most once per occasion, never in a call or a share. No mouth, limbs or speech bubbles on the reactor.
- **Check:** `saver/build.sh`, then Menu → Preview Jarvis Glow; gallery tiles for the avatar moods.

## Settings, permissions, packaging
- **Code:** `JarvisSettings.swift`, `SettingsWindow.swift`, `bin/jarvis-config`, `PermissionCenter.swift`, `FirstRun.swift`, `packaging/`.
- **Read:** README "Settings"; `packaging/INSTALL.md`; `docs/decisions/0001-voice-runtime-workspace.md`.
- **Must stay true:**
  - One registry. Guarded settings (`locked`, `offOnly`) can't be changed by the voice agent.
  - Permission checks never prompt as a side effect. "Grant everything" is the one place that asks.
  - Packaging ships `runtime/CLAUDE.md` as the workspace prompt, never the root coding guide, and fails if author paths remain.
  - Installers are safe to run twice, and `uninstall.sh` removes what `install.sh` added.
- **Check:** `--settings-only`, `--permissions-probe`, `packaging/build.sh` and then inspect `dist/`.
