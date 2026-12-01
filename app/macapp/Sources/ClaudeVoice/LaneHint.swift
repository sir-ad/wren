// LaneHint — Jev says what kind of request this is; Claude gets one advisory line saying where to look first.
//
// This is TypeSafe's "skill suggestion" pattern (their cookbook cut wrong skill loads from 15.7% to 7.9% with a
// small agent): the classifier never replaces Claude's choice, it only adds a suggestion. Claude keeps every tool
// and can ignore the line. The point is speed: it removes the exploration (a ToolSearch hop, a calendar call
// for something the ambient block already answers, screen control for a Mac command) that makes tool turns 8–23 s.
//
// Timing: the lane request starts before the web lane and the on-device checks, so it normally finishes while
// they run; Claude's turn waits for it at most 0.7 s after it started, then goes without a hint (the trace line
// says "no hint"). Below 0.85 probability there is no hint either. Offline panel: 100% accuracy at 0.85 or more,
// on 93% of 133 made-up phrases, so treat that as an upper bound until real shadow data confirms it.
//
// Sent to TypeSafe: the spoken words only (≤ 300 characters). Never during a meeting, a share or the lock screen,
// or with text selected. Off switch (also turns the lane guess in the trace off):
//   defaults write dev.bernardo.claudevoice jev.shadowLanes -bool false

import Foundation

/// A lane request in flight, started early and collected by the Claude turn.
final class LaneFuture {
    private let sem = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: (lane: String, p: Double, ms: Int)?
    private let started = Date()

    init(_ heard: String, traceID: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let r = Jev.shadowLane(heard)
            lock.lock(); result = r; lock.unlock()
            if let r { Trace.shadow(id: traceID, lane: r.lane, p: r.p, ms: r.ms) }
            sem.signal()
        }
    }

    /// Waits until `seconds` after the request started, at most; nil if it isn't ready or failed.
    func wait(until seconds: TimeInterval) -> (lane: String, p: Double, ms: Int)? {
        let left = seconds - Date().timeIntervalSince(started)
        if left > 0 { _ = sem.wait(timeout: .now() + left) }
        lock.lock(); defer { lock.unlock() }
        return result
    }
}

enum LaneHint {
    static let minProbability = 0.85

    /// The line added to the turn's prompt, or "" when Jev isn't sure enough.
    static func line(lane: String, p: Double) -> String {
        guard p >= minProbability, let how = paths[lane] else { return "" }
        return String(format: "\n[Router hint (advisory, from a fast classifier, %.0f%% sure; ignore it if it's wrong): "
                      + "this looks like %@ Start here: %@]\n", p * 100, kinds[lane] ?? "a request.", how)
    }

    private static let kinds: [String: String] = [
        "mac": "a command to control the Mac.", "agenda": "a question about today's schedule.",
        "calendar_mail": "a lookup in mail, chats, people, files or another day's calendar.",
        "jira": "a Jira or Confluence lookup.", "kb": "a question about how the Acme product works.",
        "web": "a question that needs current public information.", "meetings": "a question about a recorded meeting.",
        "screen": "a question about, or action on, what's on screen.", "chat": "small talk or an acknowledgement.",
        "quick": "a quick calculation, time or date.", "deep": "a request that needs real thinking or writing.",
    ]

    private static let paths: [String: String] = [
        "mac": "run `jarvis-do` (no arguments lists its verbs). Don't use screen control for this.",
        "agenda": "answer from the [Ambient context] above. No calendar tool call is needed.",
        "calendar_mail": "use the Microsoft 365 search tools directly (calendar, mail, chat, people, SharePoint).",
        "jira": "use the Atlassian MCP tools directly (search Jira with JQL, get the issue, search Confluence).",
        "kb": "run `jarvis-kb search \"<words>\"`, then `jarvis-kb show <file>#heading` for the one section you need. Cite the doc.",
        "web": "`jarvis-web read <url>` for a known page, or WebSearch/WebFetch. Name the source.",
        "meetings": "query `jarvis-meetily \"SELECT …\"` for recorded meetings (screenpipe for earlier screen activity).",
        "screen": "`jarvis-act \"<what to do>\" --app <App>` first (one local call, ~0.1–0.5 s, no screenshot; `jarvis-act ui --app <App>` lists what's there). Only if it can't, `see` with the jarvis-hands tools, act, then `see` again.",
        "chat": "reply in one short line, no tools.", "quick": "answer directly, no tools.",
        "deep": "think it through and answer; use tools only for facts you don't have.",
    ]
}
