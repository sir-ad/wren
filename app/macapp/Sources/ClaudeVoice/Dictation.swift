// Dictation (Wispr-Flow-style), work context, vocabulary and the screen-share
// guard. Everything here uses the Accessibility permission ClaudeVoice already
// has: no screen recording, no network except the optional Claude polish.

import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Work context (frontmost app, window title, selected text)

struct WorkContext {
    var app: String?
    var bundle: String?
    var window: String?
    var selection: String?

    /// Prepended to a Jarvis question so "summarise this" / "reply to this" work.
    var promptPrefix: String? {
        guard app != nil || selection != nil else { return nil }
        var s = "[Context, captured when I started talking. Use it only if my request refers to it.]\n"
        if let app { s += "Frontmost app: \(app)" + (window.map { " — window: \($0)" } ?? "") + "\n" }
        if let selection { s += "Selected text:\n\"\"\"\n\(selection)\n\"\"\"\n" }
        return s + "\n"
    }
}

enum ContextReader {
    private static let selfBundle = Bundle.main.bundleIdentifier

    static func capture() -> WorkContext {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != selfBundle else { return WorkContext() }
        var ctx = WorkContext(app: app.localizedName, bundle: app.bundleIdentifier)
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        if let win: AXUIElement = copy(axApp, kAXFocusedWindowAttribute),
           let title: String = copy(win, kAXTitleAttribute), !title.isEmpty {
            ctx.window = String(title.prefix(140))
        }
        if let el: AXUIElement = copy(axApp, kAXFocusedUIElementAttribute) {
            let subrole: String? = copy(el, kAXSubroleAttribute)
            if subrole != (kAXSecureTextFieldSubrole as String),   // never read password fields
               let sel: String = copy(el, kAXSelectedTextAttribute) {
                let t = sel.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { ctx.selection = String(t.prefix(4000)) }
            }
        }
        return ctx
    }

    static func copy<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v else { return nil }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            return (v as! AXUIElement) as? T
        }
        return v as? T
    }

    static func windowTitles(pid: pid_t) -> [String] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v) == .success,
              let wins = v as? [AXUIElement] else { return [] }
        return wins.prefix(40).compactMap { w in
            let t: String? = copy(w, kAXTitleAttribute)
            return t
        }
    }
}

// MARK: - Vocabulary (names and jargon that speech-to-text should get right)

enum Vocabulary {
    static let file = NSString(string: "~/.jarvis/vocabulary.txt").expandingTildeInPath
    private static let agendaFile = NSString(string: "~/.jarvis/preflight/agenda.json").expandingTildeInPath

    static func ensureFile() {
        guard !FileManager.default.fileExists(atPath: file) else { return }
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        let seed = """
        # One term per line. Jarvis and dictation use these to spell names and jargon correctly.
        # Today's meeting attendees are added automatically.
        Acme
        Jarvis
        Claude
        Jira
        Confluence
        Meetily
        PRD
        Timekeep
        Kiosk
        """
        try? seed.write(toFile: file, atomically: true, encoding: .utf8)
    }

    /// Whisper `--prompt` text: biases recognition toward these spellings.
    static func whisperPrompt() -> String {
        ensureFile()
        var terms: [String] = []
        if let s = try? String(contentsOfFile: file, encoding: .utf8) {
            terms += s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        }
        if let d = FileManager.default.contents(atPath: agendaFile),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let ms = obj["meetings"] as? [[String: Any]] {
            for m in ms {
                for a in (m["attendees"] as? [String]) ?? [] {
                    let base = a.contains("@") ? String(a.split(separator: "@")[0]).replacingOccurrences(of: ".", with: " ") : a
                    let name = base.split(separator: " ").map { w in w.prefix(1).uppercased() + w.dropFirst() }
                        .joined(separator: " ").replacingOccurrences(of: ". ", with: " ")
                    terms.append(name)
                }
            }
        }
        var seen = Set<String>(), out: [String] = []
        for t in terms where seen.insert(t.lowercased()).inserted { out.append(t) }
        let joined = out.joined(separator: ", ")
        return String(joined.prefix(700))
    }
}

// MARK: - Cleanup of dictated text

enum DictationCleanup {
    static func local(_ raw: String) -> String {
        var s = raw
        // whisper artifacts like [BLANK_AUDIO], (music), [inaudible]
        s = s.replacingOccurrences(of: #"\[[^\]]*\]|\((?:music|applause|laughs?|silence|inaudible)[^)]*\)"#,
                                   with: "", options: [.regularExpression, .caseInsensitive])
        // fillers
        s = s.replacingOccurrences(of: #"(?i)\b(?:um+|uh+|erm+|uhm+|hmm+)\b[,.]?\s*"#, with: "", options: .regularExpression)
        // "scratch that" drops the sentence before it (and itself)
        if s.range(of: #"(?i)\bscratch that\b"#, options: .regularExpression) != nil {
            var kept: [String] = []
            for sentence in sentences(s) {
                if sentence.range(of: #"(?i)\bscratch that\b"#, options: .regularExpression) != nil {
                    if !kept.isEmpty { kept.removeLast() }
                } else {
                    kept.append(sentence)
                }
            }
            s = kept.joined(separator: " ")
        }
        // spoken line breaks (keep the full stop before them, drop a stray comma)
        s = s.replacingOccurrences(of: #"(?i),?\s*\bnew paragraph\b[,.]?\s*"#, with: "\n\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i),?\s*\bnew line\b[,.]?\s*"#, with: "\n", options: .regularExpression)
        // whitespace and punctuation spacing
        s = s.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #" +([,.!?;:])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #" *\n *"#, with: "\n", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // capitalise the start of each line
        s = s.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let f = line.first else { return String(line) }
            return f.uppercased() + line.dropFirst()
        }.joined(separator: "\n")
        return s
    }

    /// Splits on sentence ends while keeping the punctuation with each sentence.
    private static func sentences(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        for ch in s {
            cur.append(ch)
            if ".!?".contains(ch) {
                out.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""
            }
        }
        let tail = cur.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { out.append(tail) }
        return out
    }

    static func polishPrompt(_ text: String, app: String?) -> String {
        """
        Rewrite this dictated text so it reads as if typed\(app.map { " into \($0)" } ?? ""). \
        Fix grammar, punctuation and capitalisation, remove filler words, false starts and repetitions. \
        Keep the speaker's wording, meaning, tone and language; do not add, answer or summarise anything. \
        Keep line breaks. Output ONLY the rewritten text, nothing else.

        \(text)
        """
    }
}

// MARK: - Paste into the focused app, then restore the clipboard

enum TextInserter {
    static func insert(_ text: String) {
        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let v = item.data(forType: t) { d[t] = v } }
            return d
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        let marker = pb.changeCount

        let src = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard pb.changeCount == marker else { return } // something else copied meanwhile
            pb.clearContents()
            let items = saved.map { d -> NSPasteboardItem in
                let it = NSPasteboardItem()
                for (t, v) in d { it.setData(v, forType: t) }
                return it
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
    }
}

// MARK: - Fn (Globe) key: hold to dictate, double-tap to lock hands-free

final class FnMonitor {
    var onStart: () -> Void = {}
    var onStop: () -> Void = {}
    var onCancel: () -> Void = {}
    private(set) var active = false
    private var locked = false
    private var downAt: Date?
    private var lastTapUp: Date?
    private var monitors: [Any] = []

    static let fnKeyCode: UInt16 = 63

    func start() {
        let flags: (NSEvent) -> Void = { [weak self] e in self?.handleFlags(e) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { flags($0); return $0 }) { monitors.append(l) }
        // Fn + another key (e.g. Fn+arrow, Fn+F5) is a shortcut, not dictation.
        let keys: (NSEvent) -> Void = { [weak self] _ in self?.otherKey() }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keys) { monitors.append(g) }
    }

    private func handleFlags(_ e: NSEvent) {
        guard e.keyCode == Self.fnKeyCode else { return }
        let down = e.modifierFlags.contains(.function)
        DispatchQueue.main.async {
            if down {
                self.downAt = Date()
                if self.locked {                       // tap while locked = stop
                    self.locked = false
                    self.finish()
                    return
                }
                if let up = self.lastTapUp, Date().timeIntervalSince(up) < 0.35, self.active {
                    self.locked = true                 // second quick tap = hands-free
                    return
                }
                if !self.active { self.active = true; self.onStart() }
            } else {
                guard self.active, !self.locked else { return }
                let held = Date().timeIntervalSince(self.downAt ?? Date())
                if held < 0.22 {
                    // quick tap: wait briefly to see if it's a double-tap
                    self.lastTapUp = Date()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                        if self.active && !self.locked { self.cancel() }
                    }
                } else {
                    self.finish()
                }
            }
        }
    }

    private func otherKey() {
        DispatchQueue.main.async {
            guard self.active, !self.locked else { return }
            self.cancel()
        }
    }

    private func finish() { active = false; onStop() }
    private func cancel() { active = false; locked = false; onCancel() }
    var isLocked: Bool { locked }
}

// MARK: - Screen-share guard

/// Watches meeting/browser apps for their "you are sharing" bars and windows.
/// When one is up, the notch is removed from the screen entirely.
final class ScreenShareGuard {
    var onChange: (Bool) -> Void = { _ in }
    private(set) var sharing = false
    var manualHide = false { didSet { evaluate() } }
    private var timer: Timer?

    private let watched: Set<String> = [
        "com.microsoft.teams2", "com.microsoft.teams", "us.zoom.xos", "com.google.Chrome",
        "com.microsoft.edgemac", "com.apple.Safari", "company.thebrowser.Browser", "com.brave.Browser",
        "org.mozilla.firefox", "com.tinyspeck.slackmacgap", "com.cisco.webexmeetingsapp",
        "Cisco-Systems.Spark", "com.hnc.Discord", "com.apple.FaceTime",
    ]
    private let patterns = [
        "is sharing your screen", "is sharing a window", "is sharing a tab", "is sharing this tab",
        "sharing your screen", "you're sharing", "you are sharing", "you are screen sharing",
        "screen sharing", "sharing control bar", "presenter toolbar", "stop sharing",
        "zoom share", "share toolbar", "you're presenting", "you are presenting", "presenting to",
    ]

    func start() {
        let t = Timer(timeInterval: 1.2, repeats: true) { [weak self] _ in self?.evaluate() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        evaluate()
    }

    func evaluate() {
        let now = manualHide || detect()
        if now != sharing {
            sharing = now
            onChange(now)
        }
    }

    private func detect() -> Bool { !matches().isEmpty }

    /// Window titles that look like an active share.
    func matches() -> [String] {
        var hits: [String] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let b = app.bundleIdentifier, watched.contains(b) else { continue }
            for title in ContextReader.windowTitles(pid: app.processIdentifier) {
                let t = title.lowercased()
                if patterns.contains(where: { t.contains($0) }) { hits.append("\(app.localizedName ?? b): \(title)") }
            }
        }
        return hits
    }

    /// For tuning: what the watched apps' windows are called right now.
    func diagnose() -> String {
        var lines = ["Screen-share check at \(Date())", "sharing detected: \(detect())", ""]
        for app in NSWorkspace.shared.runningApplications {
            guard let b = app.bundleIdentifier, watched.contains(b) else { continue }
            lines.append("\(app.localizedName ?? b) [\(b)]")
            for t in ContextReader.windowTitles(pid: app.processIdentifier) { lines.append("   • \(t)") }
        }
        return lines.joined(separator: "\n")
    }
}
