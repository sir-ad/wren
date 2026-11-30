// VoiceIntent — Jev reads a spoken command when the strict patterns in FastActions don't match.
//
// TypeSafe's "speculative fan-out": ONE request asks every question at once (what kind of request,
// which Mac action, which installed app, is it several things, is the object a work item, is there
// exactly one target), ~0.5 s. Code then acts only when the probabilities clear thresholds that rise
// with risk; everything else goes to Claude unchanged. Jev never makes up arguments: numbers come
// from the words in code, and anything needing free text (reminders, notes) goes to Claude.
//
// Calibrated on 51 phrasings (2026-11-20): "fire up teams", "kill the wifi", "turn it down a notch",
// "go back a track" act; "start 4b gestures", "pause the deploy for ABC-4155", "lock the scope for the
// NFR", "open teams and message Ken", "quit everything except teams" go to Claude.

import Foundation

enum VoiceIntent {
    private static let actions: [String: String] = [
        "open_app": "Open, launch, switch to or bring forward an application",
        "quit_app": "Quit or close an application",
        "volume_set": "Set the volume to a specific level", "volume_up": "Make the sound louder",
        "volume_down": "Make the sound quieter", "mute": "Mute the sound", "unmute": "Unmute the sound",
        "media_play": "Play or resume music or media", "media_pause": "Pause or stop music or media",
        "media_next": "Skip to the next song or track", "media_previous": "Go back to the previous song or track",
        "dark_on": "Turn dark mode on", "dark_off": "Turn dark mode off (light mode)",
        "lock": "Lock the Mac's screen", "screenshot": "Take a screenshot",
        "wifi_on": "Turn Wi-Fi on", "wifi_off": "Turn Wi-Fi off",
        "awake_on": "Keep the Mac awake (caffeine, stay awake, stop it sleeping), now or for a while",
        "awake_off": "Stop keeping the Mac awake (turn caffeine off, let it sleep again)",
        "fullscreen": "Make the current window full screen", "minimize": "Minimise or hide the current window",
        "close_window": "Close the current window", "timer": "Start a countdown timer",
        "reminder": "Create a reminder", "note": "Write a note", "shortcut": "Run one of the user's Shortcuts",
        "none": "None of these: not a Mac control command",
    ]

    /// Display names of installed apps (Jarvis's own helpers left out).
    private static let apps: [String] = {
        let skip: Set<String> = ["ClaudeVoice", "Claude Code URL Handler", "Microsoft Defender Shim", "JarvisScreenpipe"]
        let names = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                     NSString(string: "~/Applications").expandingTildeInPath].flatMap { dir in
            ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        }
        return Array(Set(names).subtracting(skip)).sorted()
    }()

    /// Worth asking? Short, not a question, nothing selected. (Questions go straight to Claude: no added 0.5 s.)
    static func worthAsking(_ text: String, hasSelection: Bool) -> Bool {
        guard Jev.isAvailable, !hasSelection else { return false }
        let t = Briefing.clean(text)
        let words = t.split(separator: " ")
        guard (1...12).contains(words.count) else { return false }
        return t.range(of: #"^(what|who|when|where|why|how|which|whose|is|are|am|was|were|do|does|did|should|tell me|explain|summari[sz]e|draft|write|find|check|prep|brief|give me|show me|any|have|has)\b"#,
                       options: .regularExpression) == nil
    }

    /// A vetted action, or nil (→ Claude). Blocking, ~0.5 s; call off the main thread.
    static func decide(_ text: String) -> FastAction? {
        let qs: [String: [String: Any]] = [
            "kind": Jev.choice("The user said `utterance` to a voice assistant on their Mac. What is it?", [
                "mac_control": "A command to control the Mac itself right now: apps, sound, music playback, dark mode, lock, screenshot, Wi-Fi, windows, keeping it awake, a timer, a reminder or a note",
                "assistant": "A request for information, analysis, writing, or work about people, meetings, projects, Jira, mail, documents or the web",
                "chat": "Small talk, thanks, or a reaction with no request"]),
            "action": Jev.choice("Which single Mac action does `utterance` ask for? Answer none unless it literally asks the Mac to do one of these.", actions),
            "app": Jev.choice("Which of these installed Mac applications does `utterance` name? Answer none if it names no application in the list.",
                              Dictionary(uniqueKeysWithValues: apps.map { ($0, $0) }).merging(["none": "No application in this list is named"]) { a, _ in a }),
            "multi": Jev.noul("Does `utterance` ask for more than one separate thing?"),
            "single": Jev.noul("Does `utterance` name exactly one application, sound, window or setting as the thing to act on, with no 'all', 'everything', 'except', 'other' or other condition?"),
            "work": Jev.noul("Is the thing `utterance` wants opened, closed, paused, muted, locked or played a work item (a document, ticket, deploy, project, topic, person, scope or conversation) rather than an app, the sound, music, the screen or a window?"),
        ]
        // 1.3 s: every answer in the log came within 1.17 s; failures sat out the whole 2.5 s.
        guard let a = Jev.ask(state: ["utterance": text], questions: qs, timeout: 1.3, purpose: "voice command") else { return nil }
        func p(_ q: String) -> Double {
            guard let x = a[q], let c = x.choice else { return 0 }
            return x.probabilities[c] ?? 0
        }
        let kind = a["kind"]?.choice, action = a["action"]?.choice ?? "none", app = a["app"]?.choice ?? "none"
        let multi = a["multi"]?.noul ?? 1, single = a["single"]?.noul ?? 0, work = a["work"]?.noul ?? 1
        let summary = String(format: "%@ %.2f · %@ %.2f · app %@ %.2f · multi %.2f single %.2f work %.2f",
                             kind ?? "?", p("kind"), action, p("action"), app, p("app"), multi, single, work)
        // Shared gate: clearly a Mac command, one thing, not about a work item.
        guard kind == "mac_control", p("kind") >= 0.9, multi < 0.5, work < 0.5, action != "none" else {
            jarvisLog("voice intent: to Claude (\(summary))"); return nil
        }
        let pa = p("action")
        let mk = { (args: [String]) -> FastAction? in
            jarvisLog("voice intent: \(args.joined(separator: " ")) (\(summary))")
            return FastAction(args: args, phrase: text)
        }
        let lower = text.lowercased()
        func number() -> String? {
            guard let r = lower.range(of: #"\b\d{1,3}\b"#, options: .regularExpression) else { return nil }
            return String(lower[r])
        }
        switch action {
        case "open_app" where pa >= 0.85 && app != "none" && p("app") >= 0.8 && single >= 0.5:
            return mk(["open", app])
        case "quit_app" where pa >= 0.95 && app != "none" && p("app") >= 0.9 && single >= 0.8:
            return mk(["quit", app])
        case "volume_set" where pa >= 0.85:
            guard let n = number(), let v = Int(n), v <= 100 else { break }
            return mk(["volume", String(v)])
        case "volume_up" where pa >= 0.85: return mk(["volume", "up"])
        case "volume_down" where pa >= 0.85: return mk(["volume", "down"])
        case "mute" where pa >= 0.85: return mk(["volume", "mute"])
        case "unmute" where pa >= 0.85: return mk(["volume", "unmute"])
        case "media_play" where pa >= 0.85: return mk(["media", "play"])
        case "media_pause" where pa >= 0.85: return mk(["media", "pause"])
        case "media_next" where pa >= 0.85: return mk(["media", "next"])
        case "media_previous" where pa >= 0.85: return mk(["media", "previous"])
        case "dark_on" where pa >= 0.85: return mk(["dark", "on"])
        case "dark_off" where pa >= 0.85: return mk(["dark", "off"])
        case "screenshot" where pa >= 0.85: return mk(lower.contains("window") ? ["screenshot", "window"] : ["screenshot"])
        case "fullscreen" where pa >= 0.85: return mk(["window", "fullscreen"])
        case "minimize" where pa >= 0.85: return mk(["window", "minimize"])
        // Riskier (loses your place or your connection): higher bar, and clearly not a work item.
        case "lock" where pa >= 0.95 && work < 0.3: return mk(["lock"])
        case "wifi_on" where pa >= 0.9: return mk(["wifi", "on"])
        case "wifi_off" where pa >= 0.95 && work < 0.3: return mk(["wifi", "off"])
        case "close_window" where pa >= 0.95 && work < 0.3: return mk(["window", "close"])
        case "awake_on" where pa >= 0.85, "awake_off" where pa >= 0.85:
            // "for 2 hours" is read in code. "until 5", "for the call" or any other wording of a time goes to Claude.
            var duration = ""
            if action == "awake_on", let r = lower.range(of: #"\b(for|until|till|up to)\b.*$"#, options: .regularExpression) {
                guard lower[r].hasPrefix("for ") else { break }
                duration = String(lower[r].dropFirst(4))
            }
            guard let args = FastActions.awakeArgs(on: action == "awake_on", duration: duration) else { break }
            return mk(args)
        case "timer" where pa >= 0.85:
            // Minutes from the words, in code ("10 minute", "1.5 hours"); none → Claude.
            guard let r = lower.range(of: #"(\d+(\.\d+)?)\s*(minutes?|mins?|hours?|hrs?|h)\b"#, options: .regularExpression) else { break }
            let m = String(lower[r])
            let v = Double(m.prefix { "0123456789.".contains($0) }) ?? 0
            let minutes = m.contains("h") ? v * 60 : v
            guard minutes > 0, minutes <= 600 else { break }
            return mk(["timer", minutes == minutes.rounded() ? String(Int(minutes)) : String(minutes)])
        default: break   // reminder / note / shortcut need free text: Claude does those (it can call jarvis-do)
        }
        jarvisLog("voice intent: to Claude, below the bar (\(summary))")
        return nil
    }

    // MARK: Self-check (--intent-check)

    /// The phrasings `--intent-check` runs: the calibration set, plus the caffeine verbs (audit F10).
    static let checkPhrases = ["fire up teams", "turn it down a notch", "go back a track", "set a 10 minute timer for tea", "volume to 40",
                               "start 4b gestures", "pause the deploy for ABC-4155", "quit everything except teams", "open teams and message Ken",
                               "lock the scope for the NFR", "what's on my calendar",
                               "keep my mac awake", "keep my mac awake for 2 hours", "stop it from sleeping", "let the mac sleep again",
                               "keep the mac awake until five"]

    /// Phrases the strict FastActions pattern must turn into `jarvis-do awake …`, and ones it must leave to the models.
    /// Pure code, so it runs without Jev: (phrase, expected args joined, or nil for "to the models").
    static let awakeCases: [(String, String?)] = [
        ("start caffeine", "awake on"), ("turn on the caffeine", "awake on"), ("Jarvis, turn off caffeine please", "awake off"),
        ("stop keep awake", "awake off"), ("enable stay awake", "awake on"), ("disable the caffeine", "awake off"),
        ("turn caffeine on", "awake on"), ("start caffeine for 30 minutes", "awake 30m"), ("keep caffeine for 2 hours", "awake 2h"),
        ("start caffeine for an hour", "awake 1h"), ("start caffeine for half an hour", "awake 30m"),
        ("start caffeine for 1.5 hours", "awake 90m"), ("turn on caffeine for 90 min", "awake 90m"),
        ("start caffeine for the call", nil), ("stop caffeine for 5 minutes", nil), ("start caffeine for 3 days", nil),
        ("start caffeine for 0 minutes", nil), ("start 4b gestures", nil),
    ]

    /// Prints each phrase's verdict. The caffeine parsing cases need no model and print PASS or FAIL.
    static func runCheck() {
        for (phrase, want) in awakeCases {
            let got = FastActions.parse(phrase)?.args.joined(separator: " ")
            print("\(got == want ? "PASS" : "FAIL") fast  \(phrase.padding(toLength: 36, withPad: " ", startingAt: 0)) → \(got ?? "nil (to the models)")")
        }
        for u in checkPhrases {
            let ask = worthAsking(u, hasSelection: false)
            let t = Date()
            let r = ask ? decide(u) : nil
            print(String(format: "intent %.2fs  %-34@ → %@", Date().timeIntervalSince(t), u, ask ? (r?.args.joined(separator: " ") ?? "Claude") : "Claude (not asked)"))
        }
    }
}
