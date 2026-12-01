# ClaudeVoice (the Jarvis notch app): rules for coding agents

This is the Swift menu-bar and notch app. It's a separate git repo (branch `jarvis-notch`, a fork of `bernabranco/claude-voice`; **never push to `origin`** without the user asking). The project-wide rules apply here too: read `../AGENTS.md` first, then `../docs/CODING-STANDARDS.md` and `../docs/UI-UX-QUALITY.md`. `../DESIGN.md` is the design spec.

## Build and see

| Task | Command |
|---|---|
| Build | `cd ~/Projects/jarvis/claude-voice && /usr/bin/lockf -k /tmp/claude-voice-build.lock make app` |
| Install and relaunch | the same lock with `make install`, then relaunch only `/Applications/ClaudeVoice.app` (quit it by path) |
| All gates plus build | `../scripts/check --build` |
| Render the UI to a PNG | `macapp/ClaudeVoice.app/Contents/MacOS/ClaudeVoice --island-gallery --png ~/.jarvis/gallery/<task>.png --scale 2`, then open the PNG and look at it |
| Dictation eval | `… ClaudeVoice --dictation-eval <manifest.tsv>` |

It must build with no new warnings in files you touched. Install only if your task says so.

## File map (`macapp/Sources/ClaudeVoice/`, about 90 files)

| Area | Files |
|---|---|
| Entry, menu bar, turn wiring | `main.swift` (**huge**: grep, don't read) |
| Island and notch | `NotchHUD.swift` (**huge**), `Moment.swift` (live-slot ranking, `IslandState`), `IslandMetrics.swift` (sizes, `Typo`), `Home.swift`, `Pages.swift`, `Bubbles.swift`, `RightEar.swift`, `NotchRest.swift`, `Aura.swift`, `Peek.swift`, `IslandGallery.swift` |
| Design tokens | `Theme.swift`: **generated** from `../DESIGN.md` by `../bin/jarvis-design-tokens`. Never hand-edit it. |
| Character and agents | `Avatar.swift` (the visor eyes), `AgentWatch.swift` (agent cards), `AgentAsk.swift` (**approval path: don't touch**) |
| Answers on screen | `Cards.swift`, `Widgets.swift`, `Stage.swift`, `HUD.swift`, `UIRender.swift`, `Teleprompter.swift`, `LiveActivities.swift`, `DropShelf.swift` |
| Voice in and out | `AudioCore.swift` (the one audio engine), `Listener.swift`, `WakeName.swift`, `Speaker.swift`, `Silence.swift`, `WhisperServer.swift` |
| Dictation | `Dictation*.swift`, `SpokenEdits.swift`, `Writing.swift` (the spec is `DictationSpec.md`) |
| Brains and lanes | `Router.swift`, `ClaudeRunner.swift`, `LocalBrain.swift`, `TypedBrain.swift`, `QuickAnswer.swift`, `WebLane.swift`, `Jev.swift`, `FastActions.swift` |
| Context and memory | `Memory.swift` (has a generated sensitive-words block), `Ambient.swift`, `Recall.swift`, `Radar.swift`, `Persona.swift` |
| Meetings | `Meeting.swift`, `MeetingIntel.swift`, `AutoMeet.swift`, `MeetilyRecorder.swift`, `LiveCaptions.swift` |
| Mac control | `AppHands.swift` (refuses irreversible actions), `ScreenPointer.swift`, `HotKeys.swift`, `PermissionCenter.swift` |
| Muse | `Muse.swift` (big), `MuseCanvas.swift`, `MuseBloom.swift` |
| Settings | `JarvisSettings.swift` (**the one registry**), `SettingsWindow.swift` |
| Observability | `Trace.swift` (per-turn time and tokens to `~/.jarvis/jarvis.log`), `JevLog.swift`, `Spend.swift`, `Energy.swift` |

## Rules

1. **Big files: grep, never read them whole.** For `main.swift`, `NotchHUD.swift`, `Muse.swift` and `AppHands.swift`, run `grep -n` for the anchor, then `sed -n 'A,Bp'` for about 60 lines around it.
2. **New behaviour goes in a new file.** Touch `main.swift` and `NotchHUD.swift` only to wire it in (aim for under 30 changed lines).
3. **Motion:** use `enum Motion` and respect `Motion.reduce`. Nothing loops while the notch is closed or idle. No polling loops: use event sources (file watchers, distributed notifications, NSWorkspace, IOKit).
4. **Tokens only:** colours, sizes and type come from `Theme.swift` (`HUDColor`…), `IslandMetrics` and `Typo`. To add one, add it to `../DESIGN.md` and run the generator. The design lint fails on inline hex values and literal font sizes.
5. **View bodies are pure.** No `Moment.now`, file reads, sorting or mutation in `body`. Read the derived `NotchModel.island`.
6. **Settings:** any new toggle is one entry in the `JarvisSettings.swift` registry (copy a neighbour in the same section).
7. **Every control has an `accessibilityLabel`,** a hit area of at least 24 pt, and a keyboard path.
8. **New UI gets gallery tiles** for every state, and you look at the render before you call it done.
9. **Never** auto-approve, send or post anything. Never write `~/.claude/settings.json` or `~/.codex/config.toml`: print the snippet.
10. **Done** means it builds, `../scripts/check --build` passes, it's committed with your own paths (`<plan> <thread>: <title>`), and there's an entry in the active `../plans/v*-log.md`.
11. **Stuck** after 2 failed builds on the same error? Stop and write it in the log. Don't spiral.
