# Product

<!-- impeccable:product-schema 1 -->

## Platform

macOS (native: SwiftUI + AppKit, macOS 14+). The notch island, the Touch Bar strip and a menu bar extra are the surfaces this record covers.

## Users

People who install the open-source Wren on their own Mac (confirmed 2026-12-10: public users first, not one expert). They meet Wren cold, so every surface must explain itself at a glance. They work all day at a Mac, often in calls, and ask by voice (hold a key or say the wake word) or by typing into the notch.

## Product Purpose

A voice-first, notch-first work assistant. You ask; Claude answers out loud and in the notch, using your calendar, mail, files and running coding agents. Success is a question answered without leaving what you were doing, and an agent that needs you noticed within seconds.

## Positioning

The assistant that lives in the Mac's own hardware edge (the notch, the Touch Bar) rather than in a window: no app to switch to, and nothing on screen when nothing is happening.

## Operating Context

- Mac models in scope (confirmed 2026-12-10): notched MacBook Pro 14"/16", notched MacBook Air 13"/15", Touch Bar MacBook Pro 13" (no notch), and external or notchless displays (Studio Display, iMac, monitors, clamshell).
- The maintainer's own Mac is a 13" M2 MacBook Pro: Touch Bar, no notch. The notchless path is a daily path, not an edge case.
- Used during calls, screen shares and fullscreen work.

## Capabilities and Constraints

- Voice turn: listening → transcribing → thinking (tool steps) → speaking → done; typed questions answer on screen.
- Running coding agents (Claude Code, Codex, Cursor, OpenCode) show progress and ask for approval through Wren. Wren never approves, sends, posts, deletes or pays on its own.
- Event-driven: nothing animates or polls while idle (budgets in DESIGN.md).
- Window exclusion from screen capture is not reliable on macOS 15.4+; anything on the island may be seen in a share.

## Brand Commitments

- Name "Wren", lowercase wordmark when set. Voice persona: calm, precise butler; dry understatement.
- Redesign 2026-12-10, pinned by the user: "think like Apple, like Jony Ive". The holographic HUD (reactor, rings, ticks, eyes, scan line, serif wordmark) is retired by the user's choice: one material, true black that reads as part of the hardware; motion and one quiet light carry the identity.

## Product Principles

1. Nothing on screen when nothing is happening.
2. One idea per state; the island is as small as the moment allows.
3. Say what Wren is doing in plain words, and let people stop it at any time.
4. Nothing leaves the Mac without the person's explicit action.

## Accessibility & Inclusion

Reduce Motion, Reduce Transparency and Increase Contrast honoured; text contrast ≥ 4.5:1; every control labelled, keyboard reachable, ≥ 24 pt hit area.
