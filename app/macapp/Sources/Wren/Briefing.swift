// Briefing — "what's up", "what's next", "how's my day": answered instantly from what
// Wren already knows (calendar, the call you're in, drafts, timers). No model, no wait.
// Also canned small talk, so "thanks" doesn't load a 3 GB model.

import Foundation

enum Briefing {
    static func matches(_ raw: String) -> Bool {
        let t = clean(raw)
        let p = #"^(what'?s up|wh?at'?s new|what'?s going on|what'?s happening|what'?s next|what'?s on( today| my plate| my calendar( today)?)?|what do i have( today| next)?|what'?s left( today)?|how'?s my day( looking)?|how does my day look|brief me|give me a (brief|briefing|rundown)|my day|agenda|what'?s my day( like)?|status|am i free( now)?|where should i be|what am i doing( now)?)$"#
        return t.range(of: p, options: .regularExpression) != nil
    }

    static func clean(_ raw: String) -> String {
        var t = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // "Hey, Jarwiz, what's up?" → "what's up"
        t = t.replacingOccurrences(of: #"^((hey|hi|hello|ok|okay|yo)[,!. ]+)?(jarvis|jarwiz|jarviz|jervis|javis|travis|jarvees|wren)[,!. ]*"#,
                                   with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[,!. ]+(yaar|wren|jarvis|please)$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[?.!]+$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "’", with: "'")
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func mins(_ i: TimeInterval) -> String {
        let m = Int((i / 60).rounded())
        if m < 60 { return "\(m) minute\(m == 1 ? "" : "s")" }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) hour\(h == 1 ? "" : "s")" : "\(h)h \(r)m"
    }

    static func compose(inCall: Bool, drafts: Int, timers: [LiveItem]) -> (speech: String, widget: WrenWidget?) {
        let now = Date()
        let tf = DateFormatter(); tf.dateFormat = "HH:mm"
        let today = AgendaNow.meetings(now: now).sorted { $0.start < $1.start }
        let current = AgendaNow.currentMeeting(now: now).flatMap { m in m.end > now ? m : nil }
        let upcoming = today.filter { $0.start > now.addingTimeInterval(60) && $0.title != current?.title }
        var lines: [String] = []

        if let c = current {
            lines.append("You're in \(c.title) until \(tf.string(from: c.end)), \(mins(c.end.timeIntervalSince(now))) to go.")
        } else if inCall {
            lines.append("You're on a call that isn't on your calendar.")
        }
        if let n = upcoming.first {
            let gap = n.start.timeIntervalSince(current?.end ?? now)
            let lead = current == nil ? "Next is" : (gap <= 300 ? "Straight after, it's" : "Then")
            lines.append("\(lead) \(n.title) at \(tf.string(from: n.start))\(current == nil ? ", in \(mins(n.start.timeIntervalSince(now)))" : "").")
            let clash = upcoming.dropFirst().filter { $0.start < n.end && $0.start <= n.start.addingTimeInterval(60) }
            if let c = clash.first {
                lines.append("It clashes with \(c.title)\(clash.count > 1 ? " and \(clash.count - 1) more" : "").")
            }
            // Count time slots, not invites: three parallel 11:30 meetings are one slot.
            let slots = Set(upcoming.dropFirst().filter { $0.start >= n.end || $0.start > n.start.addingTimeInterval(60) }
                .map { Int($0.start.timeIntervalSince1970 / 60) }).count
            if slots > 0, let lastEnd = upcoming.map(\.end).max() {
                lines.append("\(slots) more slot\(slots == 1 ? "" : "s") after that, done by \(tf.string(from: lastEnd)).")
            }
        } else {
            lines.append(current == nil ? "Nothing else on your calendar today." : "That's your last meeting today.")
        }
        if let t = timers.filter({ $0.end > now && $0.kind != .awake }).min(by: { $0.end < $1.end }) {
            lines.append("Your \(t.label.lowercased()) \(t.kind == .timer ? "timer" : "reminder") is due at \(tf.string(from: t.end)).")
        }
        if drafts > 0 { lines.append("\(drafts) follow-up draft\(drafts == 1 ? " is" : "s are") waiting for your approval.") }

        // Timeline of what's left (with the current one marked).
        var items: [WidgetItem] = []
        for m in ([current].compactMap { $0 } + upcoming).prefix(6) {
            var it = WidgetItem()
            it.time = tf.string(from: m.start)
            it.title = m.title
            it.subtitle = "until \(tf.string(from: m.end))"
            it.now = m.title == current?.title
            it.ask = "Prep me for \(m.title): who's in it, what's open with them, and what I should push for."
            items.append(it)
        }
        guard !items.isEmpty else { return (lines.joined(separator: " "), nil) }
        var w = WrenWidget(type: "timeline")
        w.title = current != nil ? "Now and next" : "Rest of today"
        w.items = items
        var actions = [WidgetAction(label: "Prep the next one", ask: "Prep me for \(upcoming.first?.title ?? current?.title ?? "my next meeting").")]
        if drafts > 0 { actions.append(WidgetAction(label: "Review drafts", ask: "Summarise the follow-up drafts waiting for my approval.")) }
        w.actions = actions
        return (lines.joined(separator: " "), w)
    }

    /// Instant replies to small talk; nil = let a model answer.
    static func smallTalk(_ raw: String) -> String? {
        let t = clean(raw)
        let h = Calendar.current.component(.hour, from: Date())
        switch t {
        case "thanks", "thank you", "thanks a lot", "cheers", "thx", "ty", "great, thanks", "perfect, thanks":
            return ["Anytime.", "Happy to help.", "Of course."][Int.random(in: 0..<3)]
        case "hi", "hello", "hey", "yo", "hiya":
            return h < 12 ? "Morning. What do you need?" : "Hi. What do you need?"
        case "how are you", "how are you doing", "how's it going", "you good", "you okay":
            return "All good here. What can I take off your plate?"
        case "who are you", "what are you", "what can you do":
            return "I'm Wren. I know your calendar, Jira, mail and team, I can act on your Mac, and I'll stay quiet until you need me."
        case "good morning", "good afternoon", "good evening":
            return nil   // answered with a brief instead
        case "nice", "great", "cool", "awesome", "perfect", "ok", "okay", "got it":
            return "Good."
        default:
            return nil
        }
    }
}
