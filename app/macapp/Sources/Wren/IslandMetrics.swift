// IslandMetrics — the island's sizes, radii and key-line, in one place.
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
    /// A Mac with no notch: the island floats this far below the menu bar, as its own rounded shape.
    static let floatGap: CGFloat = 6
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

    /// The room the sheet's content has: the island never grows past `expandedMaxSize.height`, so what is left after the
    /// header bar, the 6 pt above the content and the 14 pt below it.
    static func contentBudget(bar: CGFloat) -> CGFloat { expandedMaxSize.height - bar - gap - pad }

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

    /// Chip and card fills: warm ink at 6 / 10 / 16% (rest, raised or hovered, pressed or selected).
    static let fill1 = HUDInk.base.opacity(0.06)
    static let fill2 = HUDInk.base.opacity(0.10)
    static let fill3 = HUDInk.base.opacity(0.16)
    /// The hairline every row and card wears: structure without a shadow.
    static let hairline = HUDColor.Line.subtle
    static let hairlineWidth: CGFloat = 1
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
    static let lastLineOpacity: Double = 0.8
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
    /// The hero row's mark: full size, and the smaller one while an answer is on screen.
    static let heroMark: CGFloat = 52
    static let heroMarkQuiet: CGFloat = 40
    /// A compact page header's mark (Agents, Shelf).
    static let headerMark: CGFloat = 28
    /// The eyes in the listening and thinking pill (they grow into `heroMark` as the sheet opens).
    static let pillMark: CGFloat = 24
    /// A chip's padding (the "from Mail" tag).
    static let chipPadH: CGFloat = 7
    static let chipPadV: CGFloat = 2
    /// The quote's author line sits this much smaller than the quote.
    static let quoteAuthorStep: CGFloat = 2.5
}

/// The state colours, by meaning. Hue is only ever state: nothing else gets a colour.
/// (Values come from the generated `HUDColor`, which comes from DESIGN.md.)
enum IslandColor {
    /// An agent or a person needs you.
    static let asking = HUDColor.amber
    /// Done, good, a meeting about to start.
    static let done = HUDColor.mint
    /// Wren hears you (listening, dictating, taking notes): the system's mic-in-use orange, so it means one thing.
    static let listening = Color(nsColor: .systemOrange)
    /// Wren itself, thinking, an agent working: neutral ink. Working isn't an alarm, so it gets no colour.
    static let thinking = HUDInk.base.opacity(0.7)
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
        let f = NSFont.systemFont(ofSize: Typo.metaSize, weight: .semibold)
        return ceil((s as NSString).size(withAttributes: [.font: f]).width)
    }
}

/// Warm ink on black (the generated `HUDInk`, so the island and the rest of Wren share one ink).
enum IslandInk {
    static let title = HUDInk.primary
    static let body = HUDInk.primary
    /// `Typo.meta` is drawn at 55%.
    static let meta = HUDInk.base.opacity(0.55)
    /// `Typo.micro` (a sentence-case zone label) is drawn at the tertiary level, the contrast floor.
    static let micro = HUDInk.tertiary
}

/// The island's type: SF Pro, four steps plus the reading and quote voices. Numbers add `.monospacedDigit()` +
/// `.contentTransition(.numericText())` (use `Text.islandNumber()`). Sizes are constants so a view never writes one.
enum Typo {
    static let titleSize: CGFloat = 15
    static let bodySize: CGFloat = 13
    static let metaSize: CGFloat = 11
    static let microSize: CGFloat = 10

    /// 15 semibold: a block's headline.
    static let title = Font.system(size: titleSize, weight: .semibold)
    /// 13 medium: a line of content.
    static let body = Font.system(size: bodySize, weight: .medium)
    /// 11 medium at 55%: secondary lines (pair with `IslandInk.meta`).
    static let meta = Font.system(size: metaSize, weight: .medium)
    /// 11 medium, sentence case, at the tertiary level: a zone label ("Now", "Next"). Never caps, never tracked.
    static let micro = Font.system(size: metaSize, weight: .medium)
    static let microTracking: CGFloat = 0
    /// 15 regular: a spoken answer on screen (the reading voice; `title` is the same size, one weight lighter).
    static let answer = Font.system(size: titleSize, weight: .regular)
    static let answerLineSpacing: CGFloat = 4.5
    /// A quote in New York italic, at the size its context asks for (14 in a moment, 15 on the focus panel, 12.5 dimmed).
    /// A quote in a moment or the evening hint.
    static let quoteSize: CGFloat = 14
    static func quote(_ size: CGFloat = quoteSize) -> Font { .system(size: size, weight: .regular, design: .serif).italic() }
}

extension View {
    /// 13 medium, primary ink.
    func typoBody() -> some View { font(Typo.body).foregroundStyle(IslandInk.body) }
    /// 15 semibold, primary ink.
    func typoTitle() -> some View { font(Typo.title).foregroundStyle(IslandInk.title) }
    /// 11 medium at 55%.
    func typoMeta() -> some View { font(Typo.meta).foregroundStyle(IslandInk.meta) }
    /// A zone label: 11 medium, sentence case, tertiary ink.
    func typoMicro() -> some View { font(Typo.micro).foregroundStyle(IslandInk.micro) }
    /// The row and card surface: the first fill inside a 1 pt hairline, at a concentric radius.
    func islandSurface(radius: CGFloat = IslandMetrics.rowRadius, fill: Color = IslandMetrics.fill1) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(IslandMetrics.hairline, lineWidth: IslandMetrics.hairlineWidth))
    }
    /// A row is a line, not a box: no fill or border at rest, the first fill only while hovered or pressed. The
    /// content keeps its inset and the row bleeds out by the same amount, so its text lines up with the zone labels.
    func islandRowLine(hover: Bool = false, radius: CGFloat = IslandMetrics.rowRadius,
                       bleed: CGFloat = IslandMetrics.rowInset) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hover ? IslandMetrics.fill1 : .clear))
            .padding(.horizontal, -bleed)
    }
    /// A changing number: tabular digits that roll instead of cut.
    func islandNumber() -> some View { monospacedDigit().contentTransition(.numericText()) }
}
