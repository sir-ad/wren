// Persona — what makes Jarvis feel like JARVIS beyond the voice itself:
//  • Persona: how it addresses you, a wit dial, answer length. Changed by talking to it
//    ("call me Alex", "use sir", "stop the jokes", "be more detailed").
//  • Acks: instant "Right away." / "One moment." in the same voice, played the moment a
//    slow (cloud/tool) answer starts, so there's never dead air.
//  • Ducker: music dips while Jarvis speaks and comes back after.

import AppKit

// MARK: - Persona settings

enum Persona {
    private static let d = UserDefaults.standard

    /// "name" (default: your first name, used sparingly), "sir", or "none".
    static var address: String {
        get { d.string(forKey: "persona.address") ?? "name" }
        set { d.set(newValue, forKey: "persona.address") }
    }
    static var name: String {
        get { d.string(forKey: "persona.name") ?? (NSFullUserName().split(separator: " ").first.map(String.init) ?? "") }
        set { d.set(newValue, forKey: "persona.name") }
    }
    /// 0 = straight, 1 = a dry remark now and then (default), 2 = more wit.
    static var wit: Int {
        get { d.object(forKey: "persona.wit") as? Int ?? 1 }
        set { d.set(max(0, min(2, newValue)), forKey: "persona.wit") }
    }
    /// "short" (default, ≤2 spoken sentences) or "detailed".
    static var length: String {
        get { d.string(forKey: "persona.length") ?? "short" }
        set { d.set(newValue, forKey: "persona.length") }
    }

    /// Appended to the system prompt every turn.
    static var promptLine: String {
        let addr: String
        switch address {
        case "sir": addr = "Address the user as \"sir\" occasionally: at most once every three or four replies, only at the start or end of a sentence, never on bad news."
        case "none": addr = "Don't address the user by any name or title."
        default: addr = "Use the user's first name, \(name), rarely: greetings and warnings only. Never call them \"sir\"."
        }
        let witLine = ["No humour at all: plain and precise.",
                       "At most one dry, understated remark every few replies, only when stakes are low. Wit comes from calm phrasing, never jokes.",
                       "A dry, understated remark is welcome about every other reply when stakes are low. Never at the user's expense."][wit]
        let len = length == "detailed"
            ? "The user prefers fuller spoken answers: up to five sentences."
            : "Spoken answers are at most two sentences unless asked; put detail in a widget."
        return "\n\nPERSONA: \(addr) \(witLine) \(len)"
    }

    /// Talking to Jarvis about Jarvis. Returns the reply if it was a persona command.
    static func handle(_ raw: String) -> String? {
        var t = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: #"^(hey |ok )?(jarvis|jarwiz)[,!. ]*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
        func m(_ p: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: "^" + p + "$"),
                  let r = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
            return (0..<r.numberOfRanges).map { Range(r.range(at: $0), in: t).map { String(t[$0]) } ?? "" }
        }
        if m(#"(call me|address me as|use) sir|you can call me sir"#) != nil { address = "sir"; return "Very good, sir." }
        if m(#"(drop|stop|no more|don'?t (say|call me)) (the )?sir|stop calling me sir"#) != nil { address = "name"; return "Understood. I'll keep it to your name." }
        if let g = m(#"(call me|my name is) ([a-z]+)"#), g[2] != "sir" {
            name = g[2].capitalized; address = "name"; return "Noted, \(name)."
        }
        if m(#"don'?t call me anything|no names"#) != nil { address = "none"; return "As you like." }
        if m(#"(stop|no more|cut) (the )?(jokes|humou?r|wit)|be serious|no jokes"#) != nil { wit = 0; return "Understood. Straight answers from here." }
        if m(#"(be|a bit) (funnier|more witty|wittier)|more (humou?r|wit|jokes)"#) != nil { wit = 2; return "I'll do my best. No promises on quality." }
        if m(#"(normal|less) (humou?r|wit|jokes)"#) != nil { wit = 1; return "Back to the usual." }
        if m(#"(too long|shorter( answers)?|be (brief|briefer|concise)|keep it short)"#) != nil { length = "short"; return "Shorter it is." }
        if m(#"(be more detailed|more detail|longer answers|explain more)"#) != nil { length = "detailed"; return "I'll give you more." }
        return nil
    }
}

// MARK: - Instant acknowledgements

enum Acks {
    static let phrases = ["Right away.", "One moment.", "Checking.", "On it.", "Very good."]
    private static var last = -1
    private static var dir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClaudeVoice/acks-\(NeuralVoice.voiceName)", isDirectory: true)
    }

    /// Acknowledgements that say what Jarvis is about to do (rendered once, like the generic ones).
    static let contextual: [(key: String, pattern: String, phrase: String)] = [
        ("calendar", #"\b(calendar|meeting|meetings|schedule|free|busy|tomorrow|agenda|invite)\b"#, "Checking your calendar."),
        ("jira", #"\b(jira|ticket|tickets|story|stories|bug|bugs|sprint|epic|backlog)\b"#, "Pulling up Jira."),
        ("messages", #"\b(mail|email|emails|inbox|teams|chat|chats|message|messages|reply)\b"#, "Going through your messages."),
        ("web", #"\b(look up|search|google|website|site|online|price|pricing|news|latest)\b"#, "Looking it up."),
        ("explain", #"\b(explain|how does|how do|why|compare|walk me through|difference)\b"#, "Let me lay that out."),
        ("numbers", #"\b(numbers|report|data|metrics|attrition|trend|growth|revenue|count)\b"#, "Crunching that."),
        ("setup", #"\b(set up|setup|open .+ and|start my|get .+ ready|prepare)\b"#, "Setting that up."),
    ]

    /// The acknowledgement that fits the request, if one does and it's rendered.
    static func fitting(_ request: String) -> URL? {
        let t = request.lowercased()
        for c in contextual where t.range(of: c.pattern, options: .regularExpression) != nil {
            let u = dir.appendingPathComponent("ctx-\(c.key).wav")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// Render the phrases once per voice (in the background, ~3 s total).
    static func prepare() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for c in contextual {
            let target = dir.appendingPathComponent("ctx-\(c.key).wav")
            if FileManager.default.fileExists(atPath: target.path) { continue }
            NeuralVoice.shared.render(c.phrase, voice: NeuralVoice.voiceName, pause: 0.05) { url in
                guard let url else { return }
                try? FileManager.default.moveItem(at: url, to: target)
            }
        }
        for (i, p) in phrases.enumerated() {
            let target = dir.appendingPathComponent("\(i).wav")
            if FileManager.default.fileExists(atPath: target.path) { continue }
            NeuralVoice.shared.render(p, voice: NeuralVoice.voiceName, pause: 0.05) { url in
                guard let url else { return }
                try? FileManager.default.moveItem(at: url, to: target)
            }
        }
    }

    /// A different phrase each time (never the same twice in a row).
    static func next() -> URL? {
        let available = phrases.indices.filter { FileManager.default.fileExists(atPath: dir.appendingPathComponent("\($0).wav").path) }
        guard !available.isEmpty else { return nil }
        var i = available.randomElement()!
        if available.count > 1, i == last { i = available.first { $0 != last }! }
        last = i
        return dir.appendingPathComponent("\(i).wav")
    }
}

// MARK: - Ducking other audio while Jarvis speaks

final class Ducker {
    static let shared = Ducker()
    private let queue = DispatchQueue(label: "jarvis.ducker")
    private var saved: [String: Int] = [:]   // app → its volume before we ducked
    private var restoreWork: DispatchWorkItem?

    /// Lower Spotify / Music (only if they're running and playing) to ~25% of their volume.
    func duck() {
        restoreWork?.cancel()
        queue.async {
            guard self.saved.isEmpty else { return }
            let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            for (app, bundle) in [("Spotify", "com.spotify.client"), ("Music", "com.apple.Music")] where running.contains(bundle) {
                guard let state = self.run("tell application \"\(app)\" to get player state as string"),
                      state.contains("playing"),
                      let v = Int(self.run("tell application \"\(app)\" to get sound volume") ?? "") else { continue }
                self.saved[app] = v
                _ = self.run("tell application \"\(app)\" to set sound volume to \(max(5, v / 4))")
            }
        }
    }

    /// Bring them back shortly after speech ends (so back-to-back sentences don't pump).
    func restore() {
        restoreWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.queue.async {
                for (app, v) in self.saved { _ = self.run("tell application \"\(app)\" to set sound volume to \(v)") }
                self.saved = [:]
            }
        }
        restoreWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    private func run(_ src: String) -> String? {
        var err: NSDictionary?
        let out = NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil ? out?.stringValue : nil
    }
}
