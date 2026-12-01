// JevLog — a local record of what Jev said, so thresholds can be calibrated on your own data instead of guessed.
//
// ~/.jarvis/jev-log.jsonl (private, 0600, rotated at 5 MB), one JSON object per line:
//   kind "ask":  every Jev request: purpose, model, ms, status, retried, the inputs (each text cut to 160
//                characters), and per question the top choice / yes-probability / score and top-3 probabilities.
//                The question wording is not stored, only its id.
//   kind "turn": every Claude turn: the words heard (cut to 200 characters), the path taken, Jev's lane guess and its
//                probability, whether the hint reached Claude, the tool names Claude used, and stage timings.
//
// Nothing here leaves the Mac. `eval/calibrate/calibrate.py` reads it: a summary, a labelling prompt, and a
// tune-on-one-half, check-on-the-other threshold report. Off switch:
//   defaults write dev.bernardo.claudevoice jev.log -bool false
// Nothing is recorded while the user is off the record (Privacy.isOff).

import Foundation

enum JevLog {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "jev.log") as? Bool ?? true }

    private static let queue = DispatchQueue(label: "jarvis.jevlog", qos: .utility)
    private static let path = NSString(string: "~/.jarvis/jev-log.jsonl").expandingTildeInPath
    private static let maxBytes = 5_000_000
    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Cuts every string in a JSON-like value so the log never holds a whole transcript.
    static func clip(_ v: Any, _ n: Int = 160) -> Any {
        switch v {
        case let s as String: return s.count > n ? String(s.prefix(n)) + "…" : s
        case let a as [Any]: return Array(a.prefix(12)).map { clip($0, n) }
        case let d as [String: Any]: return d.mapValues { clip($0, n) }
        default: return v
        }
    }

    /// The answers in a compact form.
    static func answers(_ a: [String: Jev.Answer]) -> [String: Any] {
        a.mapValues { x in
            var o: [String: Any] = [:]
            if let c = x.choice { o["c"] = c; o["p"] = x.probabilities[c] ?? 0 }
            if let n = x.noul { o["noul"] = n }
            if let s = x.score { o["score"] = s }
            if let c = x.confidence { o["conf"] = c }
            if x.probabilities.count > 1 {
                o["top"] = x.probabilities.sorted { $0.value > $1.value }.prefix(3).map { [$0.key, $0.value] as [Any] }
            }
            return o
        }
    }

    static func record(_ fields: [String: Any]) {
        guard enabled, !Privacy.isOff else { return }          // off the record: not even what was heard
        var o = fields
        o["t"] = stamp.string(from: Date())
        queue.async {
            guard JSONSerialization.isValidJSONObject(o),
                  var data = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
            data.append(0x0A)
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: path)[.size] as? Int), size > maxBytes {
                try? fm.removeItem(atPath: path + ".1")
                try? fm.moveItem(atPath: path, toPath: path + ".1")
            }
            if !fm.fileExists(atPath: path) {
                fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            if let h = FileHandle(forWritingAtPath: path) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            }
        }
    }
}
