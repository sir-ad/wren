// FastActions — "open Slack", "volume 30", "lock my screen", "timer 10 minutes".
// Common system commands are recognised on the Mac and run through `wren-do`
// immediately (≈0.3–0.8 s), with no model in the loop. Anything that doesn't match a
// pattern cleanly goes to the normal path (Claude, which can also call wren-do).

import Foundation

struct FastAction {
    var args: [String]
    var phrase: String   // what we heard, for logs
}

enum FastActions {
    /// Installed app names (lower-cased, no ".app"), read once.
    static let installedApps: [String] = {
        ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
         NSString(string: "~/Applications").expandingTildeInPath].flatMap { dir in
            ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
                .filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)).lowercased() }
        }
    }()

    /// Only route "open X" when X is a website or matches an installed app; otherwise it's for Claude.
    static func isLaunchable(_ target: String) -> Bool {
        let t = target.lowercased().trimmingCharacters(in: .whitespaces)
        if t.contains(".") || t.hasPrefix("http") { return true }
        guard t.count >= 3 else { return false }
        let aliases = ["settings": "system settings", "teams": "microsoft teams", "outlook": "microsoft outlook",
                       "word": "microsoft word", "excel": "microsoft excel", "powerpoint": "microsoft powerpoint",
                       "chrome": "google chrome", "vs code": "visual studio code", "vscode": "visual studio code"]
        let name = aliases[t] ?? t
        return installedApps.contains { $0 == name || $0.hasPrefix(name) || $0.split(separator: " ").contains(Substring(name)) }
    }

    static var tool: String? {
        let p = NSString(string: "~/.local/bin/wren-do").expandingTildeInPath
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    /// `wren-do awake` arguments for "caffeine on/off [for N minutes|hours]". The duration is parsed here, never by a
    /// model: "30 minutes" → 30m, "2 hours" → 2h, "an hour" → 1h, "half an hour" → 30m, "1.5 hours" → 90m. Nil (so Claude
    /// decides) when a duration was said but isn't one of those, is under a minute or over a day, or goes with "off".
    static func awakeArgs(on: Bool, duration: String) -> [String]? {
        let d = duration.lowercased().trimmingCharacters(in: .whitespaces)
        if d.isEmpty { return ["awake", on ? "on" : "off"] }
        guard on, let re = try? NSRegularExpression(pattern: #"^(\d+(?:\.\d+)?|an?|half an?) ?(minutes?|mins?|m|hours?|hrs?|h)$"#),
              let r = re.firstMatch(in: d, range: NSRange(d.startIndex..., in: d)),
              let nr = Range(r.range(at: 1), in: d), let ur = Range(r.range(at: 2), in: d) else { return nil }
        let word = String(d[nr])
        let n = word == "half a" || word == "half an" ? 0.5 : (Double(word) ?? 1)
        let minutes = (d[ur].hasPrefix("h") ? n * 60 : n).rounded()
        guard minutes >= 1, minutes <= 1440 else { return nil }
        let m = Int(minutes)
        return ["awake", m % 60 == 0 ? "\(m / 60)h" : "\(m)m"]
    }

    /// Strict patterns only: a false positive would do the wrong thing on the user's Mac.
    static func parse(_ raw: String) -> FastAction? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines) // case kept for notes and reminders
        t = t.replacingOccurrences(of: #"(?i)^(hey |ok |okay )?(?:wren|jarvis)[,!.]?\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)^(please |can you |could you |would you )"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\s+(please|for me|now)$"#, with: "", options: .regularExpression)
        func m(_ p: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: "^" + p + "$", options: [.caseInsensitive]),
                  let r = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
            return (0..<r.numberOfRanges).map { i in
                Range(r.range(at: i), in: t).map { String(t[$0]) } ?? ""
            }
        }
        let a = { (args: [String]) in FastAction(args: args, phrase: raw) }

        // "open ABC-4155", "show XYZ 6445" → the Jira issue, instantly.
        if let g = m(#"(open|show|pull up|bring up|go to) (jira |the )?(ticket |story |issue |bug )?([a-z][a-z0-9]{1,9})( ?- ?| )(\d{1,6})"#),
           g[5].contains("-") || WorkProfile.jiraProjects.contains(g[4].uppercased()),
           let url = WorkProfile.jiraURL("\(g[4].uppercased())-\(g[6])") {
            return a(["open", url])
        }
        // "google payroll compliance 2026", "search the web for …" → results in the browser.
        if let g = m(#"(google|search (the web|google|online) for) (.{3,})"#) {
            let q = g[3].addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? g[3]
            return a(["open", "https://www.google.com/search?q=\(q)"])
        }
        // "turn on caffeine", "keep awake for 2 hours", "stop caffeine": the Mac stays awake, no model (audit F10).
        // Before the app-launch pattern below, which would open a Caffeine app if one is installed.
        if let g = m(#"(turn on|turn off|start|stop|enable|disable|keep) (the )?(caffeine|keep awake|stay awake)(?: for (.+))?"#)
            ?? m(#"(turn) (the )?(caffeine|keep awake|stay awake) (on|off)"#) {
            let verb = g[1].lowercased()
            let on = verb == "turn" ? g[4].lowercased() == "on" : ["turn on", "start", "enable", "keep"].contains(verb)
            return awakeArgs(on: on, duration: verb == "turn" ? "" : g[4]).map(a)
        }
        // "open Bluetooth settings", "switch to the Downloads window", "open report.pdf in Preview": deep links and
        // window/tab switches, before the app-launch pattern below claims them.
        if t.range(of: #"(?i)^(open|show|switch to|go to|bring up|take me to|jump to)\b"#, options: .regularExpression) != nil,
           let h = AppHands.voiceAction(t) { return a(["hands"] + h) }
        if let g = m(#"(open|launch|start|switch to|go to|bring up) (the )?(.+?)( app)?"#) {
            let target = g[3]
            // "open my calendar for tomorrow" is a question, not an app: keep it short.
            guard target.split(separator: " ").count <= 3, !target.contains(" for "), !target.contains(" and "),
                  Self.isLaunchable(target) else { return nil }   // "start 4b gestures" is a request, not an app
            return a(["open", target])
        }
        if let g = m(#"(quit|close) (the )?(.+?)( app)?"#), !["window", "this window"].contains(g[3].lowercased()),
           g[3].split(separator: " ").count <= 3, Self.isLaunchable(g[3]) { return a(["quit", g[3]]) }
        if let g = m(#"(set )?(the )?volume (to )?(\d{1,3})( percent|%)?"#) { return a(["volume", g[4]]) }
        if m(#"(turn )?(the )?volume up|louder|turn it up"#) != nil { return a(["volume", "up"]) }
        if m(#"(turn )?(the )?volume down|quieter|turn it down"#) != nil { return a(["volume", "down"]) }
        if m(#"mute|mute (the )?(sound|audio|volume)"#) != nil { return a(["volume", "mute"]) }
        if m(#"unmute|unmute (the )?(sound|audio|volume)"#) != nil { return a(["volume", "unmute"]) }
        if let g = m(#"(turn |switch )?(on|off) dark mode|dark mode (on|off)|(turn |switch )?dark mode (on|off)"#) {
            let v = [g[2], g[3], g[5]].map { $0.lowercased() }.first { $0 == "on" || $0 == "off" } ?? "toggle"
            return a(["dark", v])
        }
        if m(#"(switch to |go )?(light mode|dark mode)"#) != nil { return a(["dark", t.lowercased().contains("light") ? "off" : "on"]) }
        if m(#"(play|resume)( (the )?music)?"#) != nil { return a(["media", "play"]) }
        if m(#"(pause|stop)( (the )?music)?"#) != nil { return a(["media", "pause"]) }
        if m(#"(next|skip)( (the )?(song|track))?"#) != nil { return a(["media", "next"]) }
        if m(#"(previous|last|go back)( (the )?(song|track))"#) != nil { return a(["media", "previous"]) }
        if m(#"lock( (my|the))?( screen| mac| computer)?"#) != nil { return a(["lock"]) }
        if m(#"(take a )?screenshot( of (the|this) window)?"#) != nil {
            return a(t.lowercased().contains("window") ? ["screenshot", "window"] : ["screenshot"])
        }
        if let g = m(#"(set (a |an )?)?timer (for )?(\d+(\.\d+)?) ?(minutes?|mins?|m)( (for|called) (.+))?"#) {
            return a(["timer", g[4], g[9]].filter { !$0.isEmpty })
        }
        if let g = m(#"(?:remind me|remember) to (.+?) (in|at) (\d{1,2}(:\d{2})?)( ?(minutes?|mins?|am|pm))?"#) {
            if g[2].lowercased() == "in" { return a(["remind", g[1], "--in", g[3]]) }
            var hhmm = g[3].contains(":") ? g[3] : g[3] + ":00"
            if g[6].lowercased() == "pm", let h = Int(hhmm.split(separator: ":")[0]), h < 12 {
                hhmm = "\(h + 12):" + hhmm.split(separator: ":")[1]
            }
            return a(["remind", g[1], "--at", hhmm])
        }
        if let g = m(#"(take a note|note down|make a note)[:,]? (.+)"#) { return a(["note", g[2]]) }
        if let g = m(#"(turn )?(wi-?fi|wifi) (on|off)|turn (on|off) (the )?(wi-?fi|wifi)"#) {
            return a(["wifi", (g[3].isEmpty ? g[4] : g[3]).lowercased()])
        }
        if m(#"(make (this|it) )?full ?screen|go full ?screen"#) != nil { return a(["window", "fullscreen"]) }
        if m(#"minimi[sz]e( (this|the) window)?"#) != nil { return a(["window", "minimize"]) }
        if let g = m(#"run (the |my )?shortcut (.+)"#) { return a(["shortcut", g[2]]) }
        // "remember what I asked yesterday" is a question, "remember to call Tara" a reminder without a time:
        // both go to Claude. Only statements become facts.
        if m(#"remember (what|when|where|who|why|how|if|whether|which|to)\b.*"#) != nil { return nil }
        if let g = m(#"remember (that )?(.{4,})"#) { return a(["remember", g[2]]) }
        // "forget that" right after a receipt undoes it; "forget that I …/my …" drops a named fact.
        // "forget it" means "never mind" and is left alone.
        if m(#"forget (that|what i (just )?(said|told you)|the last (one|thing))"#) != nil, Memory.recentlyRemembered {
            return a(["forget", "last"])
        }
        if let g = m(#"forget (that )?((i|my|me|about) .{3,})"#) { return a(["forget", g[2]]) }
        // In-app commands nothing above claimed: "new note in Notes", "export as PDF" (the front app's own menu
        // item, said exactly), "open Bluetooth settings", "switch to the Inbox tab". AppHands resolves them
        // locally (menus via Accessibility, cached per app version) and returns nil unless it's confident.
        if let h = AppHands.voiceAction(t) { return a(["hands"] + h) }
        return nil
    }

    /// Runs it; returns the line to say.
    static func run(_ action: FastAction) -> (ok: Bool, line: String) {
        if action.args.first == "hands" { return AppHands.runVoice(Array(action.args.dropFirst())) }   // in-process, ~50–150 ms
        guard let tool else { return (false, "My action tool isn't installed.") }
        let r = runProcess(tool, action.args, timeout: 30)
        let line = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return (r.code == 0, line.isEmpty ? (r.code == 0 ? "Done." : "That didn't work.") : line)
    }
}
