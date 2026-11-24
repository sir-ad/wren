// IslandMetrics — the island's sizes, radii and key-line, in one place (plans/v6-island.md §2).
//
// NotchHUD and the wings/bubbles read these; don't inline the numbers elsewhere. Points, not pixels.
// Shape system (Apple HIG, adapted):
//   Rest            the physical notch; corners 6 / 14
//   Compact wings   one live thing; left wing 28–40, right wing 28–56, halves balanced, snug to the notch
//   Bubbles         two or three live things; the next one a detached 24 pt circle, 6 pt off the island
//   Expanded        hover / a turn; 600 × 180, up to 600 × 320 for an answer; corners 19 / 24

import SwiftUI

enum IslandMetrics {
    // Rest and compact wings
    static let restTop: CGFloat = 6
    static let restBottom: CGFloat = 14
    static let wingLeft: ClosedRange<CGFloat> = 28...40
    static let wingRight: ClosedRange<CGFloat> = 28...56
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
    static let contentPadding: CGFloat = 14

    /// Chips and cards sit on white at 8%.
    static let chipFill = Color.white.opacity(0.08)

    /// The 1 pt inner key-line: the state colour at 35%. `nil` (idle, no tint) draws no line.
    static let keylineWidth: CGFloat = 1
    static func keyline(_ state: Color?) -> Color? { state?.opacity(0.35) }
}
