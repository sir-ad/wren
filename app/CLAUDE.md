# Jarvis macOS app: executor notes

Scope: this is the Swift menu-bar/notch app. Ignore the voice-mode `../CLAUDE.md` (it's for spoken answers, not coding).

## Build
`cd ~/Projects/jarvis/claude-voice && make app`. It must compile with no new warnings in files you touched. Install only if your card says so (`make install`).

## File map (`macapp/Sources/ClaudeVoice/`)
- `NotchHUD.swift` (2413 lines): notch island. Holds `enum Motion` (~line 1249) and the private colour constants (`ion`, `coral`, `amber`, `violet`, `mint`).
- `main.swift` (3794 lines): app entry, menu bar, turn wiring.
- `LiveActivities.swift`: small live things the notch carries.
- `Theme.swift`: GENERATED from `jarvis/DESIGN.md` by `bin/jarvis-design-tokens`. Never hand-edit.
- `JarvisSettings.swift`: the one settings registry (`jarvis-config` reads it).
- `Cards.swift`: floating answer cards.
- `Widgets.swift`: generative UI widgets from Claude's answers.
- `Stage.swift`: holographic explanation panel.
- `Speaker.swift`: queued text-to-speech.
- `Memory.swift`: local plain-text memory.
- `Muse.swift` (1700 lines): thinking partner at the cursor.
- `MeetingIntel.swift` / `Meeting.swift`: meeting detection and live intelligence.
- `PermissionCenter.swift`: macOS permission checks.
- `HotKeys.swift`: global shortcuts (Carbon).
- `AudioCore.swift`: the single audio engine.
- `AppHands.swift` (1162 lines): local app control.

## Rules
1. **Big files: grep, never read whole.** For `NotchHUD.swift` and `main.swift`, run `grep -n` to find the anchor, then `sed -n 'A,Bp'` for about 60 lines around it.
2. **New behaviour goes in a new file.** Touch `NotchHUD.swift` / `main.swift` only to wire it in (aim for under 30 changed lines there).
3. **Motion:** use `enum Motion` and respect `Motion.reduce`. Nothing loops while the notch is closed. No polling loops; use event sources (file watchers, distributed notifications, NSWorkspace, IOKit).
4. **Colours:** use the existing tokens. Move what you need into `Theme.swift` via the generator; don't add new hex values inline.
5. **Settings:** any new toggle goes in the `JarvisSettings.swift` registry (copy an entry in the same section).
6. **Never** auto-approve, send or post anything. Never write to `~/.claude/settings.json` or `~/.codex/config.toml`: print the snippet and let the user paste it.
7. **Design rules:** `jarvis/DESIGN.md`, sections Motion, Patterns, Live-slot priority.
8. **Done** = builds, card checks pass, and one commit per repo touched (`v4 T<n>: <title>`). Then append the entry to `jarvis/plans/v4-log.md`.
9. Stuck after 2 failed builds on the same error? Stop and write it in the log. Don't spiral.
