// AgentWatch — your AI coding agents, in the notch.
//
// `jarvis-agent hook` (fed by Claude Code hooks) keeps ~/.jarvis/state/agents.json current. This watches that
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
    private let path = NSString(string: "~/.jarvis/state/agents.json").expandingTildeInPath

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
                                steps: o["steps"] as? Int)
        }
        .sorted { ($0.needsYou ? 0 : 1, -$0.ts.timeIntervalSince1970) < ($1.needsYou ? 0 : 1, -$1.ts.timeIntervalSince1970) }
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
        let sessions = parse(data)

        // Transitions. The first read after launch only seeds the baseline: nothing flashes for history.
        var finished: String?
        if !initial || !previous.isEmpty {
            for s in sessions {
                let was = previous[s.id]
                if was != s.state { jarvisLog("agents: \(s.project) \(was?.rawValue ?? "new") → \(s.state.rawValue)") }
                if s.state == .done, was != nil, was != .done { finished = s.project }
            }
            for id in previous.keys where !sessions.contains(where: { $0.id == id }) { jarvisLog("agents: session \(id.prefix(8)) ended") }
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
            if !hadNeeds { jarvisLog("agents: cue needsYou (held) · \(needs) waiting"); model.fire(.needsYou) }
        } else if hadNeeds {
            jarvisLog("agents: cue cleared"); model.clearHold()
        }
        if let f = finished, needs == 0 {
            jarvisLog("agents: cue done · \(f) (peek)")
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

    static func bundleID(for term: String) -> String {
        if let b = termBundles[term] { return b }
        if term.contains("."), NSWorkspace.shared.urlForApplication(withBundleIdentifier: term) != nil { return term }
        return "com.apple.Terminal"
    }

    static func jump(to s: AgentSession) {
        let id = bundleID(for: s.term)
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            app.activate(options: [.activateAllWindows])
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        jarvisLog("agents: jump \(s.project) → \(id)")
    }
}

// MARK: - Hover rows

/// The agents list, as Glance-style cards: the terminal's icon, the project, a status pill and one muted line.
/// Needs you first, then working, then done. Four rows at most, then "+N more". Click jumps to the terminal.
struct AgentRows: View {
    @ObservedObject var model: NotchModel

    /// Needs you, then working, then done; the newest first within each group.
    static func ordered(_ s: [AgentSession]) -> [AgentSession] {
        func rank(_ x: AgentSession) -> Int { x.needsYou ? 0 : (x.state == .working ? 1 : 2) }
        return s.sorted { a, b in rank(a) != rank(b) ? rank(a) < rank(b) : a.ts > b.ts }
    }

    var body: some View {
        if !model.agents.sessions.isEmpty {
            let all = Self.ordered(model.agents.sessions)
            VStack(alignment: .leading, spacing: 4) {
                Text("Agents")
                    .font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.5))
                    .padding(.leading, 9)
                ForEach(Array(all.prefix(4).enumerated()), id: \.element.id) { i, s in
                    AgentCard(session: s, index: i + 1, sharing: model.sharing, visible: model.visible)
                }
                if all.count > 4 {
                    Text("+\(all.count - 4) more")
                        .font(.system(size: 11)).foregroundColor(.white.opacity(0.4))
                        .padding(.leading, 9)
                }
            }
        }
    }
}

private struct AgentCard: View {
    let session: AgentSession
    let index: Int
    let sharing: Bool
    let visible: Bool
    @State private var hover = false

    private static var icons: [String: NSImage] = [:]

    /// The terminal app's own icon, 16 pt (cached per bundle).
    private var icon: NSImage? {
        let id = AgentWatch.bundleID(for: session.term)
        if let c = Self.icons[id] { return c }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        Self.icons[id] = img
        return img
    }

    private var secs: Int { max(0, Int(Date().timeIntervalSince(session.ts))) }

    /// The one muted line: the tool and what it wants to run when asking, else the last message.
    /// Nothing during a screen share.
    private var subline: String {
        if sharing { return "" }
        if session.state == .asking {
            return [session.tool, session.preview].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if session.state == .working, let a = session.activity { return a }   // v6: the live activity
        return session.message ?? ""
    }

    /// v6: a small tool mark per agent (Claude Code, Codex, OpenCode, Cursor); anything else gets its first two letters.
    private var toolMark: String {
        switch session.agent ?? "claude-code" {
        case "claude-code": return "CC"
        case "codex": return "CX"
        case "opencode": return "OC"
        case "cursor": return "CU"
        case let other: return String(other.prefix(2)).uppercased()
        }
    }

    var body: some View {
        Button { AgentWatch.jump(to: session) } label: {
            HStack(spacing: 9) {
                Group {
                    if let icon { Image(nsImage: icon).resizable() }
                    else { Image(systemName: "terminal").font(.system(size: 13)).foregroundColor(.white.opacity(0.6)) }
                }
                .frame(width: 16, height: 16)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        // v6: the session's title (bold), falling back to the project.
                        Text(sharing ? "Agent \(index)" : (session.title ?? session.project))
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.92)).lineLimit(1)
                        if !sharing {
                            Text(toolMark)
                                .font(.system(size: 8.5, weight: .bold)).foregroundColor(.white.opacity(0.6))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Capsule().fill(IslandMetrics.chipFill))
                        }
                    }
                    // v6: the live activity (muted), crossfading when it changes.
                    Text(subline.isEmpty ? " " : subline)
                        .font(.system(size: 11)).foregroundColor(.white.opacity(0.45))
                        .lineLimit(1).truncationMode(.tail)
                        .contentTransition(.opacity)
                        .animation(Motion.content, value: subline)
                }
                Spacer(minLength: 6)
                pill
            }
            .padding(.horizontal, 9)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(hover ? 0.06 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }

    @ViewBuilder private var pill: some View {
        switch session.state {
        case .needsYou, .asking:
            Text("Needs you")
                .font(.system(size: 10.5, weight: .semibold)).foregroundColor(Color.black.opacity(0.85))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(amber))
        case .working:
            HStack(spacing: 5) {
                AgentShimmer(text: "Working", visible: visible)
                Text(secs < 60 ? "<1m" : "\(secs / 60)m")
                    .font(.system(size: 10.5).monospacedDigit()).foregroundColor(.white.opacity(0.4))
            }
        case .done:
            HStack(spacing: 4) {
                Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundColor(mint)
                Text(secs < 60 ? "just now" : secs < 3600 ? "\(secs / 60)m ago" : "\(secs / 3600)h ago")
                    .font(.system(size: 10.5).monospacedDigit()).foregroundColor(.white.opacity(0.5))
            }
        }
    }
}

/// "Working": muted text with a slow highlight sweeping across. Runs only while the notch is visible.
private struct AgentShimmer: View {
    let text: String
    let visible: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !visible || Motion.reduce)) { tl in
            let p = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.42))
                .overlay(
                    GeometryReader { g in
                        LinearGradient(colors: [.clear, .white.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.5)
                            .offset(x: CGFloat(p) * g.size.width * 1.5 - g.size.width * 0.5)
                    }
                    .mask(Text(text).font(.system(size: 10.5, weight: .semibold)))
                )
        }
    }
}
