// Nudges — Jarvis speaks up on its own, rarely and only when it's worth it.
// Checked every 10 minutes (and on unlock). Each nudge is a quiet notch moment: no sound,
// never during a call, a share or while you're dictating, at most one every 45 minutes,
// and each situation only once. Rules are deterministic so they're never wrong about
// your day; the knowledge, agenda and drafts they read are already on the Mac.

import Foundation

final class Nudges {
    var show: (NotchMoment) -> Void = { _ in }
    var canSpeakUp: () -> Bool = { true }
    private var timer: Timer?
    private var lastShown = Date.distantPast
    private var seen = Set<String>()

    func start() {
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in self?.check() }
        t.tolerance = 120
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func check(now: Date = Date()) {
        guard canSpeakUp(), now.timeIntervalSince(lastShown) > 45 * 60 else { return }
        let hour = Calendar.current.component(.hour, from: now)
        guard (8...20).contains(hour), !Calendar.current.isDateInWeekend(now) else { return }
        guard let n = candidate(now: now), !seen.contains(n.key) else { return }
        seen.insert(n.key)
        lastShown = now
        jarvisLog("nudge: \(n.key)")
        show(n.moment)
    }

    /// For `--nudge-check`: what would be said now (ignores rate limits).
    func preview(now: Date = Date()) -> String {
        guard let c = candidate(now: now) else { return "no nudge right now" }
        return "\(c.moment.title): \(c.moment.line ?? "")"
    }

    private func candidate(now: Date) -> (key: String, moment: NotchMoment)? {
        let tf = DateFormatter(); tf.dateFormat = "HH:mm"
        let day = Calendar.current.ordinality(of: .day, in: .era, for: now) ?? 0
        let meetings = AgendaNow.meetings()

        // 1. Drafts waiting: approve while the meeting's still fresh.
        let drafts = Self.pendingDrafts()
        if drafts > 0 {
            return ("drafts-\(day)-\(drafts)", NotchMoment(symbol: "square.and.pencil", title: "\(drafts) follow-up\(drafts == 1 ? "" : "s") waiting",
                    line: "Drafted from your meetings. Approve them while the details are fresh. Nothing is sent until you do."))
        }
        // 2. A long clear block ahead: protect it.
        let upcoming = meetings.filter { $0.end > now }.sorted { $0.start < $1.start }
        let nextStart = upcoming.first { $0.start > now }?.start
        let inMeeting = upcoming.contains { $0.start <= now && $0.end > now }
        if !inMeeting {
            let free = (nextStart ?? Calendar.current.date(bySettingHour: 18, minute: 30, second: 0, of: now)!).timeIntervalSince(now)
            if free >= 90 * 60 {
                let until = nextStart.map { "until \(tf.string(from: $0))" } ?? "for the rest of the afternoon"
                return ("free-\(day)-\(nextStart.map(tf.string) ?? "eod")",
                        NotchMoment(symbol: "scope", title: "\(Int(free / 60 / 15) * 15) clear minutes",
                                    line: "Nothing on the calendar \(until). A good window for deep work."))
            }
        }
        // 3. Back-to-back stretch starting soon.
        if let first = upcoming.first(where: { $0.start > now }), first.start.timeIntervalSince(now) < 20 * 60 {
            var end = first.end, count = 1
            for m in upcoming where m.start > first.start {
                if m.start.timeIntervalSince(end) <= 5 * 60 { end = max(end, m.end); count += 1 } else { break }
            }
            if count >= 3 {
                return ("b2b-\(day)-\(tf.string(from: first.start))",
                        NotchMoment(symbol: "figure.walk", title: "Back-to-back until \(tf.string(from: end))",
                                    line: "\(count) meetings in a row from \(tf.string(from: first.start)). Water and a stretch now; I'll keep notes."))
            }
        }
        return nil
    }

    static func pendingDrafts() -> Int {
        let p = NSString(string: "~/.jarvis/cards.json").expandingTildeInPath
        guard let d = FileManager.default.contents(atPath: p),
              let cards = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return 0 }
        return cards.filter { $0["draft"] != nil && ($0["state"] as? String) != "working" }.count
    }
}
