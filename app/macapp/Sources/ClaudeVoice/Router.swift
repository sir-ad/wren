// Model router (v5): one place that says which lane a request should take.
//
// Lanes, cheapest first (see jarvis/plans/v5-router.md):
//   instant  → saved recipe, fast action, maths/time (no model)        [existing paths]
//   jev      → on-device Jev / Apple model                              [existing: Router.route → .local]
//   haiku    → Claude Haiku, short plain questions                      [new decision; model override not wired yet]
//   sonnet   → Claude Sonnet, default voice answer                      [existing default]
//   opus     → Claude Opus, when the user turned on "smart" mode         [existing toggle]
//
// `decide` unifies the picks the turn already makes. It has no side effects besides appending one line to
// ~/.jarvis/state/router.jsonl (lane, ms, ok): ok means the lane's precondition held (e.g. the local model was up).

import Foundation

enum Lane: String, Equatable {
    case instant, jev, haiku, sonnet, opus
}

enum RouterSettings {
    /// "auto" (default) or "sonnet" (always Sonnet for Claude-bound turns, no local or Haiku lanes).
    static var mode: String { UserDefaults.standard.string(forKey: "modelRouter") ?? "auto" }
}

extension Router {
    /// Picks the cheapest lane for `request`. Logs the decision; never calls a model.
    @discardableResult
    static func decide(_ request: String, context: WorkContext = WorkContext(), inMeeting: Bool = false) -> Lane {
        let start = Date()
        let (lane, ok) = pick(request, context: context, inMeeting: inMeeting)
        RouterLog.append(lane: lane, ms: Int(Date().timeIntervalSince(start) * 1000), ok: ok)
        return lane
    }

    private static func pick(_ request: String, context: WorkContext, inMeeting: Bool) -> (Lane, Bool) {
        // 1. Instant: saved recipes and fast actions are exact and cost nothing.
        if Recipes.match(request) != nil || FastActions.parse(request) != nil { return (.instant, true) }

        let claudeModel: Lane = Settings.smartMode ? .opus : .sonnet
        if RouterSettings.mode == "sonnet" { return (claudeModel, true) }

        // 2. Jev: the existing Router.route rules decide what the on-device model may answer.
        if case .local = route(request, context: context, inMeeting: inMeeting) {
            return LocalBrain.shared.isAvailable ? (.jev, true) : (claudeModel, false)   // escalate when Jev is down
        }

        // 3. Haiku: short, plain, no selection, not in a meeting. Escalates to Sonnet on failure (caller's job).
        let words = request.split(whereSeparator: { $0.isWhitespace }).count
        if !Settings.smartMode, words <= 8, !context.hasSelection, !inMeeting { return (.haiku, true) }

        // 4. Sonnet by default, Opus when smart mode is on.
        return (claudeModel, true)
    }

    private enum Settings {
        static var smartMode: Bool { UserDefaults.standard.string(forKey: "voiceModel") == "opus" }
    }
}

extension WorkContext {
    var hasSelection: Bool { !(selection ?? "").isEmpty }
}

/// Appends one JSON line per decision to ~/.jarvis/state/router.jsonl. Best effort; never throws.
enum RouterLog {
    private static let path = NSString(string: "~/.jarvis/state/router.jsonl").expandingTildeInPath

    static func append(lane: Lane, ms: Int, ok: Bool) {
        let line = "{\"ts\":\(Int(Date().timeIntervalSince1970)),\"lane\":\"\(lane.rawValue)\",\"ms\":\(ms),\"ok\":\(ok)}\n"
        guard let data = line.data(using: .utf8) else { return }
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Rotate at 1 MB: keep one previous file (router.jsonl.1), so the log never grows without limit.
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        if size > 1_000_000 {
            let old = path + ".1"
            try? FileManager.default.removeItem(atPath: old)
            try? FileManager.default.moveItem(atPath: path, toPath: old)
        }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
