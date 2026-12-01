# UI and UX quality

`DESIGN.md` is the spec: tokens, character, surfaces, components, patterns, accessibility and budgets. This doc is the **process** that gets work up to it. When the two disagree, `DESIGN.md` wins. Fix this doc, or raise it under "asks:".

The user's verdict that started v7 was that "the UI isn't good enough". Plain, untested and unseen UI is what we're fixing. Every surface should feel calm, precise and alive only when something is happening.

## 1. Before you draw anything

- [ ] Read `DESIGN.md` → Overview, Character, the spec for the component you're touching, and Patterns.
- [ ] Is it a new surface? It needs a row in `DESIGN.md` → Surfaces first. If it's a new component, write its spec (states included) before the code.
- [ ] Does it appear unasked? Then it spends the **interruption budget**: one surface per 25 focused minutes, and nothing during calls, shares, dictation or writing.
- [ ] Is it in the closed notch? It competes in the **live-slot ranking** (`Moment.rank`). Decide its priority; don't invent a new slot.

## 2. Build it from tokens

- Every number comes from a token: `IslandMetrics`, `Typo`, `Motion`, `HUDColor`, `HUDInk`, `HUDSpace` or `HUDRadius`. If a token is missing, add it to `DESIGN.md`, then run `bin/jarvis-design-tokens`.
- **One accent at a time.** Hue means state: amber means it needs you, mint means done, coral means listening or error, ion means Jarvis or thinking, violet means memory. Don't decorate with colour.
- Type is SF Pro Rounded on the `Typo` scale. Nothing is under 10 pt or below 0.5 ink. Numbers use `.monospacedDigit()` and `.contentTransition(.numericText())`.
- Glass only comes from the one `Glass` component. Don't stack glows, use gradient text or fake translucency.
- Lead every open state with the hero row.

## 3. Design every state

A component isn't done until each of these has been designed and rendered:

| State | Check |
|---|---|
| Empty | One quiet line saying what would be here and how it gets here, or nothing drawn at all |
| One item | The common case looks right |
| Many | Overflow is designed ("+N more"), not clipped |
| Long text | Truncation follows the rule for that component (wing labels never truncate) |
| Screen share or external display | Counts only, never titles or names |
| Reduce Motion | Springs become 0.12–0.18 s fades, and nothing follows or loops |
| Glow style and Mono | State colour still reads in Mono ("needs you" stays warm) |
| Error | One line in the butler's voice saying what happened and what's next |
| Narrow screen or no notch | Only the left ear shows, or the RestLine takes over |

## 4. Motion

- Use `Motion` tokens only. Springs are interruptible; don't chain timed sequences. Nothing runs longer than 2 s.
- **Idle is static.** No `TimelineView`, timer or loop while nothing is happening or the notch is closed. Animate on change, not on a clock.
- Respect `Motion.reduce` everywhere you animate.

## 5. Words

Follow `DESIGN.md` → UI copy:
- Sentence case. Never all caps (the lint catches `.uppercased()`).
- Buttons name the outcome with a verb: "Send to Tara", not "OK".
- Say what will happen before anything leaves the Mac.
- Write the 24-hour clock, "34 min", "3 min ago" and digits for counts. Separate facts with ` · `.
- Errors, empty states and confirmations follow their patterns, in the butler's voice: calm, precise, a little dry, never servile, never blaming.

The **spoken** answers have their own rules in `runtime/CLAUDE.md`: lead with the answer, keep it under about 30 words, use no markdown, and put any structure in a widget.

## 6. See it before you ship it

You can't judge UI from code. After each meaningful change:

1. Build (`scripts/check --build`).
2. Render the gallery: `claude-voice/macapp/ClaudeVoice.app/Contents/MacOS/ClaudeVoice --island-gallery --png ~/.jarvis/gallery/<task>-after.png --scale 2`.
3. **Open the PNG and look at it.** Check alignment, spacing rhythm, contrast, truncation, every state tile, and the 1× legibility of small marks.
4. Iterate until it's right. Keep a `-before.png` for comparison.
5. Put the final render's path in your log entry.

New components get a tile in `IslandGallery.swift`, for every state in section 3. Motion can only be judged from frames, so list animations under **Not verified** unless you watched them live.

## 7. Accessibility contract (from `DESIGN.md`)

- [ ] Every control has an `accessibilityLabel`, and icon-only buttons name the action. `.help` isn't a label.
- [ ] Text ink is at least 0.5 on black. Accent text is at least 5.5:1 (`bin/jarvis-design-tokens --contrast`).
- [ ] Hit areas are at least 24 pt (`HUDSpace.hitMin`).
- [ ] There's a keyboard path for every notch action: open, move, act (⏎), edit (E), skip (⌫), close (⎋). Focus is visible.
- [ ] Sound is never the only signal.
- [ ] Reduce Motion and Reduce Transparency are honoured.

For a full audit, run the `design:accessibility-review` skill, or `impeccable` in audit mode.

## 8. Ship

- [ ] `scripts/check` passes, so there are no new design-lint violations. If you fixed baselined ones, run `bin/jarvis-design-lint --update-baseline` (the baseline only shrinks).
- [ ] `DESIGN.md` is updated for new tokens, components or patterns, with a change-log line (`- **YYYY-MM-DD · <plan>.** …`).
- [ ] The log entry has the gallery path, a before and after, and what wasn't seen moving.

## Anti-patterns we've already paid for

These come from `plans/review-haiku-code.md` and the audits. Don't reintroduce them.

- `Moment.now` (or any sorting or file read) inside a view body or a 40 Hz pointer poll.
- A permanent `TimelineView` at 15 fps for a 0.6 pt bob.
- Literal `.system(size:)` fonts and inline colours that re-declare tokens.
- A centred stroke used as an "inner" key-line. Draw inner strokes inside the shape.
- Rows that sort by last-event time, so the layout jumps on every tool call. Sort by stable keys.
- Invisible views that still take clicks (use `.allowsHitTesting(false)`).
- "Done" in the log when the feature was never rendered or wired.
