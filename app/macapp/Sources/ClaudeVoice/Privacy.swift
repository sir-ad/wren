// Privacy — one reader for "off the record". The app writes ~/.jarvis/state/private-until (epoch seconds, until
// when) when the user says "off the record" and removes it on "back on the record". Every writer asks `isOff`
// before it keeps anything: memory, the Jev log, logs, traces, radar, Muse, meeting notes (docs/SAFETY.md).
// The Python twin is lib/privacy.py; both read the file the same way: a future time means off, no file means on,
// and a file that is there but isn't a number (a torn write) means off too: it only exists while the user asked
// for privacy, and "back on the record" deletes it.

import Foundation

enum Privacy {
    /// A file, so the CLIs (jarvis-do remember, radar, debrief, dream, recall) can honour it too.
    static var path: String { NSString(string: "~/.jarvis/state/private-until").expandingTildeInPath }

    /// When off-the-record ends, or nil while we are on the record.
    static var until: Date? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let s = try? String(contentsOfFile: path, encoding: .utf8),
              let t = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return .distantFuture }
        let d = Date(timeIntervalSince1970: t)
        return d > Date() ? d : nil
    }

    /// True while nothing may be written, logged, read from mail or chat, or sent to a model.
    static var isOff: Bool { until != nil }
}
