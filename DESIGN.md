# Jarvis: design

The notch is Jarvis's only face. It's a calm companion that lives in the dark notch, shares the light of your day, notices, greets, and steps back. It isn't a toy and it isn't a dashboard.

## Mode
**Operate**, inside a pinned world: the user asked for a "super advanced Jarvis", a holographic heads-up display (HUD). Every use stays quick and certain. Personality shows where it's earned: waking, greeting, finishing.

## HUD language (pinned by the brief)
- **Reactor.** This is the identity.
  - Parts: a luminous core holding the eyes, a 10-segment ring, a hairline inner ring, and 48 outer ticks.
  - The ticks become a live radial spectrum while audio flows.
  - Two counter-rotating arcs orbit while Jarvis works.
  - When the panel opens, the rings draw in over 0.7 s.
  - Sizes: 24 pt in the compact strip, 52 pt in the hero row.
- **Hero row.** Every open state leads with it: reactor, then title (your question, a greeting, "In a call"), then a status line in the accent with tabular figures.
- **Trace.** While Jarvis works, every step this turn is listed: finished steps are ticked, and the current one has a ring and a shimmer.
- **Wordmark.** "JARVIS", bold 10.5 pt with 3.2 pt tracking, in the accent, in the left ear when open. A live clock sits in the right ear at rest.
- **Rule.** A hairline divider with a short accent tick at its left.
- **Power-on.** One scan line sweeps down when the panel opens. This is the authored moment.
- **Light is the material.** The accent hairline sits at 22%, and the core emits a soft glow. There's no glass and no blur.

## World
- **Material:** pure black, continuous with the hardware notch. No glass, blur, gradient text or glow layers.
- **Shape:** the notch silhouette, with concave top ears and rounded bottom corners. Closed radii are 6 / 14, open 19 / 24. Content stays clear of the ears (padding = top radius + 14).
- **Light:** one accent at a time, taken from where the sun is at your location:

  | Phase | When | Accent |
  |---|---|---|
  | dawn | sunrise ± 45 min | peach `#FFB88C` |
  | day | | ion `#6BD6FF` |
  | golden | the hour before sunset | amber `#FFB35C` |
  | dusk | until 45 min after sunset | rose violet `#DB8CF2` |
  | night | | moon `#8C9EFF` |

  At night, text drops to 82% brightness. State colours override the phase accent: listening coral `#FF6B5C`, dictation mint `#73E69E`, attention amber `#FFBD4D`, in call system green `#26CC41`.
- **Type:** SF Pro for interface text, 11–14.5 pt; medium weight or heavier for labels; sentence case; no eyebrows. Quotes are the one exception: New York (serif) italic, so they read as a voice and not as UI.
- **Character:** the reactor's core has two eyes and nothing else.
  - **Idle:** blinks every 3–7 s.
  - **Hover:** looks toward your pointer.
  - **Listening:** eyes wide.
  - **Thinking:** eyes look up and to the side.
  - **Speaking:** eyes ride the voice level.
  - **Done:** a happy squint.
  - **Needs you:** eyes wide, with a slight tilt.
  - **Night, at rest:** sleepy half-lids.
  - **Click:** a "boop" (a quick squish and a soft haptic).
  - No mouth, no limbs, no speech bubbles.

## Voice
- Kokoro "George" (British male) by default. The persona is a butler who runs your working life: calm, precise, dry understatement, never servile.
- The sound chain is a 110 Hz high-pass, a +3.5 dB presence lift at 3.2 kHz, a −1.5 dB low shelf at 220 Hz, and 7% small-room reverb. Toggle it with the `voiceFX` default.
- Earcons are synthesised sine tones with a soft octave: listen (740 → 1110 Hz), done (988 → 1319 Hz), pop (880 Hz), error (392 → 294 Hz).

## Motion
- The authored moment: the island grows out of the notch while the eyes open.
- Open `spring(0.44, 0.86)`; close `spring(0.32, 0.95)`, faster than open; state changes `spring(0.3, 0.9)`.
- **Reduce Motion:** fades of 0.12–0.18 s. The eyes stop following the pointer and stop blinking.
- Nothing animates while the notch is closed. Loops run only while visible.

## Moments (each at most once per occasion, never in a call or a share, 7 s, hover holds)
- **Unlock after 2+ minutes away:**
  - A greeting for the time of day, plus what's next.
  - The first unlock of the day also gets the quote of the day.
- **Call ended:** "That's a wrap", the duration, and that follow-ups will be drafted.
- **End of day** (the first time you unlock after your last meeting, from 17:30): how many meetings you had and how many drafts are waiting.
- **Camera on in low light** (after sunset or before sunrise), once a day: a pointer to Edge Light (Control Center → Video Effects).

## Lock screen
- macOS doesn't let apps draw on the lock screen. **Jarvis Glow** is a screen saver that becomes the lock screen when "Require password after screen saver" is set to Immediately.
- **Content:** a slow aurora in the phase colours, a large thin clock, the date, the quote of the day and Jarvis asleep.
- **Privacy:** at most a count ("3 meetings left · next at 15:00"). Never titles or names, because anyone can see a lock screen.

## Never
- Anything drawn during a screen share or a call unless you reach for it.
- Sound without the user's choice.
- Location leaving the Mac. Coordinates are only used to compute sunrise and sunset locally.


## Ambient information (Phase 3)
- **Calm by budget, not by luck.** There is one shared budget for anything unprompted: one surface per 25 focused minutes. Nuggets wait for a natural breakpoint (an app switch) and at most one comes every 90 min. Nothing appears during calls, shares, dictation or writing bursts.
- **Peripheral first.** Nuggets use the notch hint strip (7 s). The writing pill sits beside the field, never over it, and leaves when you type again or after 10 s unless hovered. The morning digest is the only card that arrives unasked, once a day.
- **Truth over flourish.** News lines are neutral and carry outlets and age. Quotes are verbatim with book and section. Findings carry citations. Jarvis's own jokes are labelled as his.
- **People are not data points.** Stakeholder context covers roles, ownership and open work, with the source shown. There's no sentiment, personality or scoring.
