// ContextChips: the one-tap questions under "Ask Wren anything…", for the app you were in.
//
// The same ContextActions the Touch Bar shows, minus the keys the notch already has (hold to talk is the key
// cap below; Stop is the turn's own control). The row shows as many chips as fit (four, three or two) and never
// cuts a label. A tap asks Wren (answered on screen, like a typed question), jumps to the agent's terminal, joins
// the meeting or opens the teleprompter: nothing is sent.

import SwiftUI

enum ContextChips {
    /// The actions a chip can carry.
    static func chips(_ actions: [ContextAction]) -> [ContextAction] {
        actions.filter { a in
            switch a.kind {
            case .talk, .stop, .ticker: return false
            case .ask, .agent, .join, .teleprompter: return true
            }
        }
    }
}

struct ContextChipRow: View {
    let actions: [ContextAction]
    let onTap: (ContextAction) -> Void

    var body: some View {
        let chips = ContextChips.chips(actions)
        ViewThatFits(in: .horizontal) {
            row(Array(chips.prefix(4)))
            row(Array(chips.prefix(3)))
            row(Array(chips.prefix(2)))
        }
    }

    private func row(_ items: [ContextAction]) -> some View {
        HStack(spacing: IslandMetrics.gap) {
            ForEach(items) { a in ContextChip(action: a) { onTap(a) } }
            Spacer(minLength: 0)
        }
    }
}

struct ContextChip: View {
    let action: ContextAction
    let tap: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 5) {
                Image(systemName: action.symbol)
                    .font(Typo.meta)
                    .foregroundColor(tint)
                Text(action.title)
                    .font(Typo.meta)
                    .foregroundColor(hover ? IslandInk.body : IslandInk.meta)
                    .lineLimit(1)
                    .fixedSize()                      // a chip is never cut mid-word; titles are kept short
            }
            .padding(.horizontal, IslandMetrics.chipPadH + 3)
            .frame(minHeight: IslandMetrics.bubbleSize)  // 24 pt: the smallest hit area
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.state) { hover = h } }
        .accessibilityLabel(action.label)
        .help(help)
    }

    private var tint: Color {
        switch action.tone {
        case .plain: return IslandInk.meta
        case .accent: return HUDColor.primary
        case .attention: return HUDColor.State.attention
        }
    }

    private var fill: Color {
        if action.tone == .attention { return HUDColor.State.attention.opacity(hover ? 0.24 : 0.16) }
        return hover ? IslandMetrics.fill2 : IslandMetrics.fill1
    }

    /// The tooltip says what a tap does.
    private var help: String {
        switch action.kind {
        case .ask(let q): return q
        case .agent: return "Open the agent's terminal"
        case .join: return "Open the meeting link"
        case .teleprompter: return "Show or hide the teleprompter"
        case .talk, .stop, .ticker: return action.title
        }
    }
}

// MARK: - Gallery

/// The chip row in each context, on the notch's black, at the sheet's content width (and a narrow one).
@objc(WrenGalleryContextChips)
final class GalleryContextChips: NSObject, GalleryProvider {
    var galleryTitle: String { "Context chips" }
    private static let row = CGSize(width: IslandMetrics.expandedSize.width - IslandMetrics.pad * 2, height: 40)

    @MainActor func galleryTiles() -> [GalleryTile] {
        let now = Date()
        let waiting = AgentCardSamples.session("W", "payroll-api", .needsYou, now: now)
        let working = AgentCardSamples.session("R", "wren", .working, now: now)
        let soon = (title: "Design review", start: now.addingTimeInterval(300), link: ContextActions.joinURL("https://teams.microsoft.com/l/meetup-join/x"))
        func tile(_ title: String, _ s: ActionScene, width: CGFloat? = nil) -> GalleryTile {
            let size = CGSize(width: width ?? Self.row.width, height: Self.row.height)
            return GalleryTile(title, size: size) {
                ContextChipRow(actions: ContextActions.actions(for: s), onTap: { _ in })
                    .padding(.horizontal, IslandMetrics.gap)
                    .frame(width: size.width, height: size.height)
                    .background(Color.black)
            }
        }
        return [
            tile("browser", ActionScene(bundle: "com.google.Chrome")),
            tile("mail", ActionScene(bundle: "com.microsoft.Outlook")),
            tile("writing", ActionScene(bundle: "com.apple.Notes")),
            tile("code · agent needs you", ActionScene(bundle: "com.mitchellh.ghostty", agents: [waiting, working])),
            tile("meeting in 5 min", ActionScene(bundle: "com.apple.finder", next: soon, now: now)),
            tile("in a call", ActionScene(bundle: "com.microsoft.teams2", call: "Teams")),
            tile("in the room (calendar)", ActionScene(bundle: "com.apple.finder", inMeeting: true)),
            tile("drafts waiting", ActionScene(bundle: "com.apple.finder", drafts: 2)),
            tile("presenting", ActionScene(bundle: "com.microsoft.Powerpoint", presenting: true, agents: [waiting])),
            tile("narrow · fewer chips", ActionScene(bundle: "com.mitchellh.ghostty", agents: [waiting, working]), width: 300),
        ]
    }
}
