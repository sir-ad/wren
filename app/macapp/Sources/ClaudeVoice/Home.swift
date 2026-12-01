// Home — the expanded island's Home page (plans/v6-island.md §5): NOW · NEXT · LAST.
//
// NOW   the top three agent sessions (S3's 44 pt cards: Needs you, then Working, then Done), or the live call /
//       music when no agent is running. Tap a card to jump to that session's window.
// NEXT  the island state's meeting or person slot (Moment.swift), with one action: Join or Open.
// LAST  the last answer, one line, with Copy. The line scrolls sideways only while the pointer is over the island.
// An empty zone collapses (the others take its room) and every block enters as `.islandIn`, rows staggered
// by `Motion.rowIn`. Counts and timers roll (`.islandNumber()`); text updates crossfade in place.

import SwiftUI

struct HomeZones: View {
    @ObservedObject var model: NotchModel
    /// How many NOW rows fit (3 normally, 2 when the sheet is tight: the rest becomes a "+N" line).
    var maxNow = IslandMetrics.homeNowRows

    private var nowSessions: [AgentSession] { Array(AgentRows.ordered(model.agents.sessions).prefix(maxNow)) }
    private var nowMore: Int { max(0, model.agents.sessions.count - nowSessions.count) }

    /// The meeting or person slot for NEXT. Other slots (agent asking, working, music) are NOW's job.
    private var nextSlot: MomentSlot? {
        model.island.slots.first { $0.kind == .meeting || $0.kind == .waiting || $0.kind == .waitingStale }
    }

    private var nowKey: String {
        nowSessions.map { "\($0.id)|\($0.state.rawValue)" }.joined(separator: ";")
            + "|call:\(model.meeting.active)|music:\(model.music?.playing == true ? model.music?.title ?? "" : "")"
    }

    private var liveCallOrMusic: Bool { model.meeting.active || (model.music?.playing ?? false) }
    private var hasNow: Bool { !nowSessions.isEmpty || liveCallOrMusic }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandMetrics.pad) {
            if hasNow || nextSlot != nil {
                HStack(alignment: .top, spacing: IslandMetrics.pad) {
                    if hasNow {
                        zone("Now") { nowRows }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(.islandIn)
                    }
                    if let slot = nextSlot {
                        zone("Next") { nextRow(slot) }
                            .frame(width: IslandMetrics.nextWidth, alignment: .leading)
                            .transition(.islandIn)
                    }
                }
                .transition(.islandIn)
            }
            if !model.reply.isEmpty {
                zone("Last") { lastRow }
                    .transition(.islandIn)
            }
        }
        .animation(Motion.content, value: nowKey)
        .animation(Motion.content, value: nextSlot?.id)
        .animation(Motion.content, value: model.reply.isEmpty)
    }

    // Zones -------------------------------------------------------------------------------

    private func zone<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: IslandMetrics.gap) {
            Text(title).typoMicro()
                .padding(.leading, IslandMetrics.gap)
            content()
        }
    }

    @ViewBuilder private var nowRows: some View {
        if nowSessions.isEmpty {
            if model.meeting.active {
                infoRow(symbol: "phone.fill", color: IslandColor.call,
                        title: model.meeting.title ?? "In a call", detail: model.meeting.app ?? "Call")
            } else if let m = model.music, m.playing {
                infoRow(symbol: "music.note", color: model.dayPhase.accent, title: m.title,
                        detail: m.artist.isEmpty ? m.app : m.artist)
            }
        } else {
            TimelineView(.everyMinute) { tl in
                VStack(alignment: .leading, spacing: IslandMetrics.gap) {
                    ForEach(Array(nowSessions.enumerated()), id: \.element.id) { i, s in
                        AgentCardView(session: s, now: tl.date, sharing: model.sharing, index: i + 1, visible: model.visible,
                                      onOpen: { AgentWatch.jump(to: s) })
                            .transition(.islandIn)
                            .animation(Motion.rowIn(i), value: s.state)
                    }
                    if nowMore > 0 {
                        Text("+\(nowMore) more").typoMeta().islandNumber().padding(.leading, IslandMetrics.gap)
                    }
                }
            }
        }
    }

    /// A 44 pt row on the first fill: a tinted mark, a title and one muted line.
    private func infoRow(symbol: String, color: Color, title: String, detail: String) -> some View {
        row {
            Image(systemName: symbol)
                .font(.system(size: IslandMetrics.glyph, weight: .semibold, design: .rounded)).foregroundStyle(color)
                .frame(width: IslandMetrics.rowMark, height: IslandMetrics.rowMark)
                .background(Circle().fill(color.opacity(IslandMetrics.markTint)))
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Typo.body.weight(.semibold)).foregroundStyle(IslandInk.title).lineLimit(1)
                Text(detail).typoMeta().lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    /// The shared row chrome: 44 pt, concentric radius, the first fill, 14 pt either side of the content.
    private func row<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: IslandMetrics.rowGap) { content() }
            .padding(.horizontal, IslandMetrics.rowInset)
            .frame(height: IslandMetrics.rowHeight)
            .background(RoundedRectangle(cornerRadius: IslandMetrics.rowRadius, style: .continuous).fill(IslandMetrics.fill1))
    }

    @ViewBuilder private func nextRow(_ slot: MomentSlot) -> some View {
        switch slot.ear {
        case .meeting(let minutes, let initials, let link)?:
            row {
                VStack(alignment: .leading, spacing: 0) {
                    Text(slot.title ?? "Meeting").font(Typo.body.weight(.semibold)).foregroundStyle(IslandInk.title).lineLimit(1)
                    Text("in \(minutes) min" + (initials.map { " · \($0)" } ?? "")).typoMeta().islandNumber().lineLimit(1)
                }
                Spacer(minLength: 0)
                if let link, let url = URL(string: link) {
                    action("Join", symbol: "video.fill", color: IslandColor.done) { NSWorkspace.shared.open(url) }
                }
            }
        case .waiting(let count, let initials, let age, let url)?:
            row {
                VStack(alignment: .leading, spacing: 0) {
                    Text(slot.title.map { "\($0) is waiting" } ?? (initials.map { "\($0) is waiting" } ?? "Someone is waiting"))
                        .font(Typo.body.weight(.semibold)).foregroundStyle(IslandInk.title).lineLimit(1)
                    Text(RightEarView.ageLabel(age, count: count)).typoMeta().islandNumber().lineLimit(1)
                }
                Spacer(minLength: 0)
                if let url, let u = URL(string: url) {
                    action("Open", symbol: "arrow.up.right", color: IslandColor.memory) { NSWorkspace.shared.open(u) }
                }
            }
        default:
            EmptyView()
        }
    }

    private var lastRow: some View {
        row {
            MarqueeLine(text: model.reply.replacingOccurrences(of: "\n", with: " "), running: model.hovering || model.pinned)
                .frame(maxWidth: .infinity)
            action("Copy", symbol: "doc.on.doc", color: IslandInk.title) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.reply, forType: .string)
            }
        }
    }

    private func action(_ title: String, symbol: String, color: Color, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: IslandMetrics.gap - 1) {
                Image(systemName: symbol).font(.system(size: IslandMetrics.actionGlyph, weight: .semibold, design: .rounded))
                Text(title).font(Typo.meta.weight(.semibold))
            }
            .foregroundStyle(color)
        }
        .buttonStyle(IslandActionStyle())
    }
}

/// A small capsule action: the second fill at rest, the third while pressed.
struct IslandActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, IslandMetrics.gap * 2).padding(.vertical, IslandMetrics.gap - 1)
            .background(Capsule().fill(configuration.isPressed ? IslandMetrics.fill3 : IslandMetrics.fill2))
            .animation(Motion.state, value: configuration.isPressed)
    }
}

/// One line that scrolls sideways when it is longer than its box (plans §5). It rests `Motion.marqueePause` at each
/// end and moves at `Motion.marqueeSpeed`. It runs only while the island is hovered (`running`): at rest, or with
/// the pointer away, the line is still and starts from its beginning.
struct MarqueeLine: View {
    let text: String
    var running: Bool

    var body: some View {
        GeometryReader { g in
            let textW = (text as NSString).size(withAttributes: [.font: Typo.nsBody]).width
            let overflow = max(0, textW - g.size.width)
            TimelineView(.animation(minimumInterval: 1.0 / IslandMetrics.marqueeFPS, paused: !running || overflow == 0 || Motion.reduce)) { tl in
                Text(text)
                    .font(Typo.body).foregroundStyle(IslandInk.body.opacity(IslandMetrics.lastLineOpacity))
                    .fixedSize()
                    .offset(x: running && !Motion.reduce ? -Self.offset(tl.date, overflow: overflow) : 0)
                    .frame(width: g.size.width, alignment: .leading)
            }
            .clipped()
            .mask(overflow > 0 ? AnyView(fade) : AnyView(Rectangle()))
        }
        .frame(height: IslandMetrics.lineHeight)
    }

    /// A soft fade at the right edge tells you there is more.
    private var fade: some View {
        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                       startPoint: .leading, endPoint: .trailing)
    }

    /// How far the text has moved: rest, travel to the end, rest, then start over.
    static func offset(_ date: Date, overflow: CGFloat) -> CGFloat {
        guard overflow > 0 else { return 0 }
        let travel = Double(overflow / Motion.marqueeSpeed)
        let cycle = Motion.marqueePause + travel + Motion.marqueePause
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        if t < Motion.marqueePause { return 0 }
        if t > Motion.marqueePause + travel { return overflow }
        return CGFloat(t - Motion.marqueePause) * Motion.marqueeSpeed
    }
}
