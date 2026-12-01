// Trace — where each turn's time and Claude tokens go. One line per turn in ~/.jarvis/jarvis.log:
//
//   trace: wake → claude · stt 640 · route 710 · prefix 715 · first_text 2480 · answer_audio 3150 · done 9100 · ... · 3 tools
//          · gap 412 s · in 4 · read 50558 · write 230 · out 388
//
// Times are milliseconds since the utterance reached the app (so end-of-speech detection is not in them;
// a push-to-talk release or hands-free capture starts the clock). `answer_audio` is the first spoken chunk of
// the ANSWER (the acknowledgement clip doesn't count): the number you actually feel. `gap` is the time since
// the previous Claude turn ended, to test whether cache writes follow idle gaps (the prompt cache expires
// after about 5 minutes unless it is the 1-hour kind).
//
// Only timings, a lane name and token counts are logged: never the words.

import Foundation

enum Trace {
    private static let lock = NSLock()
    private static var t0: Date?
    private static var source = ""
    private static var lane = "?"
    private static var marks: [(name: String, ms: Int)] = []
    private static var tools: [String] = []
    private static var turnID = 0
    private static var shadowNote = ""
    private static var hintNote = ""
    private static var heardText = ""
    private static var shadowLaneName: String?
    private static var shadowProb: Double?
    private static var hinted: Bool?
    private static var usage = ""
    private static var gap: Int?
    private static var lastClaudeEnd: Date?

    /// A turn starts: the utterance (or typed question) reached the app. Closes any unfinished trace first.
    static func begin(_ src: String) {
        finish()
        lock.lock(); defer { lock.unlock() }
        t0 = Date(); source = src; lane = "?"; marks = []; tools = []; usage = ""; gap = nil; shadowNote = ""; hintNote = ""; heardText = ""; shadowLaneName = nil; shadowProb = nil; hinted = nil; turnID += 1
    }

    /// First time a named stage is reached in this turn.
    static func mark(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        guard let t0, !marks.contains(where: { $0.name == name }) else { return }
        marks.append((name, Int(Date().timeIntervalSince(t0) * 1000)))
    }

    static func setLane(_ l: String) {
        lock.lock(); defer { lock.unlock() }
        if t0 != nil { lane = l }
    }

    static func tool(_ name: String) {
        mark("first_tool")
        lock.lock(); tools.append(name); lock.unlock()
    }

    /// Which turn is running (so a late answer from a background check can't land on the next turn's line).
    static var currentID: Int { lock.lock(); defer { lock.unlock() }; return turnID }

    /// Lane shadow: Jev's guess at the request's lane, logged beside what Claude actually did. Acts on nothing.
    static func shadow(id: Int, lane: String, p: Double, ms: Int) {
        lock.lock(); defer { lock.unlock() }
        guard t0 != nil, id == turnID else { return }
        shadowNote = String(format: "shadow %@ %.2f (%d ms)", lane, p, ms)
        shadowLaneName = lane; shadowProb = p
    }

    /// The words heard this turn, kept for the local Jev log only (cut to 200 characters there; never in jarvis.log).
    static func heard(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        if t0 != nil { heardText = text }
    }

    /// Whether the lane hint reached Claude's prompt.
    static func hint(used: Bool) {
        lock.lock(); defer { lock.unlock() }
        hintNote = used ? "hinted" : "no hint"
        hinted = used
    }

    /// The Claude call is about to start: how long since the last one ended.
    static func claudeStarting() {
        lock.lock(); defer { lock.unlock() }
        if let e = lastClaudeEnd { gap = Int(Date().timeIntervalSince(e)) }
    }

    static func claudeEnded(input: Int, cacheRead: Int, cacheWrite: Int, output: Int) {
        lock.lock(); defer { lock.unlock() }
        lastClaudeEnd = Date()
        usage = "in \(input) · read \(cacheRead) · write \(cacheWrite) · out \(output)"
    }

    /// Writes the line (once) when the turn is over: audio drained, or a silent answer finished.
    static func finish() {
        lock.lock()
        guard t0 != nil else { lock.unlock(); return }
        if marks.isEmpty && lane == "?" { t0 = nil; lock.unlock(); return }   // an utterance that was ignored
        let parts = marks.map { "\($0.name) \($0.ms)" }
        var line = "trace: \(source) → \(lane)"
        if !parts.isEmpty { line += " · " + parts.joined(separator: " · ") }
        if !tools.isEmpty {
            var counts: [(String, Int)] = []
            for t in tools { if let i = counts.firstIndex(where: { $0.0 == t }) { counts[i].1 += 1 } else { counts.append((t, 1)) } }
            line += " · tools " + counts.map { $0.1 > 1 ? "\($0.0)×\($0.1)" : $0.0 }.joined(separator: ", ")
        }
        if !shadowNote.isEmpty { line += " · " + shadowNote }
        if !hintNote.isEmpty { line += " · " + hintNote }
        if let gap { line += " · gap \(gap) s" }
        if !usage.isEmpty { line += " · " + usage }
        var rec: [String: Any] = ["kind": "turn", "source": source, "path": lane, "tools": tools,
                                  "heard": String(heardText.prefix(200)),
                                  "marks": Dictionary(marks.map { ($0.name, $0.ms) }, uniquingKeysWith: { a, _ in a })]
        if let l = shadowLaneName { rec["shadow_lane"] = l }
        if let p = shadowProb { rec["shadow_p"] = p }
        if let h = hinted { rec["hinted"] = h }
        t0 = nil
        lock.unlock()
        jarvisLog(line)
        if !((rec["heard"] as? String) ?? "").isEmpty { JevLog.record(rec) }
    }
}
