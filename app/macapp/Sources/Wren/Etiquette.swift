// Etiquette: the one place that decides whether Wren may make a sound.
//
// Before this, every caller checked `meeting.active` and `shareGuard.sharing` for itself, and a call or a
// share that started mid-answer stopped the current sentence while the next one was queued anyway. Now the
// sinks ask here: Speaker.enqueue / playClip (and each chunk before it plays) and Earcon.play. A denial
// carries a reason, which goes to the log, to the menu ("Quiet: presenting on “EPSON PJ”") and to
// ~/.wren/state/situation.json for `wren-doctor --situation`.
//
// The rule: silence is the safe default. Wren speaks a reply you asked for unless the screen is shared or
// presented, or you're in a call (unless "Speak replies during meetings" is on), or you're in a calendar
// meeting and the sound would come out into the room. It speaks unprompted (briefing, "agent is done") only
// when none of that is true and the screen isn't locked.

import Foundation

enum Etiquette {
    struct Live {
        var sharing = false          // a software share (or a presenting screen, which the share guard folds in)
        var call: String?            // the call app, when MeetingMonitor says a call is on
        var speakInMeetings = false
        var locked = false
    }

    /// Wired by main: the live state Etiquette can't own (share guard, meeting monitor, lock, a setting).
    static var live: () -> Live = { Live() }
    /// Set by SituationMonitor's onChange.
    static var situation = Situation()

    /// Why Wren mustn't speak now, or nil. `unprompted`: nobody asked (a briefing, "your agent is done").
    static func speechBlock(unprompted: Bool) -> String? {
        let l = live(), s = situation
        if let p = s.presenting { return "presenting on \(p)" }
        if l.sharing { return "sharing your screen" }
        if let c = l.call, unprompted || !l.speakInMeetings { return "in a call (\(c))" }
        if let m = s.roomMeeting, l.call == nil, unprompted || !s.outputPrivate { return "in “\(m.title)”" }
        if unprompted && l.locked { return "screen locked" }
        return nil
    }

    /// Chimes and earcons: none in a share, a presentation, a call or a meeting on the speakers.
    static func chimeBlock() -> String? {
        let l = live(), s = situation
        if let p = s.presenting { return "presenting on \(p)" }
        if l.sharing { return "sharing your screen" }
        if let c = l.call { return "in a call (\(c))" }
        if let m = s.roomMeeting, !s.outputPrivate { return "in “\(m.title)”" }
        return nil
    }

    /// The wake word: off while presenting, sharing, in a call or in a calendar meeting (other people's voices,
    /// and a reply nobody should hear). Push-to-talk always works.
    static func wakeWordBlock() -> String? {
        let l = live(), s = situation
        if let p = s.presenting { return "presenting on \(p)" }
        if l.sharing { return "sharing your screen" }
        if let c = l.call { return "in a call (\(c))" }
        if let m = s.roomMeeting { return "in “\(m.title)”" }
        return nil
    }

    /// The menu line: why Wren is quiet right now, or nil when it isn't.
    static var quietLine: String? {
        speechBlock(unprompted: true).flatMap { $0 == "screen locked" ? nil : "Quiet: " + $0 }
    }

    // MARK: Record of denials -------------------------------------------------------------

    private(set) static var recent: [(at: Date, what: String, reason: String)] = []
    private static var lastLogged: [String: Date] = [:]

    /// A sound that was held back. Logged at most once a minute per reason, kept (last 20) for wren-doctor.
    static func denied(_ what: String, _ reason: String) {
        let now = Date()
        recent.append((now, what, reason))
        if recent.count > 20 { recent.removeFirst(recent.count - 20) }
        let key = what + "|" + reason
        if now.timeIntervalSince(lastLogged[key] ?? .distantPast) > 60 {
            lastLogged[key] = now
            wrenLog("etiquette: no \(what) (\(reason))")
        }
        writeState()
    }

    /// ~/.wren/state/situation.json: what Wren sees and why it's quiet (read by `wren-doctor --situation`).
    static func writeState() {
        let l = live(), s = situation
        let iso = ISO8601DateFormatter()
        var obj: [String: Any] = [
            "updated": iso.string(from: Date()),
            "sharing": l.sharing, "locked": l.locked, "speakInMeetings": l.speakInMeetings,
            "outputPrivate": s.outputPrivate, "output": s.outputName,
            "unknownScreens": s.unknownScreens.map { ["key": $0.key, "name": $0.name] },
            "speech": speechBlock(unprompted: false) ?? "allowed",
            "unpromptedSpeech": speechBlock(unprompted: true) ?? "allowed",
            "wakeWord": wakeWordBlock() ?? (PowerPolicy.shared.tier >= .low ? "paused (\(PowerPolicy.shared.reason))" : "on"),
            "power": PowerPolicy.shared.tier.label, "powerReason": PowerPolicy.shared.reason,
            "recent": recent.map { ["at": iso.string(from: $0.at), "what": $0.what, "reason": $0.reason] },
        ]
        if let p = s.presenting { obj["presenting"] = p }
        if let c = l.call { obj["call"] = c }
        if let m = s.roomMeeting { obj["calendarMeeting"] = ["title": m.title, "end": iso.string(from: m.end)] }
        let dir = NSString(string: "~/.wren/state").expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: dir + "/situation.json"), options: .atomic)
        }
    }
}
