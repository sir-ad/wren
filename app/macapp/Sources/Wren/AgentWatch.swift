// AgentWatch — your AI coding agents, in the notch.
//
// `wren-agent hook` (fed by Claude Code hooks) keeps ~/.wren/state/agents.json current. This watches that
// file with a file-system event source (no polling) and turns it into:
//  • a held amber glow and "◐ project needs you" while any agent waits on you,
//  • a green flash and "✓ project done" as a Peek (5 s, held on hover) when one finishes,
//  • one row per session on hover (click jumps to its terminal).
// During a screen share the notch is hidden; labels also fall back to counts only, never project names.
// T5 adds the `asking` state (a permission prompt waiting on you; AgentAsk.swift shows the Allow/Deny panel).
// It counts as "needs you" here, so the amber hold and the strip behave the same.

import AppKit
import SwiftUI

struct AgentSession: Equatable, Identifiable {
    enum State: String { case working, needsYou, done, asking }
    var id: String
    var project: String
    var state: State
    var term: String
    var ts: Date
    var message: String?
    var tool: String?              // asking only
    var preview: String?           // asking only: up to 120 chars of what it wants to do
    var agent: String? = nil       // "claude-code" (or absent) | "codex" | "opencode" | "cursor"; anything else is a label
    var title: String? = nil       // v6: the session's name (its first prompt); the card falls back to the project
    var activity: String? = nil    // v6: the live phrase, e.g. "Editing Foo.swift"; crossfades when it changes
    var steps: Int? = nil
    var started: Date? = nil       // v7: when this run began (the entry's `started`, else the first time we saw it)
    var needsYou: Bool { state == .needsYou || state == .asking }
}

/// What the closed notch says about the agents right now.
struct AgentStrip: Equatable {
    var label: String
    var needs: Int
    var done: Bool
}

struct AgentSnapshot: Equatable {
    var sessions: [AgentSession] = []
    var finished: String?          // project that just finished: shown as a Peek

    var needs: [AgentSession] { sessions.filter { $0.needsYou } }

    /// nil when nothing is worth the notch (all working quietly, or none).
    func strip(private hide: Bool) -> AgentStrip? {
        let n = needs.count
        if n > 0 {
            let label: String
            if sessions.count > 1 { label = "\(sessions.count) agents · \(n) need\(n == 1 ? "s" : "") you" }
            else { label = hide ? "◐ an agent needs you" : "◐ \(sessions[0].project) needs you" }
            return AgentStrip(label: label, needs: n, done: false)
        }
        if let f = finished {
            return AgentStrip(label: hide ? "✓ an agent is done" : "✓ \(f) done", needs: 0, done: true)
        }
        return nil
    }
}

final class AgentWatch {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "agentWatch.enabled") as? Bool ?? true }
    static var speakDone: Bool { UserDefaults.standard.object(forKey: "agentWatch.speak") as? Bool ?? false }

    var onFinished: (String) -> Void = { _ in }
    var onChange: () -> Void = {}

    private weak var model: NotchModel?
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var previous: [String: AgentSession.State] = [:]
    private var lastData: Data?
    private let path = NSString(string: "~/.wren/state/agents.json").expandingTildeInPath

    func start(model: NotchModel) {
        self.model = model
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(dir, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
            src.setEventHandler { [weak self] in self?.schedule() }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }
        load(initial: true)
    }

    /// The setting changed: apply it now.
    func reload() { load(initial: true) }

    /// The directory also holds other state files; coalesce bursts and ignore writes that didn't change ours.
    private func schedule() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.load(initial: false) }
        pending = w
        // v6: a 300 ms trailing debounce, so a burst of writes makes one UI update.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: w)
    }

    private func parse(_ d: Data) -> [AgentSession] {
        guard let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let id = o["session_id"] as? String, let st = AgentSession.State(rawValue: o["state"] as? String ?? "") else { return nil }
            let ts = (o["ts"] as? Double).map { Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) } ?? Date()
            let msg = o["message"] as? String
            return AgentSession(id: id, project: (o["project"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "agent",
                                state: st, term: o["term"] as? String ?? "", ts: ts, message: msg?.isEmpty == true ? nil : msg,
                                tool: o["tool"] as? String, preview: o["preview"] as? String,
                                agent: o["agent"] as? String,
                                title: (o["title"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                activity: (o["activity"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                steps: o["steps"] as? Int,
                                started: (o["started"] as? Double).map { Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) })
        }
        .filter { s in !(s.state == .done && (Self.dismissed[s.id].map { s.ts <= $0 } ?? false)) }   // swiped away, until it runs again
        .sorted { AgentRows.before($0, $1) }
    }

    /// v7: `started` falls back to the first time we saw the run. It resets when a finished or waiting run goes back
    /// to work, and is forgotten once the session leaves the file.
    private var firstSeen: [String: Date] = [:]

    private func resolveStarted(_ sessions: [AgentSession]) -> [AgentSession] {
        let now = Date()
        var out = sessions
        for i in out.indices {
            let s = out[i]
            if s.started == nil {
                if previous[s.id] != nil, previous[s.id] != .working, s.state == .working { firstSeen[s.id] = now }
                else if firstSeen[s.id] == nil { firstSeen[s.id] = min(s.ts, now) }
                out[i].started = firstSeen[s.id]
            } else {
                firstSeen[s.id] = s.started
            }
        }
        firstSeen = firstSeen.filter { id, _ in out.contains { $0.id == id } }
        return out
    }

    /// Done rows the user swiped away: id → the `ts` they were dismissed at. A newer event brings the row back.
    static var dismissed: [String: Date] = [:]

    /// Swipe-left on a Done row: remove it from the notch (the file is left alone).
    static func dismiss(_ s: AgentSession, from model: NotchModel) {
        dismissed[s.id] = s.ts
        model.agents.sessions.removeAll { $0.id == s.id }
        wrenLog("agents: dismissed \(s.project) (done)")
    }

    private func load(initial: Bool) {
        guard let model else { return }
        guard Self.enabled else {
            PeekHost.shared.dismiss("disabled", kind: "agent-done"); previous = [:]; lastData = nil
            if !model.agents.sessions.isEmpty || model.agents.finished != nil { model.agents = AgentSnapshot() }
            model.clearHold(); onChange(); return
        }
        let data = FileManager.default.contents(atPath: path) ?? Data()
        if !initial, data == lastData { return }
        lastData = data
        let sessions = resolveStarted(parse(data))

        // Transitions. The first read after launch only seeds the baseline: nothing flashes for history.
        var finished: String?
        if !initial || !previous.isEmpty {
            for s in sessions {
                let was = previous[s.id]
                if was != s.state { wrenLog("agents: \(s.project) \(was?.rawValue ?? "new") → \(s.state.rawValue)") }
                if s.state == .done, was != nil, was != .done { finished = s.project }
            }
            for id in previous.keys where !sessions.contains(where: { $0.id == id }) { wrenLog("agents: session \(id.prefix(8)) ended") }
        }
        let hadNeeds = !model.agents.needs.isEmpty
        previous = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.state) })

        var snap = model.agents
        snap.sessions = sessions
        let needs = snap.needs.count
        if needs > 0 || sessions.isEmpty { snap.finished = nil; finished = nil }   // a waiting agent outranks a finish
        model.agents = snap
        if needs > 0 || sessions.isEmpty { PeekHost.shared.dismiss("needs you", kind: "agent-done") }

        if needs > 0 {
            if !hadNeeds { wrenLog("agents: cue needsYou (held) · \(needs) waiting"); model.fire(.needsYou) }
        } else if hadNeeds {
            wrenLog("agents: cue cleared"); model.clearHold()
        }
        if let f = finished, needs == 0 {
            wrenLog("agents: cue done · \(f) (peek)")
            model.fire(.done)
            PeekHost.shared.present(kind: "agent-done", priority: 1, show: { [weak self] in
                self?.model?.agents.finished = f; self?.onChange()
            }, hide: { [weak self] in
                self?.model?.agents.finished = nil; self?.onChange()
            })
            if Self.speakDone { onFinished(f) }
        }
        onChange()
    }

    // MARK: Jump to the terminal

    private static let termBundles: [String: String] = [
        "Apple_Terminal": "com.apple.Terminal", "iTerm.app": "com.googlecode.iterm2", "vscode": "com.microsoft.VSCode",
        "ghostty": "com.mitchellh.ghostty", "WarpTerminal": "dev.warp.Warp-Stable", "WezTerm": "com.github.wez.wezterm",
        "Hyper": "co.zeit.hyper", "kitty": "net.kovidgoyal.kitty", "alacritty": "org.alacritty",
        "cursor": "com.todesktop.230313mzl4w4u92", "zed": "dev.zed.Zed", "tmux": "com.apple.Terminal",
    ]
    private static let fallbackBundle = "com.apple.Terminal"

    /// v7 (L9): only terminals we know. A bundle id written into agents.json is accepted only if it is on this
    /// list; anything else opens Terminal, so a planted `term` can't make Wren launch an arbitrary app.
    static func bundleID(for term: String) -> String {
        if let b = termBundles[term] { return b }
        if Set(termBundles.values).contains(term) { return term }
        return fallbackBundle
    }

    static func jump(to s: AgentSession) {
        let id = bundleID(for: s.term)
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            app.activate(options: [.activateAllWindows])
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        wrenLog("agents: jump \(s.project) → \(id)")
    }
}

// MARK: - Agent cards (v7)

/// The numbers the cards are drawn from (the rest come from IslandMetrics, Typo and IslandColor).
enum CardMetrics {
    static let chip: CGFloat = 28
    static let chipTint: Double = 0.18
    static let glyph: CGFloat = 14
    static let ring: CGFloat = 14
    static let ringLine: CGFloat = 1.8
    static let ringArc: CGFloat = 0.25
    static let ringLap: TimeInterval = 0.9
    static let ringFPS: Double = 30
    static let chipInset: CGFloat = (IslandMetrics.rowHeight - chip) / 2
    static let trailInset: CGFloat = 12
    static let textGap: CGFloat = 10
    static let dismissAt: CGFloat = 64
    static let dragSlop: CGFloat = 10
    static let maxRows = 4
}

/// Who is running the session. Claude coral, Codex white, Cursor ion, OpenCode mint.
enum AgentTool: Equatable {
    case claude, codex, cursor, opencode, other(String)

    init(_ raw: String?) {
        switch raw ?? "claude-code" {
        case "claude-code", "claude": self = .claude
        case "codex": self = .codex
        case "cursor": self = .cursor
        case "opencode": self = .opencode
        case let other: self = .other(other)
        }
    }

    var color: Color {
        switch self {
        case .claude: return IslandColor.claude
        case .codex: return IslandColor.codex
        case .cursor: return IslandColor.cursor
        case .opencode: return IslandColor.opencode
        case .other: return IslandInk.meta
        }
    }

    var name: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .opencode: return "OpenCode"
        case .other(let s): return s
        }
    }
}

/// The tool marks, drawn as vectors so they stay crisp at any scale and take the tool's colour.
private struct ToolMark: View {
    let tool: AgentTool
    var body: some View {
        Group {
            switch tool {
            case .claude: ClaudeBurst().stroke(tool.color, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
            case .codex: CodexPrompt().stroke(tool.color, style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
            case .cursor: CursorArrow().fill(tool.color).overlay(CursorArrow().stroke(tool.color, style: StrokeStyle(lineWidth: 1, lineJoin: .round)))
            case .opencode: OpenCodeBlock().stroke(tool.color, style: StrokeStyle(lineWidth: 1.9, lineJoin: .round))
                    .overlay(RoundedRectangle(cornerRadius: 1, style: .continuous).fill(tool.color).frame(width: 4, height: 4))
            case .other: Image(systemName: "terminal").font(.system(size: 11, weight: .semibold)).foregroundStyle(tool.color)
            }
        }
        .frame(width: CardMetrics.glyph, height: CardMetrics.glyph)
    }
}

/// Claude's burst: eight rays, long and short, from a small hole in the middle.
private struct ClaudeBurst: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), R = min(r.width, r.height) / 2
        let lengths: [CGFloat] = [1, 0.78, 0.96, 0.7, 1, 0.78, 0.96, 0.7]
        for (i, l) in lengths.enumerated() {
            let a = CGFloat(i) * .pi / 4 - .pi / 2
            p.move(to: CGPoint(x: c.x + cos(a) * R * 0.18, y: c.y + sin(a) * R * 0.18))
            p.addLine(to: CGPoint(x: c.x + cos(a) * R * l, y: c.y + sin(a) * R * l))
        }
        return p
    }
}

/// Codex's prompt: ">_".
private struct CodexPrompt: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        p.move(to: pt(0.1, 0.22)); p.addLine(to: pt(0.46, 0.5)); p.addLine(to: pt(0.1, 0.78))
        p.move(to: pt(0.56, 0.82)); p.addLine(to: pt(0.92, 0.82))
        return p
    }
}

/// Cursor's pointer.
private struct CursorArrow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        p.move(to: pt(0.16, 0.06)); p.addLine(to: pt(0.16, 0.86)); p.addLine(to: pt(0.38, 0.66))
        p.addLine(to: pt(0.54, 0.98)); p.addLine(to: pt(0.7, 0.9)); p.addLine(to: pt(0.55, 0.6))
        p.addLine(to: pt(0.86, 0.58)); p.closeSubpath()
        return p
    }
}

/// OpenCode's block "O".
private struct OpenCodeBlock: Shape {
    func path(in r: CGRect) -> Path {
        Path(roundedRect: r.insetBy(dx: r.width * 0.1, dy: r.height * 0.06), cornerRadius: 2.5, style: .continuous)
    }
}

/// "3m", "<1m", "2h": the one clock format on a card.
enum AgentClock {
    static func short(_ secs: TimeInterval, floor0: String = "<1m") -> String {
        let s = max(0, Int(secs))
        if s < 60 { return floor0 }
        if s < 3600 { return "\(s / 60)m" }
        return "\(s / 3600)h"
    }
}

/// Working: a 14 pt ring with a quarter arc turning round it. It turns only while the notch is visible
/// (and not under Reduce Motion, where it holds still).
struct WorkRing: View {
    var color: Color = IslandColor.thinking
    var visible: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / CardMetrics.ringFPS, paused: !visible || Motion.reduce)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let turn = Motion.reduce ? 0 : (t / CardMetrics.ringLap).truncatingRemainder(dividingBy: 1) * 360
            ZStack {
                Circle().stroke(IslandMetrics.fill2, lineWidth: CardMetrics.ringLine)
                Circle().trim(from: 0, to: CardMetrics.ringArc)
                    .stroke(color, style: StrokeStyle(lineWidth: CardMetrics.ringLine, lineCap: .round))
                    .rotationEffect(.degrees(turn - 90))
            }
            .frame(width: CardMetrics.ring, height: CardMetrics.ring)
        }
    }
}

/// One agent: a 44 pt row. Pure: everything it shows comes in as arguments (`now` ticks with the minute).
struct AgentCardView: View {
    let session: AgentSession
    var now: Date
    var sharing = false
    var index = 1
    var visible = true
    var onOpen: () -> Void = {}
    /// Set on Done rows only: swipe left to dismiss.
    var onDismiss: (() -> Void)?

    @State private var hover = false
    @State private var drag: CGFloat = 0

    private var tool: AgentTool { AgentTool(session.agent) }
    private var rowShape: RoundedRectangle { RoundedRectangle(cornerRadius: IslandMetrics.rowRadius, style: .continuous) }

    /// The one muted line. Never empty, so the row never changes height. Nothing identifying during a screen share.
    private var activity: String {
        if sharing {
            switch session.state {
            case .needsYou, .asking: return "Needs you"
            case .working: return "Working"
            case .done: return "Done"
            }
        }
        switch session.state {
        case .asking:
            let line = [session.tool, session.preview].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return line.isEmpty ? "Waiting for you" : line
        case .needsYou: return session.message ?? "Waiting for you"
        case .working: return session.activity ?? session.message ?? "Working"
        case .done: return session.message ?? "Finished"
        }
    }

    private var title: String { sharing ? "Agent \(index)" : (session.title ?? session.project) }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: CardMetrics.textGap) {
                chip
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(Typo.body.weight(.semibold)).foregroundStyle(IslandInk.title).lineLimit(1)
                    Text(activity)
                        .typoMeta().lineLimit(1).truncationMode(.tail)
                        .id(activity)
                        .transition(.opacity)
                }
                .animation(Motion.content, value: activity)
                Spacer(minLength: IslandMetrics.gap)
                trailing
            }
            .padding(.leading, CardMetrics.chipInset)
            .padding(.trailing, CardMetrics.trailInset)
            .frame(height: IslandMetrics.rowHeight)
            .background(rowShape.fill(hover ? IslandMetrics.fill2 : IslandMetrics.fill1))
            .overlay {
                rowShape.inset(by: IslandMetrics.keylineWidth / 2)
                    .stroke(session.needsYou ? (IslandMetrics.keyline(IslandColor.asking) ?? IslandMetrics.hairline)
                                             : IslandMetrics.hairline,
                            lineWidth: IslandMetrics.keylineWidth)
            }
            .contentShape(rowShape)
        }
        .buttonStyle(CardPress(shape: rowShape))
        .onHover { hover = $0 }
        .animation(Motion.state, value: hover)
        .offset(x: drag)
        .opacity(1 - min(0.6, abs(drag) / CardMetrics.dismissAt * 0.6))
        .simultaneousGesture(onDismiss == nil ? nil : swipe)
        .accessibilityElement(children: .combine)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: CardMetrics.dragSlop)
            .onChanged { v in drag = min(0, v.translation.width) }
            .onEnded { v in
                if v.translation.width < -CardMetrics.dismissAt { withAnimation(Motion.state) { onDismiss?() } }
                withAnimation(Motion.interactive) { drag = 0 }
            }
    }

    /// The tool's mark on a rounded square tinted with the tool colour at 18%.
    private var chip: some View {
        ZStack {
            RoundedRectangle(cornerRadius: IslandMetrics.radius(outer: IslandMetrics.rowRadius, pad: CardMetrics.chipInset / 2), style: .continuous)
                .fill(tool.color.opacity(CardMetrics.chipTint))
            ToolMark(tool: tool)
        }
        .frame(width: CardMetrics.chip, height: CardMetrics.chip)
    }

    @ViewBuilder private var trailing: some View {
        switch session.state {
        case .needsYou, .asking:
            Text("Review")
                .font(Typo.meta.weight(.semibold)).foregroundStyle(Color.black.opacity(0.85))
                .padding(.horizontal, IslandMetrics.pad - 4).padding(.vertical, 4)
                .background(Capsule().fill(IslandColor.asking))
        case .working:
            HStack(spacing: IslandMetrics.gap) {
                WorkRing(visible: visible)
                let elapsed = AgentClock.short(now.timeIntervalSince(session.started ?? session.ts))
                Text(session.steps.map { $0 > 0 ? "\($0) · \(elapsed)" : elapsed } ?? elapsed)
                    .typoMeta().islandNumber().lineLimit(1)
            }
        case .done:
            HStack(spacing: IslandMetrics.gap - 2) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(IslandColor.done)
                Text(AgentClock.short(now.timeIntervalSince(session.ts), floor0: "now"))
                    .typoMeta().islandNumber().lineLimit(1)
            }
        }
    }
}

/// Pressed = the third fill.
private struct CardPress: ButtonStyle {
    let shape: RoundedRectangle
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(shape.fill(configuration.isPressed ? IslandMetrics.fill3 : Color.clear))
            .animation(Motion.state, value: configuration.isPressed)
    }
}

/// The grouped list: NEEDS YOU / WORKING / DONE, in a stable order. A row that changes group moves there
/// (`matchedGeometryEffect`), it doesn't pop.
struct AgentCardList: View {
    var sessions: [AgentSession]
    var now: Date
    var sharing = false
    var visible = true
    var limit = CardMetrics.maxRows
    var onOpen: (AgentSession) -> Void = { _ in }
    var onDismiss: ((AgentSession) -> Void)?

    @Namespace private var ns

    private enum Group: CaseIterable {
        case needs, working, done
        var title: String { self == .needs ? "Needs you" : (self == .working ? "Working" : "Done") }
        func has(_ s: AgentSession) -> Bool {
            switch self { case .needs: return s.needsYou; case .working: return s.state == .working; case .done: return s.state == .done }
        }
    }

    var body: some View {
        let all = AgentRows.ordered(sessions)
        let shown = Array(all.prefix(limit))
        VStack(alignment: .leading, spacing: IslandMetrics.gap) {
            if all.isEmpty { Text("No agents running").typoMeta().padding(.leading, CardMetrics.chipInset) }
            ForEach(Group.allCases, id: \.self) { g in
                let rows = shown.filter { g.has($0) }
                if !rows.isEmpty {
                    VStack(alignment: .leading, spacing: IslandMetrics.gap) {
                        HStack(spacing: IslandMetrics.gap - 2) {
                            Text(g.title).typoMicro()
                            Text("\(all.filter { g.has($0) }.count)").typoMicro().islandNumber()
                        }
                        .padding(.leading, CardMetrics.chipInset)
                        ForEach(rows) { s in
                            AgentCardView(session: s, now: now, sharing: sharing,
                                          index: (all.firstIndex(where: { $0.id == s.id }) ?? 0) + 1, visible: visible,
                                          onOpen: { onOpen(s) },
                                          onDismiss: g == .done ? onDismiss.map { d in { d(s) } } : nil)
                                .matchedGeometryEffect(id: s.id, in: ns)
                                .transition(.islandIn)
                        }
                    }
                }
            }
            if all.count > shown.count {
                Text("+\(all.count - shown.count) more").typoMeta().padding(.leading, CardMetrics.chipInset)
            }
        }
        .animation(Motion.state, value: shown.map { "\($0.id)\($0.state.rawValue)" })
    }
}

/// The hover list in the notch: the cards, ticking with the minute. Click jumps to the terminal.
struct AgentRows: View {
    @ObservedObject var model: NotchModel

    /// Needs you, then working, then done; within a group the oldest run first (by `started`), so a row never
    /// moves because of a tool call. Only a state change moves a row.
    static func ordered(_ s: [AgentSession]) -> [AgentSession] { s.sorted(by: before) }

    static func before(_ a: AgentSession, _ b: AgentSession) -> Bool {
        func rank(_ x: AgentSession) -> Int { x.needsYou ? 0 : (x.state == .working ? 1 : 2) }
        if rank(a) != rank(b) { return rank(a) < rank(b) }
        let sa = a.started ?? a.ts, sb = b.started ?? b.ts
        return sa != sb ? sa < sb : a.id < b.id
    }

    var body: some View {
        if !model.agents.sessions.isEmpty {
            TimelineView(.everyMinute) { tl in
                AgentCardList(sessions: model.agents.sessions, now: tl.date, sharing: model.sharing, visible: model.visible,
                              onOpen: { AgentWatch.jump(to: $0) },
                              onDismiss: { AgentWatch.dismiss($0, from: model) })
            }
        }
    }
}

// MARK: - Gallery samples

/// Every state a card can be in, for the Island Gallery.
enum AgentCardSamples {
    static func session(_ id: String, _ project: String, _ state: AgentSession.State, agent: String? = nil, title: String? = nil,
                        activity: String? = nil, steps: Int? = nil, startedAgo: TimeInterval = 180, doneAgo: TimeInterval = 120,
                        tool: String? = nil, preview: String? = nil, term: String = "Apple_Terminal", now: Date) -> AgentSession {
        AgentSession(id: id, project: project, state: state, term: term, ts: now.addingTimeInterval(state == .done ? -doneAgo : -5),
                     message: nil, tool: tool, preview: preview, agent: agent, title: title, activity: activity, steps: steps,
                     started: now.addingTimeInterval(-startedAgo))
    }

    static func all(now: Date = Date()) -> [AgentSession] {
        [
            session("n1", "wren", .asking, agent: "claude-code", title: "Fix the notch hover flicker", tool: "Bash", preview: "rm -rf .build", now: now),
            session("n2", "acme-web", .needsYou, agent: "codex", title: "Add leave-balance export", now: now),
            session("w1", "app", .working, agent: "claude-code", title: "Redesign the avatar", activity: "Editing Avatar.swift", steps: 14, startedAgo: 260, now: now),
            session("w2", "acme-api", .working, agent: "cursor", title: "Migrate payroll queue", activity: "Running npm test", steps: 3, startedAgo: 30, now: now),
            session("w3", "docs", .working, agent: "opencode", title: "Draft release notes", activity: "Reading CHANGELOG.md", startedAgo: 3700, now: now),
            session("d1", "infra", .done, agent: "claude-code", title: "Rotate staging certificates", startedAgo: 900, doneAgo: 120, now: now),
            session("d2", "wren-cli", .done, agent: "gemini", title: "Tidy the shell completions", startedAgo: 4000, doneAgo: 7300, term: "kitty", now: now),
        ]
    }
}

// MARK: - Island Gallery

/// The gallery's agent tiles: each state as a single row, the grouped list, and the odd cases.
@objc(WrenGalleryAgents)
final class GalleryAgents: NSObject, GalleryProvider {
    var galleryTitle: String { "Agent cards" }
    private static let row = CGSize(width: 520, height: IslandMetrics.rowHeight)

    @MainActor func galleryTiles() -> [GalleryTile] {
        let now = Date()
        let s = AgentCardSamples.all(now: now)
        func one(_ title: String, _ x: AgentSession, sharing: Bool = false, dismiss: Bool = false) -> GalleryTile {
            GalleryTile(title, size: Self.row) {
                AgentCardView(session: x, now: now, sharing: sharing, visible: false, onDismiss: dismiss ? {} : nil)
            }
        }
        let long = AgentCardSamples.session("L", "a-very-long-project-name", .working, agent: "claude-code",
                                           title: "Refactor the entire payroll reconciliation pipeline so that the nightly job can resume",
                                           activity: "Editing packages/payroll/reconciliation/src/ledger/PostingEngine.swift", steps: 128, startedAgo: 7500, now: now)
        let hover = AgentCardSamples.session("H", "app", .done, agent: "opencode", title: "Hover row", now: now)
        return [
            one("needs you · asking", s[0]), one("needs you · plain", s[1]),
            one("working · Claude", s[2]), one("working · Cursor", s[3]), one("working · OpenCode, no steps", s[4]),
            one("working · Codex", AgentCardSamples.session("W4", "acme-web", .working, agent: "codex", title: "Add leave-balance export", activity: "Reading schema.sql", steps: 6, now: now)),
            one("done · 2m", s[5], dismiss: true), one("done · unknown tool, 2h", s[6], dismiss: true), one("done · OpenCode", hover),
            one("long text", long),
            one("screen share · working", s[2], sharing: true), one("screen share · needs you", s[0], sharing: true),
            GalleryTile("list · grouped", size: CGSize(width: 520, height: 520)) {
                AgentCardList(sessions: s, now: now, visible: false, limit: 8)
            },
            GalleryTile("list · four + more", size: CGSize(width: 520, height: 420)) {
                AgentCardList(sessions: s, now: now, visible: false)
            },
            GalleryTile("list · one", size: CGSize(width: 520, height: 100)) {
                AgentCardList(sessions: [s[2]], now: now, visible: false)
            },
            GalleryTile("list · empty", size: CGSize(width: 520, height: 28)) {
                AgentCardList(sessions: [], now: now)
            },
        ]
    }
}
