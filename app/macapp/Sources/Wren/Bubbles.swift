// Bubbles — the second and third live things, detached from the island (plans/v6-island.md §2).
//
// Slots #2 and #3 of the island state appear as 24 pt circles 6 pt right of the island. They are drawn BEHIND the
// island (Island's last `.background`), so they emerge from behind its right edge with `Motion.interactive` (start
// hidden by the edge, blur 4 → 0) and merge back into it the same way. Tinted per slot, with a count badge when the
// slot stands for more than one thing. Tapping one promotes it to slot #1: its glyph flies into the wing
// (`matchedGeometryEffect`, shared with RestEars) and the old wing's glyph flies out into a bubble.
// No hit-testing and no drawing while the island is open: the sheet carries these things itself.
// They read `model.island`; nothing here ranks anything.

import SwiftUI

struct BubbleRail: View {
    @ObservedObject var model: NotchModel
    var ns: Namespace.ID

    var body: some View {
        let slots = model.island.bubbles
        HStack(spacing: IslandMetrics.bubbleGap) {
            ForEach(Array(slots.enumerated()), id: \.element.id) { i, slot in
                BubbleDot(slot: slot, ns: ns) {
                    withAnimation(Motion.interactive) { model.momentPromoted = slot.kind }
                }
                .transition(.bubble(index: i))
            }
        }
        .padding(.leading, IslandMetrics.bubbleGap)
        .frame(width: IslandMetrics.bubbleZoneWidth(slots.count), height: IslandMetrics.bubbleSize, alignment: .leading)
        .animation(Motion.interactive, value: slots.map(\.kind))
        .opacity(model.isOpen ? 0 : 1)
        .animation(Motion.content, value: model.isOpen)
        .allowsHitTesting(!model.isOpen)
    }
}

struct BubbleDot: View {
    let slot: MomentSlot
    var ns: Namespace.ID
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Circle().fill(Color.black)
                Circle().fill(slot.tint.map { $0.opacity(IslandMetrics.bubbleTintFill) } ?? IslandMetrics.fill1)
                Circle().strokeBorder(IslandMetrics.keyline(slot.tint) ?? IslandMetrics.fill3, lineWidth: IslandMetrics.keylineWidth)
                glyph
                    .matchedGeometryEffect(id: slot.kind, in: ns)
            }
            .frame(width: IslandMetrics.bubbleSize, height: IslandMetrics.bubbleSize)
            .overlay(alignment: .topTrailing) { badge.offset(x: IslandMetrics.badge / 3, y: -IslandMetrics.badge / 3) }
            .contentShape(Circle().inset(by: -IslandMetrics.gap / 2))
        }
        .buttonStyle(.plain)
        .help(slot.label + " · click to bring it to the island")
        .accessibilityLabel(slot.label)
    }

    @ViewBuilder private var glyph: some View {
        if slot.kind == .music {
            Image(systemName: slot.symbol)
                .font(.system(size: IslandMetrics.glyph, weight: .semibold, design: .rounded)).foregroundStyle(IslandInk.title)
        } else if let ini = slot.initials {
            Text(ini).font(Typo.micro).foregroundStyle(slot.tint ?? IslandInk.title)
        } else {
            Image(systemName: slot.symbol)
                .font(.system(size: IslandMetrics.glyph, weight: .semibold, design: .rounded))
                .foregroundStyle(slot.tint ?? IslandInk.title)
        }
    }

    /// "3": how many agents, how many people.
    @ViewBuilder private var badge: some View {
        if slot.count > 1 {
            Text("\(min(slot.count, 9))")
                .font(Typo.micro).monospacedDigit().contentTransition(.numericText())
                .foregroundStyle(Color.black)
                .frame(width: IslandMetrics.badge, height: IslandMetrics.badge)
                .background(Circle().fill(slot.tint ?? IslandInk.title))
                .transition(.scale.combined(with: .opacity))
        }
    }
}

/// Emerges from behind the island's right edge and merges back into it: hidden, the bubble sits under the island
/// (offset left by its own resting position), slightly small and blurred; shown, it is in place.
private struct BubbleSlide: ViewModifier {
    var hidden: Bool
    var index: Int
    func body(content: Content) -> some View {
        let calm = !hidden || Motion.reduce
        let rest = IslandMetrics.bubbleGap + CGFloat(index) * (IslandMetrics.bubbleSize + IslandMetrics.bubbleGap)
        content
            .offset(x: calm ? 0 : -(rest + IslandMetrics.bubbleSize * 0.75))
            .scaleEffect(calm ? 1 : IslandMetrics.bubbleHiddenScale)
            .blur(radius: calm ? 0 : IslandMetrics.bubbleHiddenBlur)
            .opacity(calm ? 1 : 0)
    }
}

extension AnyTransition {
    static func bubble(index: Int) -> AnyTransition {
        .modifier(active: BubbleSlide(hidden: true, index: index), identity: BubbleSlide(hidden: false, index: index))
    }
}
