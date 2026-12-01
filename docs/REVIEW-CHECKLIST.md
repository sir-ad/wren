# Review checklist

Run through this on your own diff before every commit (`git diff --staged`, in each repo you touched). Use it as the frame when you review another agent's work. Skip a section only when it obviously doesn't apply.

## Scope
- [ ] The diff does what the task asked, and nothing else: no drive-by refactors, renames or reformatting.
- [ ] Only files I own are staged. Nothing generated is hand-edited (`Theme.swift`, the `Memory.swift` generated block).
- [ ] Nothing is left over: no debug prints, commented-out code, stray files or temp PNGs in the repo.

## Feature rules (`docs/FEATURES.md`)
- [ ] Every "must stay true" rule of each feature I touched still holds, along with the rules every feature obeys (share, calls, interruption budget, privacy).

## Correctness
- [ ] Edge cases: empty input, missing file, malformed JSON, no network, timeouts, a second concurrent writer.
- [ ] Shared state uses `file_lock` with an atomic write, or the Swift equivalent.
- [ ] Every subprocess and network call has a timeout. Errors produce one clear line, not a crash.
- [ ] Python runs on 3.9. Swift has no new warnings in the files I touched.

## Safety (`docs/SAFETY.md`)
- [ ] No outward-facing action without the user's ⏎. Nothing touches `AgentAsk.swift` unless the task says so.
- [ ] Untrusted text never reaches a prompt with tools, never reaches memory unfiltered, and is never executed.
- [ ] No secrets, salaries, personal data or full transcripts in logs, cards, memory or commits.
- [ ] Paths and ids from input are validated. Links pass the host allow-list.
- [ ] Private mode is respected by anything new that writes.

## Performance (`DESIGN.md` → Budgets)
- [ ] No new polling loops or timers at rest. Nothing animates while hidden.
- [ ] No work in view bodies or hot paths (pointer handling, audio callbacks, hooks).
- [ ] Measured before and after, if the change was meant to make something faster.

## UI and UX (`docs/UI-UX-QUALITY.md`)
- [ ] Tokens only. The design lint is clean, with nothing new added to the baseline.
- [ ] Every state is designed and seen in a gallery render (path in the log).
- [ ] The accessibility contract holds: labels, contrast, 24 pt hit areas, keyboard path, Reduce Motion.
- [ ] Copy follows the rules: sentence case, outcome verbs, the butler's voice, no names in shares.
- [ ] It respects the interruption budget and the live-slot ranking.

## Docs and wiring
- [ ] New settings are in the `JarvisSettings.swift` registry.
- [ ] `DESIGN.md` covers new tokens, components and patterns, with a change-log line.
- [ ] `README.md` covers user-visible behaviour, and `runtime/CLAUDE.md` covers anything the voice agent must know (kept short).
- [ ] New dependencies have a pinned version, a licence and a comment.

## Report
- [ ] `scripts/check` passed (`--build` if Swift changed).
- [ ] The log entry has the commits, results with numbers, **Not verified:**, **asks:** and the next step.

## When you review someone else's work
- Read the plan and brief first, then the diff, then run it. Don't trust the log's "done". Check it.
- Rank findings as **High** (a safety or data-loss bug, or a broken feature), **Medium** (a wrong behaviour, a violated budget or spec, a race) or **Low** (style, dead code, polish). Give each a `file:line`, the problem, and a concrete fix.
- End with a fix-pass plan: ordered, one commit each, with the model for each (see `plans/review-haiku-code.md` for the shape).
