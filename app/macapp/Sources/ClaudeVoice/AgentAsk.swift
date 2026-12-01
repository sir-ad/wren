// AgentAsk — answer a Claude Code permission prompt from the notch (v4 T5 / T5b).
//
// Flow: Claude Code runs `jarvis-agent ask` (a PermissionRequest hook). It listens on a per-ask Unix socket
//   ~/.jarvis/state/agent-sock/<id>.sock   and writes ~/.jarvis/state/agent-asks/<id>.json  {id, sock, ts}.
// This file watches the asks directory (file-system event, no polling), CONNECTS to that socket, receives the ask
// (project, tool, 120-char preview, term, wait) over the connection, shows an Allow / Deny panel under the notch and
// writes `allow` / `deny` / `pass` back on the same connection. The hook accepts only a peer whose pid is the
// one in ~/.jarvis/state/ask-ready and whose executable is this app, so no other process can answer.
// Unanswered, `pass`, timeout, or a dead app: Claude Code shows its normal prompt.
//
// Safety, in order of importance:
//  • ClaudeVoice has NO command-line, URL, notification, AppleScript or settings path that answers an ask. The only
//    code that writes `allow` / `deny` is `answerCurrent`, reached from the panel's buttons, its keys, and ⌥⏎ / ⌥⎋.
//    (`--cue` only posts light cues.) Keep it that way.
//  • ALLOW NEEDS TOUCH ID (T5c). Click, ⏎, ⌥⏎ and a VoiceOver press only START a fresh LAContext biometric check
//    (no password fallback, no reuse); only a successful fingerprint sends `allow`. Failure/cancel keeps the panel up.
//    No sensor available (clamshell, not enrolled, locked out): no Allow control at all, only Deny and "Answer in
//    terminal" (sends `pass`). Deny is one click, no Touch ID. If the deadline arrives while the sheet is up, the
//    context is invalidated and the panel closes: no late allow.
//  • Extra layer: those Allow starters must carry an event with source pid 0, and the Allow view is not in the AX tree
//    (unless VoiceOver is on). Not a gate on its own: HID-tap CGEvents also have pid 0 (tested in T5b).
//
// THREAT MODEL. Blocked: spoofing the answer by file or socket (peer pid + exe checked, text comes over the socket),
// AX presses, osascript/System Events, and CGEvent clicks or keys (they only open the Touch ID sheet, which software
// can't complete). Accepted residual: a same-user process running arbitrary code (a DYLD-injected copy of
// ClaudeVoice, a replaced app bundle) could equally edit ~/.claude/settings.json or run the tool itself.
//  • The text on the panel comes only from the verified socket, never from a file another process could rewrite.
//  • Not shown (answer `pass`) while the screen is locked, during a screen share, when the setting is off, or when
//    you are already in that session's terminal app. No voice, no timers and no defaults ever answer.
//  • Keys are ignored for 0.8 s after the panel appears, so a Return you were typing elsewhere can't approve it.
//  • Every answer is logged to ~/.jarvis/actions.log with by: notch.

import AppKit
import SwiftUI
import Carbon.HIToolbox
import LocalAuthentication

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
    @Published var canAllow = true       // false: no Touch ID here, so no Allow control (T5c)
}

final class AgentAsk {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "agentWatch.ask") as? Bool ?? true }

    private let base = NSString(string: "~/.jarvis/state").expandingTildeInPath
    private var asksDir: String { base + "/agent-asks" }
    private var sockDir: String { base + "/agent-sock" }
    private var readyPath: String { base + "/ask-ready" }

    /// One connection to one `jarvis-agent ask`.
    private final class Conn {
        let id: String
        let fd: Int32
        var source: DispatchSourceRead?
        var buf = Data()
        var item: AgentAskItem?
        var infoTimeout: DispatchWorkItem?
        var expiry: DispatchWorkItem?
        init(id: String, fd: Int32) { self.id = id; self.fd = fd }
    }

    private let model = AgentAskModel()
    private weak var notch: NotchModel?
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var conns: [String: Conn] = [:]
    private var seen = Set<String>()
    private var queue: [AgentAskItem] = []
    private var panel: AskPanel?
    private var shownAt = Date.distantPast
    private var hoverKey: DispatchWorkItem?
    private var keyMonitor: Any?
    private var activation: NSObjectProtocol?
    private var auth: (id: String, ctx: LAContext)?     // the Touch ID sheet that is up, if any

    /// Touch ID usable right now? (Test builds can force "no".)
    private static func touchIDAvailable() -> Bool {
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    func start(model notch: NotchModel) {
        self.notch = notch
        let fm = FileManager.default
        for d in [base, asksDir, sockDir] {
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // Leftovers from a crash: the hooks that wrote them are long gone.
        for f in (try? fm.contentsOfDirectory(atPath: asksDir)) ?? [] { try? fm.removeItem(atPath: asksDir + "/" + f) }
        let fd = open(asksDir, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            src.setEventHandler { [weak self] in self?.schedule() }
            src.setCancelHandler { Darwin.close(fd) }
            src.resume()
            source = src
        }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.frontmostChanged() }
        reload()
    }

    /// The setting changed: publish (or withdraw) readiness. `jarvis-agent ask` only asks while this file names a live pid
    /// (and re-checks that pid against the connecting peer).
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
        for c in Array(conns.values) { finish(c, "pass", why: reason) }
        render()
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
        seen = seen.filter { live.contains($0) }
        // A hook that finished or was killed took its file with it: drop its connection and panel.
        for c in Array(conns.values) where !live.contains(c.id) { hookGone(c) }
        for name in names.sorted() {
            let id = String(name.dropLast(5))
            guard !seen.contains(id) else { continue }
            seen.insert(id)
            guard let sock = sockPath(file: asksDir + "/" + name, id: id), let fd = Self.connectUnix(sock) else { continue }
            let c = Conn(id: id, fd: fd)
            conns[id] = c
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            src.setEventHandler { [weak self] in self?.readable(c) }
            src.resume()
            c.source = src
            let t = DispatchWorkItem { [weak self] in
                guard let self, c.item == nil else { return }
                jarvisLog("agent-ask: no info from the hook in 2 s, giving up on \(id.prefix(12))")
                self.close(c)
            }
            c.infoTimeout = t
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: t)
        }
    }

    /// The ask file only names the socket; the only accepted place is <sockDir>/<id>.sock.
    private func sockPath(file: String, id: String) -> String? {
        guard id.range(of: "^[A-Za-z0-9_-]{1,60}$", options: .regularExpression) != nil,
              let d = FileManager.default.contents(atPath: file),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              (o["id"] as? String) == id, (o["sock"] as? String) == sockDir + "/\(id).sock" else { return nil }
        return sockDir + "/\(id).sock"
    }

    private func readable(_ c: Conn) {
        var tmp = [UInt8](repeating: 0, count: 4096)
        let n = read(c.fd, &tmp, tmp.count)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
        if n <= 0 { hookGone(c); return }                                   // the hook ended
        guard c.item == nil else { return }                                 // nothing else is expected after the info line
        c.buf.append(contentsOf: tmp[0..<n])
        if c.buf.count > 16_384 { close(c); return }
        guard let nl = c.buf.firstIndex(of: 10) else { return }
        c.infoTimeout?.cancel()
        guard let item = Self.parseInfo(c.buf[..<nl], id: c.id) else { jarvisLog("agent-ask: bad ask from the hook, ignored"); close(c); return }
        c.item = item
        if let why = refusal(for: item) { finish(c, "pass", why: why); return }
        queue.append(item)
        jarvisLog("agent-ask: shown \(item.tool) · \(item.project) (waits \(Int(item.wait)) s)")
        let w = DispatchWorkItem { [weak self] in self?.expire(c) }
        c.expiry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, item.deadline.timeIntervalSinceNow), execute: w)
        render()
    }

    private static func parseInfo(_ line: Data, id: String) -> AgentAskItem? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let tool = o["tool"] as? String, !tool.isEmpty else { return nil }
        let wait = min(45, max(3, o["wait"] as? Double ?? 20))
        return AgentAskItem(id: id, project: (o["project"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "agent",
                            tool: String(tool.prefix(40)), preview: String((o["preview"] as? String ?? "").prefix(120)),
                            term: o["term"] as? String ?? "", ts: Date(timeIntervalSince1970: o["ts"] as? Double ?? Date().timeIntervalSince1970),
                            wait: wait)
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
        for item in queue where inTerminal(item) { if let c = conns[item.id] { finish(c, "pass", why: "you switched to the terminal") } }
    }

    private func expire(_ c: Conn) {
        guard let item = c.item, queue.contains(where: { $0.id == item.id }) else { return }
        jarvisLog("agent-ask: timed out · \(item.tool) · \(item.project)")
        close(c)
    }

    private func hookGone(_ c: Conn) {
        if let item = c.item, queue.contains(where: { $0.id == item.id }) { jarvisLog("agent-ask: ended without us · \(item.tool) · \(item.project)") }
        close(c)
    }

    // MARK: Answers

    /// The ONLY place `allow` / `deny` / `pass` are chosen by the user (see the header). `allow` is only ever sent from
    /// `touchIDSucceeded`; here Allow input just starts the Touch ID check.
    private func answerCurrent(_ decision: String, event: NSEvent?, viaKey: Bool) {
        guard let item = queue.first, let c = conns[item.id] else { return }
        if decision == "allow" {
            guard model.canAllow else { return }
            if event == nil, !viaKey, NSWorkspace.shared.isVoiceOverEnabled {      // a VoiceOver press (the only accessibility path)
                startTouchID(c, item, source: "VoiceOver press"); return
            }
            guard Self.isHardware(event), let e = event else { return }
            if viaKey, Date().timeIntervalSince(shownAt) < 0.8 { return }
            startTouchID(c, item, source: "\(e.type.rawValue) · source pid 0 · \(Int((ProcessInfo.processInfo.systemUptime - e.timestamp) * 1000)) ms old")
        } else if viaKey, Date().timeIntervalSince(shownAt) < 0.8 { return }
        else { finish(c, decision, why: nil) }
    }

    private func startTouchID(_ c: Conn, _ item: AgentAskItem, source: String) {
        guard auth == nil else { return }
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""                       // no password fallback
        ctx.touchIDAuthenticationAllowableReuseDuration = 0   // every Allow needs a fresh fingerprint
        auth = (item.id, ctx)
        jarvisLog("agent-ask: touch id started · \(item.tool) · \(item.project) · input \(source)")
        let reason = "allow \(item.tool.prefix(30)) in \(item.project.prefix(30))"
        ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { [weak self] ok, err in
            DispatchQueue.main.async { self?.touchIDDone(ctx, item, ok, err) }
        }
    }

    private func touchIDDone(_ ctx: LAContext, _ item: AgentAskItem, _ ok: Bool, _ err: Error?) {
        guard let a = auth, a.ctx === ctx else { return }     // invalidated (deadline, terminal switch): nothing to do
        auth = nil
        guard ok, let c = conns[item.id], item.deadline.timeIntervalSinceNow > 0, queue.contains(where: { $0.id == item.id }) else {
            jarvisLog("agent-ask: touch id \(ok ? "too late" : "failed/cancelled (\((err as NSError?)?.code ?? 0))") · \(item.tool) · \(item.project)")
            return
        }
        jarvisLog("agent-ask: touch id ok")
        finish(c, "allow", why: nil)
    }

    /// True for a fresh event with source pid 0. NOT proof of a human: HID-tap CGEvents also have pid 0 (see header).
    private static func isHardware(_ e: NSEvent?) -> Bool {
        guard let e, let cg = e.cgEvent else {
            jarvisLog("agent-ask: ignored input with no event (not a click or key)"); return false
        }
        let pid = cg.getIntegerValueField(.eventSourceUnixProcessID)
        if pid != 0 { jarvisLog("agent-ask: ignored synthetic input from pid \(pid)"); return false }
        if ProcessInfo.processInfo.systemUptime - e.timestamp > 0.75 { jarvisLog("agent-ask: ignored a stale input event"); return false }
        return true
    }

    private func finish(_ c: Conn, _ decision: String, why: String?) {
        if let item = c.item {
            let by = why == nil ? "notch" : "app"
            jarvisLog("agent-ask: \(decision) · \(item.tool) · \(item.project) · by \(by)\(why.map { " (\($0))" } ?? "")")
            Self.audit(decision: decision, item: item, by: by, why: why)
        }
        let line = Array("\(decision)\n".utf8)
        _ = write(c.fd, line, line.count)
        close(c)
    }

    private func close(_ c: Conn) {
        guard conns[c.id] != nil else { return }
        conns[c.id] = nil
        c.infoTimeout?.cancel(); c.expiry?.cancel()
        if let a = auth, a.id == c.id { a.ctx.invalidate(); auth = nil; jarvisLog("agent-ask: touch id sheet closed (ask ended)") }
        c.source?.cancel()
        Darwin.close(c.fd)
        let before = queue.count
        queue.removeAll { $0.id == c.id }
        if queue.count != before { render() }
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

    private static func connectUnix(_ path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { Darwin.close(fd); return nil }
        withUnsafeMutablePointer(to: &addr.sun_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: bytes.count) { p in for (i, b) in bytes.enumerated() { p[i] = b } }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { Darwin.close(fd); return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    // MARK: Panel

    private func render() {
        if model.current?.id != queue.first?.id { model.canAllow = Self.touchIDAvailable() }
        model.current = queue.first
        model.more = max(0, queue.count - 1)
        if queue.isEmpty { hidePanel() } else { showPanel() }
    }

    private func showPanel() {
        if let p = panel, p.isVisible { reposition(p); return }
        let view = AgentAskView(model: model,
                                onAllow: { [weak self] e in self?.answerCurrent("allow", event: e, viaKey: false) },
                                onDeny: { [weak self] in self?.answerCurrent("deny", event: nil, viaKey: false) },
                                onTerminal: { [weak self] in if let c = self?.queue.first.flatMap({ self?.conns[$0.id] }) { self?.finish(c, "pass", why: "answered in terminal") } },
                                onHover: { [weak self] in self?.hover($0) })
        let host = FirstClickHostingView(rootView: view)
        let p = AskPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 150), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.sharingType = .none
        p.onKey = { [weak self] d, e in self?.answerCurrent(d, event: e, viaKey: true) }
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
        // ⌥⏎ allows, ⌥⎋ denies, from any app, only while a panel is up. A global monitor (not a hotkey) so the event's
        // source can be checked: synthetic ⌥⏎ is ignored.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard !e.isARepeat, e.modifierFlags.intersection([.command, .control, .option, .shift]) == .option else { return }
            switch Int(e.keyCode) {
            case kVK_Return, kVK_ANSI_KeypadEnter: self?.answerCurrent("allow", event: e, viaKey: true)
            case kVK_Escape: self?.answerCurrent("deny", event: e, viaKey: true)
            default: break
            }
        }
    }

    private func reposition(_ p: NSPanel) {
        guard let s = NotchDisplay.preferred() else { return }
        let bar = s.safeAreaInsets.top > 0 ? s.safeAreaInsets.top : s.frame.maxY - s.visibleFrame.maxY
        let f = p.frame
        p.setFrameOrigin(NSPoint(x: s.frame.midX - f.width / 2, y: s.frame.maxY - bar - 12 - f.height))
    }

    private func hidePanel() {
        hoverKey?.cancel(); hoverKey = nil
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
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
    var onKey: (String, NSEvent) -> Void = { _, _ in }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with e: NSEvent) {
        guard !e.isARepeat, e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return }
        switch Int(e.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: onKey("allow", e)
        case kVK_Escape: onKey("deny", e)
        default: break
        }
    }
    override func cancelOperation(_ sender: Any?) {}     // Esc is handled in keyDown once
}

struct AgentAskView: View {
    @ObservedObject var model: AgentAskModel
    var onAllow: (NSEvent?) -> Void      // the real mouse-up (nil for a VoiceOver press)
    var onDeny: () -> Void
    var onTerminal: () -> Void
    var onHover: (Bool) -> Void
    @State private var remaining: CGFloat = 1
    @State private var allowHover = false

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
                    if model.canAllow {
                        // Not a Button: nothing here answers to an accessibility press unless VoiceOver is on. The catcher
                        // passes the real mouse-up up; Allow only starts the Touch ID check.
                        HStack(spacing: 5) {
                            Image(systemName: "touchid").font(.system(size: 11, weight: .bold))
                            Text("Allow ⏎").font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(.black.opacity(0.85))
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(Capsule().fill(ion.opacity(allowHover ? 1 : 0.88)))
                        .overlay(AllowCatcher(onClick: onAllow, onHover: { allowHover = $0 }))
                    } else {
                        Button(action: onTerminal) {
                            Text("Answer in terminal").font(.system(size: 11.5, weight: .semibold)).foregroundColor(.white.opacity(0.85))
                                .padding(.horizontal, 11).padding(.vertical, 5).background(Capsule().fill(Color.white.opacity(0.12)))
                        }.buttonStyle(.plain)
                    }
                }
                if !model.canAllow {
                    Text("Touch ID needed to allow from here.").font(.system(size: 10.5)).foregroundColor(.white.opacity(0.45))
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

/// Click target for Allow. Receives the real `mouseUp` NSEvent (so its source pid can be checked) and is invisible to
/// accessibility unless VoiceOver is running: AXPress from scripts finds nothing to press.
private struct AllowCatcher: NSViewRepresentable {
    var onClick: (NSEvent?) -> Void
    var onHover: (Bool) -> Void
    func makeNSView(context: Context) -> CatcherNSView { CatcherNSView(onClick: onClick, onHover: onHover) }
    func updateNSView(_ v: CatcherNSView, context: Context) { v.onClick = onClick; v.onHover = onHover }

    final class CatcherNSView: NSView {
        var onClick: (NSEvent?) -> Void
        var onHover: (Bool) -> Void
        init(onClick: @escaping (NSEvent?) -> Void, onHover: @escaping (Bool) -> Void) {
            self.onClick = onClick; self.onHover = onHover
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { onHover(true) }
        override func mouseExited(with event: NSEvent) { onHover(false) }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            onClick(event)
        }
        override func isAccessibilityElement() -> Bool { NSWorkspace.shared.isVoiceOverEnabled }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityLabel() -> String? { "Allow" }
        override func accessibilityPerformPress() -> Bool {
            guard NSWorkspace.shared.isVoiceOverEnabled else { return false }
            onClick(nil); return true
        }
    }
}
