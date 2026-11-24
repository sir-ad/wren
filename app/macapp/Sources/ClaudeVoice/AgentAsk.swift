// AgentAsk — answer a Claude Code permission prompt from the notch (v4 T5).
//
// Flow: Claude Code runs `jarvis-agent ask` (a PermissionRequest hook). It writes
//   ~/.jarvis/state/agent-asks/<id>.json   {id, project, tool, preview (≤120 chars), term, ts, wait}
// and waits (kqueue, ≤ 45 s) for ~/.jarvis/state/agent-answers/<id>.json {"decision": allow|deny|pass}.
// This file watches the asks directory (file-system event, no polling), shows a small Allow / Deny panel under
// the notch and writes the answer. Empty or `pass` answers, timeouts, a dead app: Claude Code shows its normal prompt.
//
// Safety, in order of importance:
//  • Only a click on Allow/Deny, or ⏎ / Esc while the panel has the keyboard, or ⌥⏎ / ⌥⎋, answers `allow` or `deny`.
//    Nothing here answers by voice, by timer or by default. No "always allow" (Claude Code's own allowlist does that).
//  • Not shown (answer `pass`) while the screen is locked, during a screen share, when the setting is off, or when
//    you are already in that session's terminal app (its own prompt is right there).
//  • Keys are ignored for 0.8 s after the panel appears, so a Return you were typing elsewhere can't approve it.
//  • Every answer is logged to ~/.jarvis/actions.log with by: notch.

import AppKit
import SwiftUI
import Carbon.HIToolbox

struct AgentAskItem: Equatable, Identifiable {
    var id: String
    var project: String
    var tool: String
    var preview: String
    var term: String
    var ts: Date
    var wait: Double
    var deadline: Date { ts.addingTimeInterval(wait) }
}

final class AgentAskModel: ObservableObject {
    @Published var current: AgentAskItem?
    @Published var more = 0
}

final class AgentAsk {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "agentWatch.ask") as? Bool ?? true }

    private let base = NSString(string: "~/.jarvis/state").expandingTildeInPath
    private var asksDir: String { base + "/agent-asks" }
    private var answersDir: String { base + "/agent-answers" }
    private var readyPath: String { base + "/ask-ready" }

    private let model = AgentAskModel()
    private weak var notch: NotchModel?
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var queue: [AgentAskItem] = []
    private var answered = Set<String>()
    private var expiry: [String: DispatchWorkItem] = [:]
    private var panel: AskPanel?
    private var shownAt = Date.distantPast
    private var hoverKey: DispatchWorkItem?
    private var hotkeys: [UInt32] = []
    private var activation: NSObjectProtocol?

    func start(model notch: NotchModel) {
        self.notch = notch
        let fm = FileManager.default
        for d in [base, asksDir, answersDir] {
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // Leftovers from a crash or kill: the hooks that wrote them are long gone.
        for dir in [asksDir, answersDir] {
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] { try? fm.removeItem(atPath: dir + "/" + f) }
        }
        let fd = open(asksDir, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            src.setEventHandler { [weak self] in self?.schedule() }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.frontmostChanged() }
        reload()
    }

    /// The setting changed: publish (or withdraw) readiness. `jarvis-agent ask` only waits while this file names a live pid.
    func reload() {
        if Self.enabled && AgentWatch.enabled {
            try? "\(getpid())\n".write(toFile: readyPath, atomically: true, encoding: .utf8)
        } else {
            stop(reason: "setting off")
        }
    }

    /// App quitting, or the setting went off: stop being "ready" and let every waiting hook fall back.
    func stop(reason: String) {
        try? FileManager.default.removeItem(atPath: readyPath)
        for item in queue { writeAnswer(item, "pass", log: "pass", why: reason) }
        queue.removeAll(); render()
    }

    private func schedule() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.scan() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: w)
    }

    // MARK: Intake

    private func scan() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: asksDir)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
        let live = Set(names.map { String($0.dropLast(5)) })
        answered = answered.filter { live.contains($0) }                          // forget ids whose hook has finished
        // A hook that finished or was killed took its file with it: drop its panel.
        let before = queue.count
        queue.removeAll { !live.contains($0.id) }
        for id in expiry.keys where !live.contains(id) { expiry[id]?.cancel(); expiry[id] = nil }
        var changed = queue.count != before
        for name in names.sorted() {
            let id = String(name.dropLast(5))
            guard !answered.contains(id), !queue.contains(where: { $0.id == id }) else { continue }
            guard let item = parse(path: asksDir + "/" + name, id: id) else { continue }
            if let why = refusal(for: item) {
                answered.insert(id)
                writeAnswer(item, "pass", log: "pass", why: why)
                continue
            }
            queue.append(item); changed = true
            jarvisLog("agent-ask: shown \(item.tool) · \(item.project) (waits \(Int(item.wait)) s)")
            let w = DispatchWorkItem { [weak self] in self?.expire(item.id) }
            expiry[item.id] = w
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, item.deadline.timeIntervalSinceNow), execute: w)
        }
        if changed { render() }
    }

    private func parse(path: String, id: String) -> AgentAskItem? {
        guard id.range(of: "^[A-Za-z0-9_-]{1,80}$", options: .regularExpression) != nil,
              let d = FileManager.default.contents(atPath: path),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              (o["id"] as? String) == id, let tool = o["tool"] as? String, let ts = o["ts"] as? Double else { return nil }
        let wait = min(45, max(3, o["wait"] as? Double ?? 20))
        return AgentAskItem(id: id, project: (o["project"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "agent",
                            tool: String(tool.prefix(40)), preview: String((o["preview"] as? String ?? "").prefix(120)),
                            term: o["term"] as? String ?? "", ts: Date(timeIntervalSince1970: ts), wait: wait)
    }

    /// A reason NOT to show the ask (→ answer `pass`, Claude Code's own prompt), or nil to show it.
    private func refusal(for item: AgentAskItem) -> String? {
        if !Self.enabled || !AgentWatch.enabled { return "setting off" }
        if AppHands.screenLocked() { return "screen locked" }
        if notch?.sharing == true { return "screen share" }
        if item.deadline.timeIntervalSinceNow < 1 { return "too late" }
        if inTerminal(item) { return "you're in the terminal" }
        return nil
    }

    private func inTerminal(_ item: AgentAskItem) -> Bool {
        guard !item.term.isEmpty, let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        var ids = [AgentWatch.bundleID(for: item.term)]
        if item.term == "vscode" { ids.append("com.todesktop.230313mzl4w4u92") }      // Cursor reports itself as vscode
        return ids.contains(front)
    }

    /// You switched to the terminal while the panel was up: its own prompt is in front of you now.
    private func frontmostChanged() {
        for item in queue where inTerminal(item) { drop(item, "pass", why: "you switched to the terminal") }
    }

    private func expire(_ id: String) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        jarvisLog("agent-ask: timed out · \(queue[i].tool) · \(queue[i].project)")
        queue.remove(at: i); expiry[id] = nil; render()
    }

    // MARK: Answers

    /// The only place `allow` / `deny` are ever chosen: the panel's buttons, its keys, and the ⌥⏎ / ⌥⎋ hotkeys.
    private func answerCurrent(_ decision: String, viaKey: Bool) {
        guard let item = queue.first else { return }
        if viaKey, Date().timeIntervalSince(shownAt) < 0.8 { return }
        drop(item, decision, why: nil)
    }

    private func drop(_ item: AgentAskItem, _ decision: String, why: String?) {
        guard queue.contains(where: { $0.id == item.id }) else { return }
        queue.removeAll { $0.id == item.id }
        expiry[item.id]?.cancel(); expiry[item.id] = nil
        answered.insert(item.id)
        writeAnswer(item, decision, log: decision, why: why)
        render()
    }

    private func writeAnswer(_ item: AgentAskItem, _ decision: String, log: String, why: String?) {
        let tmp = answersDir + "/.\(item.id).tmp", dst = answersDir + "/\(item.id).json"
        let data = try? JSONSerialization.data(withJSONObject: ["decision": decision])
        if let data, FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) {
            rename(tmp, dst)
        }
        let by = why == nil ? "notch" : "app"
        jarvisLog("agent-ask: \(decision) · \(item.tool) · \(item.project) · by \(by)\(why.map { " (\($0))" } ?? "")")
        Self.audit(decision: decision, item: item, by: by, why: why)
    }

    /// One JSON line in ~/.jarvis/actions.log (same file the draft approvals use). Never the command preview.
    private static func audit(decision: String, item: AgentAskItem, by: String, why: String?) {
        var o: [String: Any] = ["at": ISO8601DateFormatter().string(from: Date()), "event": "agent-ask", "decision": decision,
                                "tool": item.tool, "project": item.project, "by": by]
        if let why { o["why"] = why }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        let path = NSString(string: "~/.jarvis/actions.log").expandingTildeInPath
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(d); h.write(Data("\n".utf8)); try? h.close()
        }
    }

    // MARK: Panel

    private func render() {
        model.current = queue.first
        model.more = max(0, queue.count - 1)
        if queue.isEmpty { hidePanel() } else { showPanel() }
    }

    private func showPanel() {
        if let p = panel, p.isVisible { reposition(p); return }
        let view = AgentAskView(model: model, onAllow: { [weak self] in self?.answerCurrent("allow", viaKey: false) },
                                onDeny: { [weak self] in self?.answerCurrent("deny", viaKey: false) },
                                onHover: { [weak self] in self?.hover($0) })
        let host = FirstClickHostingView(rootView: view)
        let p = AskPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 150), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.sharingType = .none
        p.onKey = { [weak self] d in self?.answerCurrent(d, viaKey: true) }
        p.contentView = host
        let h = min(max(host.fittingSize.height, 110), 220)
        p.setContentSize(NSSize(width: 400, height: h))
        panel = p
        reposition(p)
        shownAt = Date()
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.reduce ? 0.12 : 0.22
            p.animator().alphaValue = 1
        }
        // ⌥⏎ / ⌥⎋ work without the mouse, only while a panel is up (registered now, removed in hidePanel).
        let hk = HotKeys.shared
        hotkeys = [hk.register(keyCode: kVK_Return, modifiers: optionKey) { [weak self] in self?.answerCurrent("allow", viaKey: true) },
                   hk.register(keyCode: kVK_Escape, modifiers: optionKey) { [weak self] in self?.answerCurrent("deny", viaKey: true) }]
    }

    private func reposition(_ p: NSPanel) {
        guard let s = NotchDisplay.preferred() else { return }
        let bar = s.safeAreaInsets.top > 0 ? s.safeAreaInsets.top : s.frame.maxY - s.visibleFrame.maxY
        let f = p.frame
        p.setFrameOrigin(NSPoint(x: s.frame.midX - f.width / 2, y: s.frame.maxY - bar - 12 - f.height))
    }

    private func hidePanel() {
        hoverKey?.cancel(); hoverKey = nil
        for id in hotkeys { HotKeys.shared.unregister(id) }
        hotkeys = []
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.reduce ? 0.1 : 0.16
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })     // ordering out also drops the keyboard back to your app
    }

    /// Hover for 0.3 s gives the panel the keyboard (so ⏎ / Esc work); leaving gives it back.
    private func hover(_ inside: Bool) {
        hoverKey?.cancel(); hoverKey = nil
        guard let p = panel else { return }
        if inside {
            let w = DispatchWorkItem { [weak p] in p?.makeKey() }
            hoverKey = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        } else if p.isKeyWindow {
            p.orderOut(nil); p.orderFrontRegardless()
        }
    }
}

/// Takes the keyboard only when asked (hover), never the app focus. ⏎ allows, Esc denies; everything else is ignored.
final class AskPanel: NSPanel {
    var onKey: (String) -> Void = { _ in }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with e: NSEvent) {
        guard !e.isARepeat, e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return }
        switch Int(e.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: onKey("allow")
        case kVK_Escape: onKey("deny")
        default: break
        }
    }
    override func cancelOperation(_ sender: Any?) {}     // Esc is handled in keyDown once
}

struct AgentAskView: View {
    @ObservedObject var model: AgentAskModel
    var onAllow: () -> Void
    var onDeny: () -> Void
    var onHover: (Bool) -> Void
    @State private var remaining: CGFloat = 1

    var body: some View {
        if let a = model.current {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle().fill(amber).frame(width: 7, height: 7)
                    Text("\(a.project) wants to use \(a.tool)")
                        .font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white.opacity(0.92)).lineLimit(1)
                    Spacer(minLength: 4)
                    if model.more > 0 { Text("+\(model.more) more").font(.system(size: 10.5)).foregroundColor(.white.opacity(0.45)) }
                }
                if !a.preview.isEmpty {
                    Text(a.preview).font(.system(size: 12, design: .monospaced)).foregroundColor(.white.opacity(0.78))
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
                }
                HStack(spacing: 8) {
                    Capsule().fill(amber.opacity(0.55)).frame(height: 2)
                        .scaleEffect(x: remaining, y: 1, anchor: .leading)
                        .frame(maxWidth: .infinity)
                    AskDenyButton(action: onDeny)
                    ApproveButton(title: "Allow ⏎", action: onAllow)
                }
            }
            .padding(14)
            .frame(width: 400)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.94)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(amber.opacity(0.45), lineWidth: 1))
            .onHover(perform: onHover)
            .onAppear { run(a) }
            .onChange(of: a.id) { _ in run(a) }
        }
    }

    /// One linear shrink over the wait (no timer, no loop). Reduce Motion: stays full.
    private func run(_ a: AgentAskItem) {
        remaining = 1
        guard !Motion.reduce else { return }
        withAnimation(.linear(duration: max(0.1, a.deadline.timeIntervalSinceNow))) { remaining = 0 }
    }
}

private struct AskDenyButton: View {
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                Text("Deny esc").font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundColor(coral.opacity(hover ? 1 : 0.85))
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Capsule().fill(coral.opacity(hover ? 0.22 : 0.14)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
