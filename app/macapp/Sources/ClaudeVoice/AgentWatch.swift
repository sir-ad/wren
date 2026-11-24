// AgentWatch — your AI coding agents, in the notch.
//
// `jarvis-agent hook` (fed by Claude Code hooks) keeps ~/.jarvis/state/agents.json current. This watches that
// file with a file-system event source (no polling) and turns it into:
//  • a held amber glow and "◐ project needs you" while any agent waits on you,
//  • a green flash and "✓ project done" for 6 s when one finishes,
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
    var agent: String? = nil       // "claude-code" (or absent) | "codex"; anything else is shown as a label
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
    var finished: String?          // project that just finished: shown for 6 s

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
    private var flash: DispatchWorkItem?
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: w)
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
                                agent: o["agent"] as? String)
        }
        .sorted { ($0.needsYou ? 0 : 1, -$0.ts.timeIntervalSince1970) < ($1.needsYou ? 0 : 1, -$1.ts.timeIntervalSince1970) }
    }

    private func load(initial: Bool) {
        guard let model else { return }
        guard Self.enabled else {
            flash?.cancel(); previous = [:]; lastData = nil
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
        else if let f = finished { snap.finished = f }
        model.agents = snap

        if needs > 0 {
            if !hadNeeds { jarvisLog("agents: cue needsYou (held) · \(needs) waiting"); model.fire(.needsYou) }
        } else if hadNeeds {
            jarvisLog("agents: cue cleared"); model.clearHold()
        }
        if let f = finished, needs == 0 {
            jarvisLog("agents: cue done · \(f) (shown 6 s)")
            model.fire(.done)
            flash?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self, let m = self.model else { return }
                m.agents.finished = nil
                jarvisLog("agents: done flash ended"); self.onChange()
            }
            flash = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: w)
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

struct AgentRows: View {
    @ObservedObject var model: NotchModel

    private func dot(_ s: AgentSession.State) -> Color {
        switch s { case .needsYou, .asking: return amber; case .done: return mint; case .working: return .white.opacity(0.35) }
    }
    private func age(_ d: Date) -> String {
        let s = max(0, Int(Date().timeIntervalSince(d)))
        return s < 60 ? "now" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h"
    }

    var body: some View {
        if !model.agents.sessions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Agents").font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.7))
                ForEach(Array(model.agents.sessions.prefix(6).enumerated()), id: \.element.id) { i, s in
                    Button { AgentWatch.jump(to: s) } label: {
                        HStack(spacing: 8) {
                            Circle().fill(dot(s.state)).frame(width: 7, height: 7)
                            Text(model.sharing ? "Agent \(i + 1)" : s.project)
                                .font(.system(size: 12.5, weight: .medium)).foregroundColor(.white.opacity(0.9)).lineLimit(1)
                            if !model.sharing, let a = s.agent, a != "claude-code" {
                                Text(a).font(.system(size: 9.5, weight: .semibold)).foregroundColor(.white.opacity(0.5))
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.white.opacity(0.08)))
                            }
                            if !model.sharing, let m = s.state == .asking ? "asking: \(s.tool ?? "")" : s.message {
                                Text(m).font(.system(size: 11.5)).foregroundColor(.white.opacity(0.45)).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Text(age(s.ts)).font(.system(size: 10.5).monospacedDigit()).foregroundColor(.white.opacity(0.35))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
