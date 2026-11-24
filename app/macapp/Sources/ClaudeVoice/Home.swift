// Home — the expanded island's Home page (plans/v6-island.md §5): NOW · NEXT · LAST.
//
// NOW   the top three agent sessions (Needs you, then Working, then Done), or the live call / music when
//       no agent is running. Tap a row to jump to that session's window.
// NEXT  the Moment engine's meeting or person slot (Moment.swift), with one action: Join or Open.
// LAST  the last answer, one line, with Copy.
// An empty zone collapses. Text updates crossfade in place (`.contentTransition(.opacity)`).

import SwiftUI

struct HomeZones: View {
    @ObservedObject var model: NotchModel

    private var nowSessions: [AgentSession] { Array(AgentRows.ordered(model.agents.sessions).prefix(3)) }

    /// The meeting or person slot for NEXT. Other slots (agent asking, working, music) are NOW's job.
    private var nextSlot: MomentSlot? {
        Moment.now(model).first { $0.kind == .meeting || $0.kind == .waiting || $0.kind == .waitingStale }
    }

    private var nowKey: String {
        nowSessions.map { "\($0.id)|\($0.state.rawValue)|\($0.activity ?? "")" }.joined(separator: ";")
            + (model.music.map { "|\($0.title)" } ?? "")
    }

    private var hasNow: Bool { !nowSessions.isEmpty || liveCallOrMusic }
    private var liveCallOrMusic: Bool { model.meeting.active || (model.music?.playing ?? false) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 18) {
                if hasNow {
                    zone("Now") { nowRows }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let slot = nextSlot {
                    zone("Next") { nextRow(slot) }
                        .frame(width: 210, alignment: .leading)
                        .transition(.contentIn)
                }
            }
            if !model.reply.isEmpty {
                zone("Last") { lastRow }
                    .transition(.contentIn)
            }
        }
        .animation(Motion.content, value: nowKey)
        .animation(Motion.state, value: nextSlot?.id)
        .animation(Motion.state, value: model.reply.isEmpty)
    }

    // Zones -------------------------------------------------------------------------------

    private func zone<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundColor(.white.opacity(0.42))
            content()
        }
    }

    @ViewBuilder private var nowRows: some View {
        if nowSessions.isEmpty {
            if model.meeting.active {
                nowLine(symbol: "phone.fill", color: mint,
                        title: model.meeting.title ?? "In a call",
                        detail: model.meeting.app ?? "Call")
            } else if let m = model.music, m.playing {
                nowLine(symbol: "music.note", color: model.dayPhase.accent, title: m.title,
                        detail: m.artist.isEmpty ? m.app : m.artist)
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(nowSessions) { s in
                    AgentNowRow(session: s)
                        .transition(.opacity)
                }
            }
        }
    }

    private func nowLine(symbol: String, color: Color, title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundColor(color)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white.opacity(0.92)).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
            }
        }
    }

    @ViewBuilder private func nextRow(_ slot: MomentSlot) -> some View {
        switch slot.ear {
        case .meeting(let minutes, let initials, let link)?:
            let title = RightEar.upcoming(Date()).filter { $0.start > Date() }.min { $0.start < $1.start }?.title
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title ?? "Meeting").font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92)).lineLimit(1)
                    Text("in \(minutes) min" + (initials.map { " · \($0)" } ?? ""))
                        .font(.system(size: 11).monospacedDigit()).foregroundColor(.white.opacity(0.55))
                        .lineLimit(1).contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                if let link, let url = URL(string: link) {
                    action("Join", symbol: "video.fill", color: mint) { NSWorkspace.shared.open(url) }
                }
            }
        case .waiting(let count, let initials, let age, let url)?:
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(initials.map { "\($0) is waiting" } ?? "Someone is waiting")
                        .font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white.opacity(0.92)).lineLimit(1)
                    Text(RightEarView.ageLabel(age, count: count))
                        .font(.system(size: 11)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let url, let u = URL(string: url) {
                    action("Open", symbol: "arrow.up.right", color: violet) { NSWorkspace.shared.open(u) }
                }
            }
        default:
            EmptyView()
        }
    }

    private var lastRow: some View {
        HStack(alignment: .center, spacing: 10) {
            MarqueeLine(text: model.reply.replacingOccurrences(of: "\n", with: " "),
                        running: model.hovering || model.pinned)
                .frame(maxWidth: .infinity)
            action("Copy", symbol: "doc.on.doc", color: .white.opacity(0.8)) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.reply, forType: .string)
            }
        }
    }

    private func action(_ title: String, symbol: String, color: Color, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundColor(color)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }
}

/// One line that scrolls sideways when it is longer than its box (plans §5). It rests 0.6 s at each end and
/// moves at 30 pt/s. It only runs while the island is open (`running`), so nothing loops when it is closed.
struct MarqueeLine: View {
    let text: String
    var running: Bool

    private static let font = NSFont.systemFont(ofSize: 12.5)
    private static let pause = 0.6
    private static let speed: Double = 30

    var body: some View {
        GeometryReader { g in
            let textW = (text as NSString).size(withAttributes: [.font: Self.font]).width
            let overflow = max(0, textW - g.size.width)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !running || overflow == 0)) { tl in
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundColor(.white.opacity(0.7))
                    .fixedSize()
                    .offset(x: -Self.offset(tl.date, overflow: overflow))
                    .frame(width: g.size.width, alignment: .leading)
            }
            .clipped()
        }
        .frame(height: 16)
    }

    /// How far the text has moved: rest, travel to the end, rest, then start over.
    static func offset(_ date: Date, overflow: CGFloat) -> CGFloat {
        guard overflow > 0 else { return 0 }
        let travel = Double(overflow) / speed
        let cycle = pause + travel + pause
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        if t < pause { return 0 }
        if t > pause + travel { return overflow }
        return CGFloat((t - pause) * speed)
    }
}

/// One NOW row: an agent session with its state dot, title and live activity. Tap jumps to its window.
struct AgentNowRow: View {
    let session: AgentSession

    private var color: Color {
        if session.needsYou { return amber }
        return session.state == .working ? ion : mint
    }

    private var stateWord: String {
        if session.needsYou { return "Needs you" }
        return session.state == .working ? "Working" : "Done"
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.title ?? session.project)
                    .font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white.opacity(0.92)).lineLimit(1)
                Text(session.activity ?? stateWord)
                    .font(.system(size: 11)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                    .contentTransition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { AgentWatch.jump(to: session) }
    }
}
