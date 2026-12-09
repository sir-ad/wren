---
version: alpha
name: Wren
description: >-
  A calm companion that lives in the MacBook notch: a dark, quiet room with one
  light in it. Warm ink on black, hairlines instead of shadows, one teal accent,
  a serif voice for brand moments, and a reactor with eyes.
  Tokens below generate app/macapp/Sources/Wren/Theme.swift via
  bin/wren-design-tokens. Sizes are macOS points (written px for the spec).

colors:
  # The spec requires a primary. For Wren it's the brand teal, ion.
  primary: "{colors.ion}"
  ion: "#59DCDD"          # brand teal: day accent, focus, approve
  mint: "#73E69E"         # dictation
  amber: "#FFBD4D"        # attention, needs you, failed card
  coral: "#FF6B5C"        # listening
  call-green: "#26CC41"   # in a call (system green)
  violet: "#B394FF"       # artifact cards
  phase:
    dawn: "#FFB88C"       # peach, sunrise ± 45 min
    day: "{colors.ion}"
    golden: "#FFB35C"     # amber, the hour before sunset
    dusk: "#DB8CF2"       # rose violet, until 45 min after sunset
    night: "#8C9EFF"      # moon
  state:
    listening: "{colors.coral}"
    dictation: "{colors.mint}"
    attention: "{colors.amber}"
    in-call: "{colors.call-green}"
  ink:                    # warm text on black; one base, three levels; 0.5 is the floor
    primary: "rgba(242, 238, 232, 0.92)"
    secondary: "rgba(242, 238, 232, 0.62)"
    tertiary: "rgba(242, 238, 232, 0.5)"
  line:                   # hairlines: structure without shadow
    subtle: "rgba(242, 238, 232, 0.08)"
    strong: "rgba(242, 238, 232, 0.14)"

typography:
  caption:
    fontFamily: SF Pro
    fontSize: 10.5px
    fontWeight: 500
  footnote:
    fontFamily: SF Pro
    fontSize: 11.5px
    fontWeight: 500
  body:
    fontFamily: SF Pro
    fontSize: 12.5px
    fontWeight: 400
  callout:
    fontFamily: SF Pro
    fontSize: 13.5px
    fontWeight: 400
  title:
    fontFamily: SF Pro
    fontSize: 15px
    fontWeight: 600
  hero:
    fontFamily: New York
    fontSize: 20px
    fontWeight: 600
  display:
    fontFamily: New York
    fontSize: 30px
    fontWeight: 400
  display-large:
    fontFamily: New York
    fontSize: 40px
    fontWeight: 300
  brand:
    wordmark:
      text: wren
      fontFamily: New York
      fontSize: 13.5px
      fontWeight: 600
      letterSpacing: 0px
    quote:
      fontFamily: New York
      fontSize: 13.5px
      fontWeight: 400

rounded:
  sm: 8px
  md: 12px
  lg: 18px
  xl: 26px
  notch:
    closed-top: 6px
    closed-bottom: 14px
    open-top: 19px
    open-bottom: 24px

spacing:
  xs: 4px
  sm: 8px
  md: 12px
  lg: 16px
  xl: 24px
  ear-inset: 14px          # content padding = notch top radius + ear-inset
  hit-min: 24px            # smallest hit area for any control

motion:
  # Responsive family: springs, interruptible. Defined once, in `enum Motion`
  # (NotchHUD.swift). bin/wren-design-tokens checks the code matches.
  open:
    duration: 420ms
    timingFunction: "spring(response: 0.42, dampingFraction: 0.80)"
    reducedDuration: 150ms
  close:
    duration: 450ms
    timingFunction: "spring(response: 0.45, dampingFraction: 1.0)"
    reducedDuration: 150ms
  state:
    duration: 300ms
    timingFunction: "spring(response: 0.3, dampingFraction: 0.9)"
    reducedDuration: 120ms
  interactive:
    duration: 380ms
    timingFunction: "spring(response: 0.38, dampingFraction: 0.80)"
    reducedDuration: 150ms
  content:
    duration: 350ms
    timingFunction: ease-in-out
  content-in:
    duration: 220ms
    delay: 60ms
    timingFunction: ease-out
  hover:
    duration: 120ms
    timingFunction: ease-out
  # Ambient family: authored moments, never while the notch is closed.
  ring-draw-in:
    duration: 700ms
    timingFunction: ease-out
  scan-sweep:
    duration: 750ms
    timingFunction: ease-out
  moment-hold:
    duration: 7000ms
    timingFunction: linear

components:
  hero-row:
    typography: "{typography.title}"
    textColor: "{colors.ink.primary}"
    size: 52px
  hero-row-quiet:
    typography: "{typography.callout}"
    textColor: "{colors.ink.tertiary}"
    size: 40px
  hero-row-status:
    typography: "{typography.footnote}"
    textColor: "{colors.primary}"
  trace-step:
    typography: "{typography.body}"
    textColor: "{colors.ink.tertiary}"
  trace-step-current:
    typography: "{typography.body}"
    textColor: "{colors.ink.primary}"
  card:
    rounded: "{rounded.lg}"
    padding: "{spacing.lg}"
    width: 380px
  card-title:
    typography: "{typography.body}"
    textColor: "{colors.ink.primary}"
  card-body:
    typography: "{typography.callout}"
    textColor: "{colors.ink.primary}"
  widget:
    rounded: "{rounded.md}"
    padding: "{spacing.md}"
    typography: "{typography.body}"
  widget-stat:
    typography: "{typography.display}"
    textColor: "{colors.ink.primary}"
  chip:
    typography: "{typography.caption}"
    textColor: "{colors.ink.secondary}"
    padding: "{spacing.xs}"
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "#000000D9"
    typography: "{typography.footnote}"
  button-secondary:
    backgroundColor: "rgba(255, 255, 255, 0.09)"
    textColor: "{colors.ink.secondary}"
    typography: "{typography.footnote}"
  icon-button:
    size: "{spacing.hit-min}"
    textColor: "{colors.ink.tertiary}"
  row:
    typography: "{typography.body}"
    textColor: "{colors.ink.primary}"
    height: 28px
  panel:
    rounded: "{rounded.xl}"
    padding: "{spacing.xl}"
  stage-block:
    rounded: "{rounded.md}"
    padding: "{spacing.lg}"
    typography: "{typography.body}"
---

# Wren: design

The notch is Wren's only face. It's a calm companion that lives in the dark notch, shares the light of your day, notices, greets, and steps back. It isn't a toy and it isn't a dashboard.

**How to read this file.** The YAML above is normative: it generates `Theme.swift` (`HUDColor`, `HUDInk`, `HUDType`, `HUDRadius`, `HUDSpace`). The prose says when and why. Prose names tokens, not hex. If you need a value that isn't a token, add the token here first, run `bin/wren-design-tokens`, then use it. `bin/wren-design-lint` keeps every session on this one system.

## Overview

### Mode
**Operate**, inside a pinned world: the user asked for a "super advanced Wren", a holographic heads-up display (HUD). Every use stays quick and certain. Personality shows where it's earned: waking, greeting, finishing.

### Principles
- **Calm companion.** It notices, greets and steps back. It is never a toy and never a dashboard.
- **Light on dark glass.** The identity is light (the reactor, the accent hairline, the core's glow). Glass is only the dark backdrop the light sits on and never carries the identity.
- **One accent at a time**, taken from where the sun is (see Colors).
- **Sure before speaking.** Wren acts only when it's confident you meant it. Noise is dropped silently and logged with the reason. Silence is a feature.
- **Clear the queue.** Anything Wren makes for you to approve must be cheaper to clear than to ignore. The approval queue is under 3 at end of day.
- **Idle is free.** At rest nothing animates, nothing polls, nothing loads. See Budgets.

### HUD language (pinned by the brief)
- **Reactor.** This is the identity.
  - Parts: a luminous core holding the eyes, a 10-segment ring, a hairline inner ring, and 48 outer ticks.
  - **The light is a shader** (`ReactorLight`, `ReactorLight.swift`): the core, the glow it emits and a halo ring under the segments, drawn by the GPU. It ignites over 0.7 s, breathes every 4 s at rest, swells with the voice, bands drift faster while Wren works, and it dims at night. The rings, ticks and eyes stay vector, on top. The website draws the same light from `shaders/reactor.wgsl`; the Metal source is its twin, so change both together. The welcome orb is the light on its own.
  - The ticks become a live radial spectrum while audio flows.
  - Two counter-rotating arcs orbit while Wren works.
  - When the panel opens, the rings draw in over `motion.ring-draw-in` (0.7 s).
  - Sizes: 24 pt in the compact strip, 52 pt in the hero row (40 pt when the hero row is quiet).
- **Hero row.** Every open state leads with it: reactor, then title (your question, a greeting, "In a call"), then a status line in the accent with tabular figures. See Components → HeroRow.
- **Trace.** While Wren works, every step this turn is listed: finished steps are ticked, and the current one has a ring and a shimmer. See Components → Trace.
- **Wordmark.** "wren", lowercase, in the serif voice: `typography.brand.wordmark` (New York semibold 13.5 pt, no tracking), in the accent, in the left ear when open. Every surface draws it with the one `Wordmark` view (`HUD.swift`); nothing sets the name by hand. A live clock sits in the right ear at rest.
- **Rule.** `HUDRule`: a hairline divider with a short accent tick at its left.
- **Power-on.** One scan line (`ScanSweep`) sweeps down when the panel opens. This is the authored moment.
- **Light on dark glass.** The accent hairline sits at 22%, and the core emits a soft glow. Glass is only the dark backdrop the light sits on (see Elevation & Depth); it never carries the identity.

## Character

The reactor's core has two eyes and nothing else (`Eyes` in `NotchHUD.swift`).

| State | Eyes |
|---|---|
| Idle | Blinks every 3–7 s |
| Hover | Looks toward your pointer |
| Listening | Eyes wide |
| Thinking | Eyes look up and to the side |
| Speaking | Eyes ride the voice level |
| Done | A happy squint |
| Needs you | Eyes wide, with a slight tilt |
| Night, at rest | Sleepy half-lids |
| Click | A "boop": a quick squish and a soft haptic |
| Private mode | The reactor wears a visible sign for as long as it lasts (plan §7) |

- No mouth, no limbs, no speech bubbles.
- **Reduce Motion:** the eyes stop following the pointer and stop blinking.
- The eyes are part of the reactor; never draw eyes anywhere else.

## Surfaces

Every pixel Wren draws belongs to one of these. A new surface needs a row here first, and the count goes down, not up. Target set from plan §5.4 (six surfaces).

| Surface | Job | When it appears | How it leaves | Priority |
|---|---|---|---|---|
| **Notch** (with cards and the queue) | Glance, intent, approvals | Always present; opens on hover intent (dwell + direction), drag, hotkey or voice | Pointer leaves, ⎋, or the turn ends; cards close or pin | 1 |
| **Room** (⌥⌘K) | Work with Wren: conversation, Stage, today, radar, memory | You open it | ⎋ or ⌥⌘K | 2 |
| **At the caret** (Muse, writing pill) | Help where you're typing | A writing pause in a text field | You type again, or after 10 s unless hovered | 3 |
| **Teleprompter** | Read a script on camera | You open it | You close it; always hidden from shares | 4 |
| **Ambient** (edge glow, lock screen) | Presence without words | Edge glow during listening; Wren Glow as the screen saver | With the state that caused it | 5 |
| **Settings** | Configure | You open it | You close it | — |
| **Touch Bar** (`TouchBarStrip.swift`; Touch Bar Macs only, off-screen) | Wren's state at a glance; one tap for the app in front (`ContextActions.swift`) | The Wren key is always in the Control Strip (coral listening, ion thinking or speaking, amber when an agent waits); the bar when you tap it | ✕ or the Wren key | — |

**Transition (today → target).** Done in v8.8: ⌥⌘J opens the Room (the Focus HUD's code stays one release, with no way in), and while the Room is open a new scene shows only in its centre; "show the stage" opens the Room. With the Room closed, a scene still unfolds from the notch on its own: opening a 1240 pt window mid-answer would take focus from your work. Permissions is a sheet of Settings. Captions belong to the notch. Until each move lands, the old surface follows this file's rules.

### Lock screen (Ambient)
- macOS doesn't let apps draw on the lock screen. **Wren Glow** is a screen saver that becomes the lock screen when "Require password after screen saver" is set to Immediately.
- **Content:** a slow aurora in the phase colours, a large thin clock (`HUDType.displayLarge`), the date, the quote of the day and Wren asleep.
- **Privacy:** at most a count ("3 meetings left · next at 15:00"). Never titles or names, because anyone can see a lock screen.

## Colors

One accent at a time, taken from where the sun is at your location. Tokens: `HUDColor.Phase.*`.

| Phase | When | Token | Name |
|---|---|---|---|
| dawn | sunrise ± 45 min | `HUDColor.Phase.dawn` | peach |
| day | | `HUDColor.Phase.day` (= `HUDColor.ion`) | ion |
| golden | the hour before sunset | `HUDColor.Phase.golden` | amber |
| dusk | until 45 min after sunset | `HUDColor.Phase.dusk` | rose violet |
| night | | `HUDColor.Phase.night` | moon |

- **State colours override the phase accent:** listening `HUDColor.State.listening` (coral), dictation `HUDColor.State.dictation` (mint), attention `HUDColor.State.attention` (amber), in a call `HUDColor.State.inCall` (system green). `HUDColor.violet` tints artifact cards only.
- **Ink** is one warm off-white (`HUDInk.base`, #F2EEE8) on black at three levels: `HUDInk.primary` (0.92), `HUDInk.secondary` (0.62), `HUDInk.tertiary` (0.5). 0.5 is the floor for any text. Fills (`IslandMetrics.fill1/2/3`) are the same ink at 6 / 10 / 16 %.
- **Hairlines** give structure instead of shadow: `HUDColor.Line.subtle` (8 %) around every row and card (`.islandSurface()`), `HUDColor.Line.strong` (14 %) for dividers that must read. They are decorative and never carry meaning alone.
- **At night**, text drops to 82% brightness, but never below the floor: use `HUDInk.night(level)` (= max(level × 0.82, 0.5)).
- Location never leaves the Mac. Coordinates are only used to compute sunrise and sunset locally.

### Contrast (WCAG 2.x, on black)

Computed by `bin/wren-design-tokens --contrast`. AA needs 4.5:1 for text, 3:1 for large text and UI.

| Token | Ratio | At 0.85 opacity (status line) | Verdict |
|---|---|---|---|
| `HUDInk.primary` 0.92 | 15.2 | | AAA |
| `HUDInk.secondary` 0.62 | 6.9 | | AA |
| `HUDInk.tertiary` 0.5 | 4.7 | | AA |
| tertiary × 0.82 at night | 3.8 | | **Fails**: hence the `HUDInk.night` floor |
| ion / day (brand teal) | 12.7 | 9.1 | AAA |
| mint | 13.5 | 9.7 | AAA |
| amber | 12.6 | 9.1 | AAA |
| coral | 7.5 | 5.6 | AAA / AA |
| call-green | 9.8 | 7.1 | AAA |
| violet | 8.6 | 6.3 | AAA / AA |
| dawn | 12.5 | 9.0 | AAA |
| golden | 11.9 | 8.6 | AAA |
| dusk | 9.1 | 6.6 | AAA / AA |
| night | 8.5 | 6.2 | AAA / AA |

Ratios hold on black (the notch and the solid surfaces). On glass they depend on what's behind: the `.hudWindow` material plus the scrim keeps the backdrop near black, but with a white wallpaper behind a 42% scrim, even primary ink would fall under 3:1 without the material. So glass always carries its scrim (Elevation & Depth), and tertiary ink is never the only carrier of essential information on glass.

## Typography

SF Pro for interface text, on one scale: `HUDType` (use `.font(.hud(.body, .medium))`).

| Token | Size | Default weight | Use |
|---|---|---|---|
| `caption` | 10.5 | medium | chips, readouts, timestamps |
| `footnote` | 11.5 | medium | status lines, buttons, secondary rows |
| `body` | 12.5 | regular | rows, trace steps, card titles |
| `callout` | 13.5 | regular | answers, card body |
| `title` | 15 | semibold | hero-row title |
| `hero` | 20 | semibold | moment headlines |
| `display` | 30 | light | stats |
| `displayLarge` | 40 | thin | clocks |

- **Nothing under 10 pt.** SF Symbols sized as fonts use the same scale.
- Medium weight or heavier for labels. Tabular figures (`.monospacedDigit()`) for anything that counts or ticks.
- Sentence case. No eyebrows (small all-caps labels above titles): zone labels ("Now", "Next") are `Typo.micro`, 11 medium, sentence case, tertiary ink. Nothing in the product is all caps.
- **Two voices.** SF Pro is the interface. New York (serif) is the brand voice: the wordmark, `hero`, `display` and `displayLarge` (moments, stats, clocks, "Meet Wren."), and quotes in italic. `Font.hud` picks the design from the token (`HUDType.defaultDesign`); pass `design:` only to override.
- **Quotes are the one exception to SF Pro:** New York (serif) italic, `Font.hudQuote(_:)`, so they read as a voice and not as UI.
- Tracking is 0 except the wordmark (`HUDType.wordmarkTracking`, 3.2 pt).

## Layout

- Spacing scale `HUDSpace`: xs 4, sm 8, md 12, lg 16, xl 24. Paddings and stack spacings use these.
- Content stays clear of the notch ears: padding = notch top radius + `HUDSpace.earInset` (14).
- Cards are 380 pt wide with `HUDSpace.lg` padding.
- Live slots (closed notch, see Patterns) add at most ~56 pt per side beyond the physical notch, and only while live. Every extra point hides someone's menu bar icon.

## Elevation & Depth

Depth is light over dark, not shadow.

- **Material:** black where it meets the hardware notch, dark frosted glass as surfaces open below it.
- **Glass** is one component, `Glass` in `HUD.swift`: `NSVisualEffectView`, `.hudWindow` material, behind-window blending, vibrant dark. Nothing else draws blur.
- **Always scrimmed.** Glass never shows bare; black sits over it so text contrast doesn't depend on the wallpaper:

  | Surface | Scrim | Edge |
  |---|---|---|
  | Notch, open | solid black for the top 12%, easing to 55–62% black below | — |
  | Notch, at rest | solid black, no glass | — |
  | Cards | 42% black at the top to 62% at the bottom | hairline white, 22% to 6% |
  | Writing pill | 50% black | 14% white hairline |
  | Focus HUD | 55% black, with a soft accent light from the top | — |

- **Solid, no glass:** the Command Center (Room), the Stage, Permissions and Settings. These are big reading surfaces, and stay steady whatever is behind them.
- **Reduce Transparency** is handled by the system: the glass turns opaque. Never fake glass with a semi-transparent fill.
- No gradient text and no stacked glow layers. One glow: the reactor core's.

## Shapes

- **The notch silhouette:** concave top ears and rounded bottom corners. Closed radii `HUDRadius.Notch.closedTop` / `closedBottom` (6 / 14), open `openTop` / `openBottom` (19 / 24).
- **Everything else** uses `HUDRadius`: sm 8 (rows, inputs), md 12 (widgets, Stage blocks), lg 18 (cards), xl 26 (panels, the Room). Use `.continuous` corners.
- Chips, pill buttons and the writing pill are capsules. Icon buttons are circles.

## Motion

- **The authored moment:** the island grows out of the notch while the eyes open.
- **Responsive family** (springs, interruptible). The token is `enum Motion` in `NotchHUD.swift`; don't redefine it:
  - `Motion.open` `spring(0.42, 0.80)` (the shape grows); `Motion.close` `spring(0.45, 1.0)` (shrinks, no overshoot); `Motion.state` `spring(0.3, 0.9)`; `Motion.interactive` `spring(0.38, 0.80)` (drag, swipe, hover nudge); `Motion.content` `.smooth(0.35)` (ease-in-out on macOS 13).
  - `AnyTransition.islandIn`: scale 0.92 from the top, blur 6 → 0, with opacity. Every block entering the island uses it with `Motion.contentIn` (an animation, 0.06 s after the shape) or `Motion.rowIn(i)` for list rows.
  - Lists stagger 0.04 s per row, at most four rows (`Motion.stagger`, `Motion.rowIn`). Hover exit waits 0.10 s (`Motion.hoverExit`); the drop shelf closes 0.50 s after a drag leaves (`Motion.dropClose`).
  - Nothing lasts longer than 2 s, except the thinking sweep on the island's edge (it stops after 60 s; `IslandLight`). Elements move to their new place (`matchedGeometryEffect`); they fade only when two would collide.
  - **One island through a turn** (`IslandMorph.swift`): the listening pill's 24 pt eyes grow into the hero row's mark (`MorphID.mark`) and your captions become its title (`MorphID.title`, moved at its own width with `.morphMoving` so it never reflows mid-flight) as the sheet opens; after the answer the mark flies back to the ear at rest (`MorphID.ear`). Use `.morph(id, in: ns, on)`; it keeps the view's identity when off and is off under Reduce Motion. When one block gives way to another in the same place (the trace to the answer, "Listening" to your words, the hero's second line) it uses `AnyTransition.swap`: out in 0.08 s (`Motion.swapOut`), in after it (`Motion.swapIn`), never two texts on top of each other.
  - Other tokens: `Motion.hover` (ease-out 0.12 s), `Motion.ambient` (the light of the moment changing, 1.2 s), `Motion.sweep` / `sweepFade` (the power-on scan). No view writes its own curve.
  - Sizes, radii, fills and type live in `IslandMetrics.swift`; no view carries a literal number. `Typo` is SF Pro: `title` 15 semibold, `body` 13 medium, `meta` 11 medium at 55 % (`IslandInk.meta`), `micro` 11 medium, sentence case, at the tertiary level. Chip and card fills are warm ink at 6 / 10 / 16 % (`fill1/2/3`), inside a `Line.subtle` hairline (`.islandSurface()`). Rows are 44 pt (`rowHeight`), content padding 14 (`pad`), inner radius = outer − padding (`radius(outer:pad:)`). State hue is named: `IslandColor.asking` amber, `.done` mint, `.listening` coral, `.thinking` ion, `.memory` violet; tool marks Claude coral, Codex white, Cursor ion, OpenCode mint.
  - **v7r refinements:** a wing never shows an ellipsis (the right wing takes the project's first word or the title's first word when ≤ 7 characters, else the count, else only the icon: `Moment.wingLabel`). The greeting is Home's; Agents and Shelf get a one-line `Typo.title` header ("Agents · 4") with the eyes mark, matched to the Home hero (`PageHeader`, `matchedGeometryEffect`). The rule under the header is a full-width hairline at `fill1` (no accent tick). The closed notch stays bare; eyes **peek** in the left wing only for a mood moment (agent done ^ ^ 1.2 s, needs you amber with a double blink, a click that closed the sheet), then go; Reduce Motion fades. `NowPlaying` carries `artwork` and `dominant`; the album mark shows the 20 pt cover (radius 4) with a blur-10, 35 % glow in the cover's colour. Quote, answer and chip text use `Typo.quote/answer/meta`.
  - **One island state:** `NotchModel.island` (`IslandState`: ranked slots, tint, bubbles, wing widths) is recomputed when an input changes (and once a minute), never from a view body or the pointer poll. Slot #1 is the wings (left 28–40, right 28–56, each snug to its content; unequal wings shift the island so the gap stays on the hardware notch), slots #2 and #3 are bubbles that emerge from behind the island's right edge. The key-line is a 1 pt inner border at 35 % that crossfades between colours and draws nothing when there is no tint.
  - **See it before you ship it:** `Wren --island-gallery` opens a normal window with every component in every state; `--island-gallery --png <file>` renders it to a PNG without a window; `--island-gallery --play` plays a turn's transitions (rest → listening → thinking → speaking → done → rest, 1.5 s apart) in a window at the top left of the screen, to watch or record (`screencapture -v -R40,80,680,260`).
  - Hover feedback: ease-out 0.12 s (`motion.hover`). Acknowledge "stop" and "not now" in under 150 ms.
- **Ambient family** (authored, once per occasion): rings draw in over 0.7 s, the scan sweep takes 0.75 s, moments hold for 7 s.
- **Reduce Motion:** `Motion.reduce` swaps every spring for a fade of 0.12–0.15 s. The eyes stop following the pointer and stop blinking. The scan sweep doesn't run.
- **Nothing animates while the notch is closed.** Loops run only while visible. No polling loops to make things feel live.

## Voice & Content

### Persona and voice
- Kokoro "George" (British male) by default. The persona is a butler who runs your working life: calm, precise, dry understatement, never servile.
- The voice is constant; the tone shifts by situation: brisk when you're busy, warm when greeting, plain when something failed.
- The sound chain is a 110 Hz high-pass, a +3.5 dB presence lift at 3.2 kHz, a −1.5 dB low shelf at 220 Hz, and 7% small-room reverb. Toggle it with the `voiceFX` default.
- Earcons are synthesised sine tones with a soft octave: listen (740 → 1110 Hz), done (988 → 1319 Hz), pop (880 Hz), error (392 → 294 Hz).

### UI copy
- **Sentence case** everywhere: titles, buttons, menu items, settings. **Never ALL CAPS** and never `.uppercased()` on displayed text (the lint enforces it). There are no exceptions; the wordmark is lowercase.
- **Buttons name the outcome** with a verb: "Send to Tara", "Keep", "Join". Not "OK" or "Submit".
- **Say what will happen** before anything leaves the Mac: "Sends in Teams to Tara Jones".
- **Numbers and times:** 24-hour clock ("15:00"), tabular figures, durations as "34 min" or "1 h 12 min", relative time for recency ("3 min ago"), counts as digits ("3 held"). A space between value and unit. A middle dot `·` separates facts in a line.
- **Names:** people by first name in glanceable lines, full name where something is sent. Never in a share, on a non-built-in display, or on the lock screen.
- **Truth over flourish.** News lines are neutral and carry outlets and age. Quotes are verbatim with book and section. Findings carry citations. Wren's own jokes are labelled as his.
- **People are not data points.** Stakeholder context covers roles, ownership and open work, with the source shown. There's no sentiment, personality or scoring.
- **Empty, loading and error copy:** see Patterns.

## Components

Every component has the same contract: anatomy, the seven states, an accessibility label rule, and a do/don't. States: **rest, hover, pressed, disabled, loading, error, empty**. Where a state doesn't apply, the table says so; it is never left undefined.

General rules for all of them:
- Hover raises ink one level (tertiary → secondary → primary) or fill by +0.06; never changes size.
- Pressed dims to 0.8 opacity for the press only; no scale bounce (the boop is the reactor's alone).
- Disabled is tertiary ink with no hover, and says why in its help text.
- Every control has an `accessibilityLabel`: the visible title, or for icon-only controls the action ("Close card", "Pin card").

### HeroRow (`HeroRow`, `HUD.swift`)
Anatomy: reactor (52 pt, 40 quiet) · title (`HUDType.title`, `HUDInk.primary`, ≤ 2 lines) · status line (`footnote`, accent at 0.85, tabular) · optional readout (`caption`, `HUDInk.tertiary`).

| State | Look |
|---|---|
| rest | reactor idle, title is the question, greeting or "In a call" |
| hover | eyes follow the pointer; nothing else moves |
| pressed | the reactor boops |
| disabled | not applicable |
| loading | reactor arcs orbit; status line names the step |
| error | reactor in attention; status line says what failed in plain words |
| empty | greeting for the time of day plus what's next |
| quiet | answers: question steps back to `callout` / `HUDInk.tertiary`, 1 line, 40 pt reactor |

A11y: the row reads as one element: "Wren, <state>: <title>". Do lead every open state with it. Don't put buttons in the hero row.

### Trace (`TraceList`, `HUD.swift`)
Anatomy: per step a marker (tick when done, ring + dot when current), an SF Symbol, and text (`body`).

| State | Look |
|---|---|
| rest / done step | tick in accent 0.8, text `HUDInk.tertiary` |
| current | ring + dot, text shimmers at `HUDInk.primary` |
| hover / pressed / disabled | not interactive |
| loading | the current step is the loading state |
| error | failed step marked in amber with the reason |
| empty | a single current step: "Thinking" |

A11y: each step reads "Done: …" or "Now: …". Do use specific progress text ("Reading 3 Jira tickets"). Don't show more than this turn's steps.

### Every command (`WrenCommands`, `SlashList`, `FindKey`, `Findable.swift`)

What Wren can do, in one table (`WrenCommands.all`): a title, a phrase to say, a symbol and where it runs (on your Mac: FastActions or QuickAnswer; Wren's own; or a question). Every on-the-Mac phrase must match its pattern as written: `Wren --findable-check` fails otherwise.

- **"/" in any ask field** opens the list under it: the questions for the app you were in (`ContextActions`, the chips' source) first, then every command, filtered by what follows the slash. Five rows show (`IslandMetrics.slashRows`, 26 pt each), a window that follows ↑↓, with "3 of 29 · ↑↓ to see more" below. Return picks the highlighted row; Esc clears the slash. A command fills the field with its phrase (edit it, Return runs it); a question for the app runs at once, like its chip. No match: "No command matches. Return asks Wren." Rows end with where they run ("On your Mac", "Asks Wren", "Wren").
- **"What can you do?"** is answered on the Mac from the same table and the app's questions (markdown in the answer view, a short line spoken). It used to open a tour on the Stage.
- **The keycap row** gains "/ Every command" beside "Ask Wren" and "Dictate anywhere". By day the quote line under it is gone; the quote keeps the evening (dusk and night, `FindHint`).

### Settings pages and the menu (`SettingsPages.swift`, `MenuGroups.swift`)

- **Settings shows 24 everyday settings** in their sections (`WrenSettings.everyday`, the one list); the other 56 are on one **Advanced** page, grouped under their sections' names. Nothing is removed: search finds every setting, and `wren-config` lists and sets all of them. A section with no everyday setting (Background Agents) is reached through Advanced; `wren-config open agents` lands there. `Wren --settings-only --png <file> [--page <slug|advanced>] [--query <words>]` captures the window alone.
- **The menu-bar menu** has the status lines, then **Wren** (Copy Last Reply, Stop Speaking, New Conversation, Open the Room, Show Muse, Teleprompter, Settings…) and **Quiet** (Stop listening for 1 hour, the wake word, Hide notch, the kill switch, and the meeting or screen lines when they apply) as headed sections, then **Help ▸** and **More ▸** (Voice, Dictation, Ambient, Meetings, Autonomy & checks, Lock screen, Setup), then Quit. Items are placed by the start of their title; one no rule names lands at the top of More.

### Island light (`IslandLight`, `IslandLight.swift`)

The island's edge says what Wren is doing, in **one colour at a time** (it replaced the four-hue thinking Aura in v8.6).

| State | Edge | Colour (Aurora) |
|---|---|---|
| Listening, dictating | brightens with your voice (opacity follows the mic level; the stroke is drawn once) | coral; mint for dictation |
| Transcribing, thinking | one highlight sweeps around the edge every 2.4 s over a faint line; stops after 60 s | the light of the moment (`DayPhase.accent`) |
| Speaking | follows Wren's voice (the speaker level) | the light of the moment |
| Needs you (attention) | **steady amber**: one frame, no loop | amber |
| Rest, done, everything else | none (cues still flash, `LightCue`) | |

- A 1.5 pt line (`IslandMetrics.lightLine`) and a 6 pt glow (`lightGlow`). Ember and Mono map through `GlowStyle`.
- Nothing runs while the island is hidden; Reduce Motion gives a still edge. The `needsYou` cue on the edge breathes for its first second, then holds steady.
- Measured with `--island-gallery --play --hold <state>` (10 s, CPU of the playback process): thinking 52 → 37 %, speaking 57 → 26 %, listening 17 → 19 % (it had no edge before), rest and needs-you unchanged (≈ 0–1 %).

### Answer (`AnswerView`, `AnswerBlockView`, `AnswerView.swift`)
An answer on screen, by block. Paragraphs in `Typo.answer` (15 regular, line spacing `Typo.answerLineSpacing`), `IslandInk.body`. Headings: levels 1–2 `Typo.title`, 3–6 `Typo.body` semibold. List items: a marker column (`•`, `1.`, `○`/`✓` for tasks) of `IslandMetrics.answerMarker` in `IslandInk.meta`, nested items step in `answerIndent`. Quotes: `Typo.quote`, `HUDInk.secondary`, stepped in, no bar. Code blocks: `.hud(.body)` monospaced on `islandSurface()`; inline `code` in `.hud(.callout)` monospaced. Tables: a `Grid`, header row semibold. Space above a block: 16 before a heading, 6 after one, 4 between list items, 12 between paragraphs (`answerParagraphGap`). Links open only if https.

| State | Look |
|---|---|
| short | the island fits the answer; a spoken short answer keeps the narrow sheet |
| long / structured / typed | the sheet is the full expanded width (`answerWide`: typed, over 280 characters, or anything but paragraphs) |
| past the budget | the island grows to `answerBudget` (60% of the screen's visible height, 320–680 pt), then the answer scrolls; its lower edge fades over 28 pt and the last line can scroll clear of the fade |
| with widgets | the answer keeps 168 pt and the widgets get the rest |
| streaming | each new paragraph or item fades in (`Motion.content`); the one being written shows plain and stays in view |
| Reduce Motion | no fade, no animated growth |

Hero line under the question (`AnswerSource`): what the answer is from, not how it was made: "From your calendar", "From your calendar and your mail", "From …, … and 2 more", "Thought deeper · from the web", "Private · on your Mac". With no source in the trace: "Speaking", "Answered", "Answered on screen".

A11y: the answer reads as one text, without the marks. Do let a long answer grow before it scrolls. Don't put a box with its own cap inside the island. Gallery: "Voice: a turn, end to end".

### Card (`GlassCard`, `Cards.swift`; notch cards in `NotchHUD.swift`)
Anatomy: header (22 pt reactor without eyes · title `body` semibold · pin and close `IconButton`s) · body (`callout`, `HUDInk.primary`, selectable) · widgets. 380 pt wide, `HUDRadius.lg`, `HUDSpace.lg` padding, glass + card scrim + hairline edge.

| State | Look |
|---|---|
| rest | as above |
| hover | holds the card (no auto-dismiss); header icons reach secondary ink |
| pressed / dragged | follows the drag; no tilt |
| disabled | not applicable |
| loading | body replaced by a Trace |
| error | amber tint on the icon; body says what failed and the next step |
| empty | a card with no body never shows |
| pinned | pin icon filled in the accent |

A11y: close and pin have labels; the body is selectable text. Do keep one card per thing. Don't stack more than three.

### Widget (`WidgetView`, `Widgets.swift`; kinds: stats, list, timeline, progress, bars, checklist, table, note, quote)
Anatomy: optional title (`footnote`, secondary) · content · optional actions (`button-secondary`). `HUDRadius.md`, `HUDSpace.md`.
- **List:** rows (see Row). **Quote:** `Font.hudQuote`, source in `caption`. **Stat:** value in `display`, label in `caption`, delta in the state colour.

| State | Look |
|---|---|
| rest | as above |
| hover | tappable items raise fill +0.06 |
| pressed | 0.8 opacity |
| disabled | items without an action aren't hoverable |
| loading | not applicable (widgets arrive complete) |
| error | malformed widgets are dropped silently and logged, never drawn half |
| empty | a widget with no items isn't drawn |

A11y: each item reads label then value; tappable items say what the tap does ("Ask about…", "Copy"). Don't nest widgets.

### Chip (`Chip`, `SuggestionChip`, `NotchHUD.swift`)
Anatomy: capsule, `caption`, `HUDInk.secondary` text on white 0.08 fill, padding 7 × 2 (static) or 9 × 4 (suggestion).

| State | Look |
|---|---|
| rest | as above |
| hover | suggestion chips: ink primary, fill 0.12 |
| pressed | 0.8 opacity |
| disabled | not applicable |
| loading / error / empty | not applicable; an empty chip isn't drawn |

A11y: suggestion chips are buttons labelled with their text. Don't use chips for actions that send anything.

**Context chip** (`ContextChip`, `ContextChipRow`, `ContextChips.swift`): the row under "Ask Wren anything…" for the app you were in, from `ContextActions` (the Touch Bar's list without hold to talk and Stop). SF Symbol + title in `Typo.meta`, `IslandInk.meta` (hover `IslandInk.body`), fill `fill1` (hover `fill2`), at least 24 pt tall (`IslandMetrics.bubbleSize`), gap `IslandMetrics.gap`. Tone: accent symbol in `HUDColor.primary` (join); attention in `HUDColor.State.attention` on its own 16% fill (an agent waiting). The row shows four, three or two chips, whichever fits (`ViewThatFits`); a title is never cut. Hover uses `Motion.state`. The tooltip is what a tap asks. Gallery: "Context chips".

### IconButton (`CardIcon`, `PillButton` icon, Muse header icons)
Anatomy: SF Symbol at `caption` size in a circle; hit area ≥ `HUDSpace.hitMin` (24 pt).

| State | Look |
|---|---|
| rest | `HUDInk.tertiary`, fill 0.06 |
| hover | `HUDInk.primary`, fill 0.14; tooltip via `.help` |
| pressed | 0.8 opacity |
| disabled | tertiary, no hover |
| active (toggled) | glyph in the accent |
| loading | glyph replaced by `Spinner` |
| error / empty | not applicable |

A11y: **always** `.accessibilityLabel` naming the action (the lint enforces it). `.help` alone isn't a label.

### Row (`ActivityRow`, `CardRow`, widget `ListRow`, `RadarRow`, `SettingRow`)
Anatomy: optional leading symbol or dot · title (`body`, primary) · optional meta (`caption`, tertiary) · optional one trailing control. Height ≥ 28 pt.

| State | Look |
|---|---|
| rest | as above |
| hover | fill +0.06 (only if the row does something) |
| pressed | 0.8 opacity |
| disabled | tertiary ink |
| loading | meta shows `Spinner` |
| error | leading dot in amber, meta says why |
| empty | the list shows one empty-state line (Patterns) |

A11y: the row is one element; its trailing control is separate and labelled.

### Panel (Room / Command Center panels, Settings sections)
Anatomy: solid dark surface (no glass), title (`title`), content, `HUDRadius.xl`, `HUDSpace.xl` padding.
States: rest; hover not applicable; loading shows a Trace or a quiet "Loading…" line in tertiary; error says what failed and offers Retry; empty uses the empty pattern. A11y: the title is a heading.

### Stage block (`StageBlockView`, `Stage.swift`; kinds: stat, list, table, chart, compare, timeline, quote)
Anatomy: optional title (`footnote`, secondary) · content · `HUDRadius.md`, `HUDSpace.lg`. Same kinds and rules as Widget, at reading size (`callout` for prose).
States: rest; hover on interactive cells; loading as a Trace in the Room; error: a block that fails to parse is replaced by one line saying so; empty: not drawn. A11y: tables expose rows and headers; charts carry a text summary.

### Buttons (`ApproveButton`, `PillButton`, `StageButton`)
- **Primary** (`ApproveButton`): the accent fill, black 0.85 text, `footnote` semibold. One per surface, and only for the action that matters (approve, send).
- **Secondary** (`PillButton`): white 0.09 fill, secondary ink, `footnote` medium; hover 0.16 / primary ink.
- Disabled: tertiary, no fill change on hover. Loading: label becomes "Sending…" with a spinner. Error: the button returns to rest; the error shows in the surface, not on the button.

## Patterns

### Interruption budget (calm by budget, not by luck)
- There is one shared budget for anything unprompted: **one surface per 25 focused minutes.**
- Nuggets wait for a natural breakpoint (an app switch), and at most one comes every 90 min.
- Nothing appears during calls, shares, dictation or writing bursts.
- **Peripheral first.** Nuggets use the notch hint strip (7 s). The writing pill sits beside the field, never over it, and leaves when you type again or after 10 s unless hovered. The morning digest is the only card that arrives unasked, once a day.
- Any proactive line kind acted on less than 40% of the time gets cut.

### Live-slot priority (closed notch)
The closed notch has two ears; each holds at most one live slot. The highest-priority live thing wins; everything else waits. No slot means a clean black notch.

| Priority | Slot (`MomentKind`) | Left wing | Right wing | Hover shows |
|---|---|---|---|---|
| 1 | Agent asking | solid amber ! | count or project | the queue |
| 2 | Agent done (6 s) | mint ✓ | "Done" | the agents page |
| 3 | Timer / reminder / keep-awake | ⏱ | countdown | stop / +5 |
| 4 | Next meeting ≤ 10 min | video | "6m" | Join · prep card |
| 5 | In a call | green dot | elapsed | who's here, last thing asked of you |
| 6 | Hint | symbol | "Ask" | the suggestion |
| 7 | Someone waiting (high priority, else over 24 h) | initials | "2d" | the thread |
| 8 | A card with a time or an alert, "Off the record" | bell | time | the card |
| 9 | Agents working | ◐ | count | one row per session; click jumps to its terminal |
| 10 | Song just changed | album tile with glow | eq bars (only while visible) | controls |

Slot #1 is the wings; slots #2 and #3 are detached 24 pt bubbles with a count badge; a tap promotes one. The ranking is `Moment.rank` (pure) and the result is `NotchModel.island`.

- **Width cap:** 28–40 pt left and 28–56 pt right beyond the physical notch, only while live. On a narrow screen only the left ear shows. Settings can turn each slot off.
- **Update on change only:** at most one change per slot per minute; countdowns re-render once a minute.
- **End cleanly:** a slot ends the moment its thing ends; a one-line summary may stay in hover for 15–30 min.
- **One control** per slot; everything else is in hover.
- **Private by default:** during a share or on a non-built-in display, counts only, never titles.
- **Hygiene:** hidden in fullscreen apps; built-in or focused display only; opens on hover intent or drag, never on a passing pointer.

### Approval queue
- Drafts and refusals are one queue in the notch, keyboard-first: hover or ⌥⌘⏎ opens the first item; ⏎ approves, E edits in place, ⌫ skips, ⎋ closes.
- Each item shows recipient, channel and the first two lines, and says plainly what will happen.
- After a call, the queue opens itself once, at the wrap moment.
- A draft older than 3 days asks once ("Still send?"), then archives. Goal: under 3 at end of day.

### Confirmation
- Nothing is sent, posted or accepted without your ⏎. Irreversible steps name the outcome and the recipient on the primary button.
- Reversible steps don't ask; they offer Undo instead.

### Error
- Say what happened and what to do next, in one line, in the butler's voice: "Couldn't reach Teams. I'll retry when you're back online."
- Use the attention colour and the error earcon (only if sound is on). Never a modal, never a stack trace, never blame.
- Corrections show: when you correct Wren ("no, Friday"), the reply says what changed ("Moved to Friday.").

### Empty
- One quiet line in `HUDInk.tertiary` that says what would be here and how it gets here: "No drafts waiting." "Nothing held. Wren will hold nuggets while you focus."
- An empty card, widget or block is not drawn at all.

### Memory receipt
- When Wren stores something, the notch says so for 3 s: "Remembered: you prefer Haiku for radar." "Forget that" undoes it.
- The Room's Memory panel lists everything, each item deletable and dated. Deleting a day's log also deletes what was learned from it.
- **Private mode** ("off the record"): nothing is written to memory, logs or radar until "back on"; the reactor shows it.

### Undo
- Every reversible action Wren takes offers Undo next to the result for at least 8 s, and acknowledges when the undo took effect.

### Moments
Each at most once per occasion, never in a call or a share, held for `motion.moment-hold` (7 s); hover holds.
- **Unlock after 2+ minutes away:** a greeting for the time of day, plus what's next. The first unlock of the day also gets the quote of the day.
- **Call ended:** "That's a wrap", the duration, and that follow-ups will be drafted.
- **End of day** (the first time you unlock after your last meeting, from 17:30): how many meetings you had and how many drafts are waiting.
- **Camera on in low light** (after sunset or before sunrise), once a day: a pointer to Edge Light (Control Center → Video Effects).

## Accessibility

A contract, not a goal. A component that breaks it isn't done.

- **Labels:** every control has an `accessibilityLabel`. Icon-only buttons name the action. `.help` is a tooltip, not a label. The reactor reads its state.
- **Contrast:** text ink ≥ 0.5 on black (`HUDInk.tertiary`, 5.3:1). Night dimming never goes below it (`HUDInk.night`). Accents as text are ≥ 5.5:1 at 0.85 opacity (see Colors).
- **Reduce Motion:** springs become 0.12–0.18 s fades, eyes stop following and blinking, no scan sweep, no ambient loops.
- **Reduce Transparency:** the system makes `Glass` opaque; nothing fakes glass.
- **Hit areas ≥ 24 pt** (`HUDSpace.hitMin`), even where the glyph is smaller.
- **Keyboard path** for every notch action: open (hotkey), move (arrows / Tab), act (⏎), edit (E), skip (⌫), close (⎋). Focus is visible as an accent ring.
- **Text size:** nothing under 10 pt (`HUDType` starts at 10.5).
- **Sound** is never the only signal; every earcon has a visual state.

## Budgets

| Measure | Target |
|---|---|
| CPU with the notch closed, no audio | < 0.5% |
| Timer wakeups at rest | ≤ 1/s |
| Model loads per working day | ≤ 2 (STT once, local brain on demand) |
| Claude turns on noise | 0 |
| Resident RAM at rest | < 1.2 GB with STT warm |

- Event-driven rest: no pointer polling at rest; tracking areas and monitors armed only near the top edge.
- Refresh on moments (unlock, wake, power-connect), not intervals; skip on battery < 20%.
- Low Power Mode: Muse auto, edge glow and live captions pause; the notch stays.
- Loops run only while visible.
- The reactor shader compiles once, from source, at first use. A light animates at 30 fps only while it's running and its window is on screen; otherwise it draws one frame. Reduce Motion freezes its clock. Galleries get a still read back from an offscreen texture.

## Lint

`bin/wren-design-lint` checks the Swift sources against this file. Today's violations are recorded in `bin/wren-design-lint.baseline.json`, so it fails only on new ones.

| Rule | Fails on |
|---|---|
| `color-literal` | `Color(red:` / `NSColor(red:` outside `Theme.swift`: use `HUDColor` |
| `font-size` | a literal font size not in `HUDType` |
| `uppercase` | `.uppercased()` or `.textCase(.uppercase)` on displayed text |
| `icon-button-label` | an icon-only `Button` without `accessibilityLabel` |
| `theme-stale` | `Theme.swift` out of date with this file's tokens |

- `bin/wren-design-tokens` regenerates `Theme.swift`; `--check` fails if it's stale or `enum Motion` drifted from `motion`; `--contrast` prints the contrast table.
- `bin/wren-design-lint --update-baseline` re-records the baseline after you fix things (it only ever shrinks in review).
- Pre-commit hook (not installed by default): see the comment at the top of `bin/wren-design-lint`.

## Do's and Don'ts

- Do name tokens, not values. Do add a token here before using a new value.
- Do lead every open state with the hero row, and give every control a label.
- Do keep one accent at a time; state colours override the phase accent.
- Don't draw blur outside `Glass`, fake glass with a translucent fill, use gradient text or stack glows.
- Don't set text under 10 pt, below 0.5 ink, or in all caps (the wordmark excepted).
- Don't add a surface without a row in Surfaces.
- Don't animate while the notch is closed, or poll to make things feel live.

### Never
- Anything drawn during a screen share or a call unless you reach for it.
- Sound without the user's choice.
- Location leaving the Mac. Coordinates are only used to compute sunrise and sunset locally.
- Titles or names on the lock screen, in a share, or on a non-built-in display.
- Sending, posting or accepting anything without your ⏎.
- Sentiment, scoring or ranking of people.
- A mouth, limbs or speech bubbles on the reactor.

## Change log
- **2026-12-09 · v8.10.** From the Phase 3 critique (32/40). Failures with a next step (`Recovery.swift`): "Didn't catch that" gets its own hero (neutral eyes, full-strength title, "Hold Right ⌥ and say it again, or type it below") and only the field ("Type it instead…"); the Claude sign-in failure is "Sign in to Claude" with two numbered steps and **Open Terminal** / **Copy "claude"**. The "/" hint lives in the field's placeholder ("Ask Wren anything, or type /"; in a call "Ask quietly, or type /") so it survives the height ladder. The send button is 24 pt, labelled "Send", in the moment's accent; a card's close button is 24 pt and labelled. The hero's second line is gone where it only named the mechanism ("Speaking", "Answered") or repeated the current trace step while thinking.
- **2026-12-09 · v8.9.** Token hygiene (Phase 3, step 7): `NotchHUD.swift` has no literal font sizes left. Sizes on the HUDType scale use `.hud(.step, weight)`; the rest snap to `Typo` (12 → 12.5 in the pill, 15.5 → 15 for a moment's title, 9–9.5 pt glyphs → 10). New `Typo.quoteSize` (14) and `IslandMetrics.pillMark` (24). The design-lint baseline drops 29 font-size entries (287 → 259 violations).
- **2026-12-09 · v8.8.** Fewer surfaces and settings (Phase 3, step 6; hide, don't delete): Settings shows 24 everyday settings, the rest on an Advanced page (`SettingsPages.swift`); the menu is Wren / Quiet / Help ▸ / More ▸ (`MenuGroups.swift`); ⌥⌘J opens the Room, and a scene isn't floated beside an open Room.
- **2026-12-09 · v8.7.** Findable (Phase 3, step 5): "/" in the ask field lists the app's questions and every command (`Findable.swift`, `WrenCommands`, `SlashList`); "What can you do?" answers in the island from that table instead of a Stage tour; the keycap row adds "/ Every command" and the quote is for evenings only. `--findable-check` proves the phrases match.
- **2026-12-09 · v8.6.** The light carries the state (Phase 3, step 4): the island's edge is one colour at a time (`IslandLight.swift`): your voice while listening, one sweep while thinking, Wren's voice while speaking, steady amber when something needs you. The multi-hue thinking Aura (`Aura.swift`) is gone; the `needsYou` cue settles to steady after 1 s instead of 30 s. `--play --hold <state>` holds one state for measuring.
- **2026-12-09 · v8.5.** One island through a turn (Phase 3, step 3): the pill's eyes and words carry into the sheet's hero row and the mark returns to the ear after an answer (`IslandMorph.swift`, `MorphID`, `.morph`); the trace and the answer, and "Listening" and your words, swap without overlapping (`AnyTransition.swap`). The island's off-token curves (11 in `NotchHUD.swift`, 2 in `HUD.swift`) are `Motion` tokens, with `Motion.hover`, `ambient`, `sweep`, `sweepFade`, `swapOut`, `swapIn` added. `--island-gallery --play` plays a turn for review.
- **2026-12-09 · v8.4.** Answers read well (Phase 3, step 2): `AnswerView` replaces `ReplyText`. Markdown by block (headings, lists, quotes, code, tables, rules); the island grows with an answer up to `IslandMetrics.answerBudget` and then scrolls with a fade, instead of a 168 pt box; long, structured and typed answers use the full 600 pt width; new paragraphs fade in while an answer streams. The hero line says what an answer is from (`AnswerSource`). Home's "Last" is two lines with Open (the answer back in the island) and Copy; the hover marquee and its tokens are gone. Labels: the closed thinking label is the current step, not "Working"; the ask field's hint is "Answers on screen". Gallery: "Voice: a turn, end to end".

- **2026-12-08 · v8.3.** Touch Bar line: one label (system font, truncating at the head so the newest words show, 160–460 pt, low visibility priority) with what Wren hears, writes down or answers; Stop has high priority so the line gives way first. The Control Strip key is mint (`HUDColor.State.dictation`) while you dictate. The bar opens for a turn or a dictation and closes after (`touchBar.live`), not in a call (the call app's mute key) and never while presenting. Markdown marks are dropped. Updates are capped at about 8 a second. `Wren --touch-bar-preview` is the Touch Bar's gallery.
- **2026-12-07 · v8.2.** Touch Bar surface: a Control Strip key tinted by state (`HUDColor.State.listening`, `HUDColor.primary`, `HUDColor.State.attention`; still, no animation) and a context bar of SF Symbol + title keys from `ContextActions` (at most six; "Hold to talk" first in `HUDColor.primary`; a waiting agent in amber). During a turn the bar shows only Stop. While presenting it offers nothing private. Keys only open, ask or draft. The notch's chips under "Ask Wren anything…" come from the same list (`ContextChip`).
- **2026-12-03 · v8.1.** The reactor's light becomes one shader (`ReactorLight`, Metal, the twin of `shaders/reactor.wgsl`): core, glow and halo ring, with ignite, breath, voice swell and night dimming. The welcome orb uses it. It runs only while visible; galleries get stills.
- **2026-12-03 · v8.** Brand refresh. Ion is the brand teal (#59DCDD). Ink is one warm off-white (`HUDInk.base`), and fills derive from it. New `colors.line` hairlines and `.islandSurface()` on rows and agent cards. New York becomes the brand voice: the lowercase "wren" wordmark (one `Wordmark` view everywhere), `hero`, `display`, `displayLarge`. `HUDType.defaultDesign` and `Font.hud(design:)` follow the token. `Typo` moves from SF Pro Rounded to SF Pro, and `Typo.micro` is sentence case (no more caps zone labels).
- **2026-11-25 · v7r.** Wing labels never truncate; one-line page headers; hairline rule; eyes peek at rest; album art in the wing; `Typo.answer/quote` and size constants (`titleSize`…); HeroRow/QuoteView/Chip/ReplyText off literal sizes. Lint baseline refreshed.
- **2026-11-24 · v7 S2.** `Typo`, `IslandInk`, `IslandColor`, `fill1/2/3`, `rowHeight`, `pad`, `radius(outer:pad:)` added to `IslandMetrics`; `AnyTransition.contentIn` renamed `.islandIn`; `Motion.content` is `.smooth` on macOS 14; `stagger`, `hoverExit`, `dropClose` wired. One `IslandState` replaces every `Moment.now` call in a view body or the pointer poll. Real wings, an animated inner key-line, bubbles that emerge from behind the island, Home with NOW/NEXT/LAST on S3's cards, page dots in the header. Island Gallery added. Live-slot table replaced by the Moment ranking.
- **2026-11-24 · v6 D0.** Motion tokens replaced (`open` 0.42/0.80, `close` 0.45/1.0, new `interactive`, `content`, `stagger`, `hoverExit`, `dropClose`, `AnyTransition.contentIn`). Island sizes and radii moved to `IslandMetrics.swift`.
- **2026-11-23 · v2.** Adopted Google Labs' DESIGN.md format: tokens in YAML front matter generating `Theme.swift` (`HUDColor`, `HUDInk`, `HUDType`, `HUDRadius`, `HUDSpace`); `enum Motion` documented as the motion token. Added Character, Surfaces (target six), component specs with states, Patterns (approval queue, confirmation, error, empty, memory receipt, undo, live slots), UI copy rules, the accessibility contract, budgets, `bin/wren-design-lint` with a baseline, and the contrast table. Type scale replaces "11–14.5 pt" (29 sizes in code) with eight steps, nothing under 10 pt. Night dimming gets a 0.5 floor after the contrast check found 3.8:1. All v1 identity rules, glass rules, moments and "Never" items carried over.
- **2026-11-23 · v1.x.** Glass rules (one `Glass` component, always scrimmed, solid reading surfaces) and ambient-information rules (Phase 3).
