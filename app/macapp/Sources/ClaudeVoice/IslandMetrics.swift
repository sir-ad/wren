// IslandMetrics — the island's sizes, radii and key-line, in one place (plans/v6-island.md §2).
//
// NotchHUD and the wings/bubbles read these; don't inline the numbers elsewhere. Points, not pixels.
// Shape system (Apple HIG, adapted):
//   Rest            the physical notch; corners 6 / 14
//   Compact wings   one live thing; left wing 28–40, right wing 28–56, halves balanced, snug to the notch
//   Bubbles         two or three live things; the next one a detached 24 pt circle, 6 pt off the island
//   Expanded        hover / a turn; 600 × 180, up to 600 × 320 for an answer; corners 19 / 24

import AppKit
import SwiftUI

enum IslandMetrics {
    // Rest and compact wings
    static let restTop: CGFloat = 6
    static let restBottom: CGFloat = 14
    static let wingLeft: ClosedRange<CGFloat> = 28...40
    static let wingRight: ClosedRange<CGFloat> = 28...56
    /// A glyph wing is its minimum plus this (the glyph is 12 pt: 28 + 8 = 36).
    static let wingLeftGlyphExtra: CGFloat = 8
    /// Space either side of a wing's content, so a value never touches the notch or the edge.
    static let wingInset: CGFloat = 10
    /// Both wings share one width, so the halves balance and the island sits snug to the notch.
    /// The left holds the avatar or icon, the right holds the value (NotchModel.ear reads this).
    static let wing: CGFloat = 40

    // Detached bubbles
    static let bubbleSize: CGFloat = 24
    static let bubbleGap: CGFloat = 6
    /// Width taken by `n` bubbles with their lead-in gap (0 for none).
    static func bubbleZoneWidth(_ n: Int) -> CGFloat {
        n <= 0 ? 0 : bubbleGap + CGFloat(n) * bubbleSize + CGFloat(n - 1) * bubbleGap
    }

    // Expanded
    static let expandedTop: CGFloat = 19
    static let expandedBottom: CGFloat = 24
    static let expandedSize = CGSize(width: 600, height: 180)
    static let expandedMaxSize = CGSize(width: 600, height: 320)

    /// Concentric content: 14 pt inside every block, never drawn to the edge.
    static let pad: CGFloat = 14
    static let contentPadding: CGFloat = pad
    /// One list row (agent card, shelf item, setting): 44 pt, the minimum comfortable tap target.
    static let rowHeight: CGFloat = 44
    /// Gap between rows and between sibling chips.
    static let gap: CGFloat = 6

    /// Concentric corners: an inner block's radius is the outer radius minus the padding between them.
    /// `radius(outer: 24, pad: 14)` = 10. Never below 4, so a tight inner block still reads as rounded.
    static func radius(outer: CGFloat, pad: CGFloat = IslandMetrics.pad) -> CGFloat { max(outer - pad, 4) }
    /// The radius every row and card uses inside the expanded island.
    static var rowRadius: CGFloat { radius(outer: expandedBottom) }

    /// Chip and card fills: white at 6 / 10 / 16% (rest, raised or hovered, pressed or selected).
    static let fill1 = Color.white.opacity(0.06)
    static let fill2 = Color.white.opacity(0.10)
    static let fill3 = Color.white.opacity(0.16)
    /// Older name for the middle fill; new code uses `fill1/2/3`.
    static let chipFill = fill2

    /// The 1 pt inner key-line: the state colour at 35%. `nil` (idle, no tint) draws no line.
    static let keylineWidth: CGFloat = 1
    static let keylineOpacity: Double = 0.35
    static func keyline(_ state: Color?) -> Color? { state?.opacity(keylineOpacity) }

    // Icons and marks
    /// Wing and bubble glyph size, and the album-art thumbnail in the left wing.
    static let glyph: CGFloat = 12
    static let art: CGFloat = 20
    static let artRadius: CGFloat = 4
    /// Home and the pages: rows shown, the NEXT column, the mark inside a row, gaps and insets.
    static let homeNowRows = 3
    static let shelfRows = 5
    static let nextWidth: CGFloat = 210
    static let rowMark: CGFloat = 28
    static let markTint: Double = 0.18
    static let rowGap: CGFloat = 10
    static let rowInset: CGFloat = 12
    static let actionGlyph: CGFloat = 10
    static let lineHeight: CGFloat = 18
    static let lastLineOpacity: Double = 0.8
    static let marqueeFPS: Double = 30
    /// The solid disc of an agent asking.
    static let askMark: CGFloat = 18
    /// The little state dot beside a label.
    static let statusDot: CGFloat = 6
    /// A person's initials in a wing or bubble.
    static let avatarChip: CGFloat = 20
    /// Album glow behind the art (blur, opacity).
    static let albumGlowBlur: CGFloat = 10
    static let albumGlowOpacity: Double = 0.35
    /// A wing value shrinks at most this far before it truncates.
    static let minTextScale: CGFloat = 0.75
    /// A bubble's tint wash, and how it looks while hidden behind the island.
    static let bubbleTintFill: Double = 0.14
    static let bubbleHiddenScale: CGFloat = 0.7
    static let bubbleHiddenBlur: CGFloat = 4
    /// The count badge on a bubble.
    static let badge: CGFloat = 12
    /// Page dots in the header.
    static let dot: CGFloat = 5
}

/// The state colours, by meaning. Hue is only ever state: nothing else gets a colour.
/// (Values come from the generated `HUDColor`, which comes from DESIGN.md.)
enum IslandColor {
    /// An agent or a person needs you.
    static let asking = HUDColor.amber
    /// Done, good, a meeting about to start.
    static let done = HUDColor.mint
    /// Listening, recording, or an error.
    static let listening = HUDColor.coral
    /// Jarvis itself, thinking, an agent working.
    static let thinking = HUDColor.ion
    /// Memory and people waiting on you.
    static let memory = HUDColor.violet

    /// In a call.
    static let call = HUDColor.State.inCall

    /// Tool marks for the agents: Claude coral, Codex white, Cursor ion, OpenCode mint.
    static let claude = HUDColor.coral
    static let codex = Color.white
    static let cursor = HUDColor.ion
    static let opencode = HUDColor.mint
}

extension IslandMetrics {
    /// The width of a short string in `Typo.meta` (semibold digits), for sizing a wing.
    static func textWidth(_ s: String) -> CGFloat {
        let f = NSFont.systemFont(ofSize: 11, weight: .semibold)
        return ceil((s as NSString).size(withAttributes: [.font: f]).width)
    }
}

/// Ink on black.
enum IslandInk {
    static let title = Color.white.opacity(HUDInk.Level.primary)
    static let body = Color.white.opacity(HUDInk.Level.primary)
    /// `Typo.meta` is drawn at 55%.
    static let meta = Color.white.opacity(0.55)
    /// `Typo.micro` is drawn at 45% (on pure black this is still above the 3:1 floor for caps labels).
    static let micro = Color.white.opacity(0.45)
}

/// The island's type: SF Pro Rounded, four steps. Numbers add `.monospacedDigit()` +
/// `.contentTransition(.numericText())` (use `Text.islandNumber()`).
enum Typo {
    /// 15 semibold: a block's headline.
    static let title = Font.system(size: 15, weight: .semibold, design: .rounded)
    /// 13 medium: a line of content.
    static let body = Font.system(size: 13, weight: .medium, design: .rounded)
    /// 11 medium at 55%: secondary lines (pair with `IslandInk.meta`).
    static let meta = Font.system(size: 11, weight: .medium, design: .rounded)
    /// 10 semibold caps, tracking 0.4, at 45% (pair with `IslandInk.micro`).
    static let micro = Font.system(size: 10, weight: .semibold, design: .rounded)
    static let microTracking: CGFloat = 0.4
    /// `body` for measuring text (the marquee): the same size, weight and design as `Typo.body`.
    static var nsBody: NSFont {
        let f = NSFont.systemFont(ofSize: 13, weight: .medium)
        return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 13) } ?? f
    }
}

extension View {
    /// 13 medium, primary ink.
    func typoBody() -> some View { font(Typo.body).foregroundStyle(IslandInk.body) }
    /// 15 semibold, primary ink.
    func typoTitle() -> some View { font(Typo.title).foregroundStyle(IslandInk.title) }
    /// 11 medium at 55%.
    func typoMeta() -> some View { font(Typo.meta).foregroundStyle(IslandInk.meta) }
    /// 10 semibold caps at 45%, tracked.
    func typoMicro() -> some View {
        font(Typo.micro).foregroundStyle(IslandInk.micro).tracking(Typo.microTracking).textCase(.uppercase)
    }
    /// A changing number: tabular digits that roll instead of cut.
    func islandNumber() -> some View { monospacedDigit().contentTransition(.numericText()) }
}
