// Bubbles — the second and third live things, detached from the island (plans/v6-island.md §2, D3).
//
// Slots #2 and #3 of `Moment` appear as 24 pt circles 6 pt to the right of the island, one per slot.
// They slide out of the island's edge with `Motion.interactive` (they start overlapped, blur 4 → 0) and
// merge back the same way. Tapping one promotes it to slot #1 (`model.momentPromoted`).
// Shown only while the island is closed and visible. The pointer hit area is extended in NotchHUD
// (`pollPointer`), so a bubble is clickable where it's drawn.

import SwiftUI

struct BubbleRail: View {
    @ObservedObject var model: NotchModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 60, paused: !model.visible)) { tl in
            let slots = Moment.bubbles(Moment.now(model, at: tl.date))
            HStack(spacing: IslandMetrics.bubbleGap) {
                ForEach(slots) { slot in
                    BubbleDot(slot: slot) { model.momentPromoted = slot.kind }
                        .transition(.bubble)
                }
            }
            .padding(.leading, IslandMetrics.bubbleGap)
            .frame(width: IslandMetrics.bubbleZoneWidth(slots.count), height: IslandMetrics.bubbleSize, alignment: .leading)
            .animation(Motion.interactive, value: slots.map(\.kind))
        }
        .opacity(model.isOpen ? 0 : 1)   // open: the sheet carries these things itself
    }
}

struct BubbleDot: View {
    let slot: MomentSlot
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Circle().fill(Color.black)
                Circle().fill(IslandMetrics.chipFill)
                Circle().stroke(IslandMetrics.keyline(slot.tint) ?? Color.white.opacity(0.2),
                                lineWidth: IslandMetrics.keylineWidth)
                Image(systemName: Self.symbol(slot.kind))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(slot.tint ?? .white.opacity(0.85))
            }
            .frame(width: IslandMetrics.bubbleSize, height: IslandMetrics.bubbleSize)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(Self.label(slot.kind) + " · click to bring it to the island")
    }

    static func symbol(_ kind: MomentKind) -> String {
        switch kind {
        case .agentAsking: return "exclamationmark"
        case .meeting: return "calendar"
        case .liveCall: return "mic.fill"
        case .waiting, .waitingStale: return "person.fill"
        case .agentWorking: return "gearshape.fill"
        case .music: return "music.note"
        }
    }

    static func label(_ kind: MomentKind) -> String {
        switch kind {
        case .agentAsking: return "An agent needs you"
        case .meeting: return "A meeting is starting"
        case .liveCall: return "In a call"
        case .waiting, .waitingStale: return "Someone is waiting on you"
        case .agentWorking: return "Agents are working"
        case .music: return "Music is playing"
        }
    }
}

/// Slides out of the island's edge: starts overlapped and small, blurred, and settles in place.
private struct BubbleSlide: ViewModifier {
    var hidden: Bool
    func body(content: Content) -> some View {
        let calm = !hidden || Motion.reduce
        content
            .offset(x: calm ? 0 : -IslandMetrics.bubbleSize * 0.5)
            .scaleEffect(calm ? 1 : 0.7)
            .blur(radius: calm || Motion.reduce ? 0 : 4)
            .opacity(calm ? 1 : 0)
    }
}

extension AnyTransition {
    static var bubble: AnyTransition {
        .modifier(active: BubbleSlide(hidden: true), identity: BubbleSlide(hidden: false))
    }
}
