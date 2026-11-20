// Recipes — shortcuts Jarvis has learned (saved by `jarvis-run --save`, in ~/.jarvis/recipes).
// A spoken phrase that matches one runs the whole plan at once, with no model in the loop.
// Phrases may hold one {arg}: "search jira for {arg}" matches "search jira for the payroll bug".

import Foundation

enum Recipes {
    static let dir = NSString(string: "~/.jarvis/recipes").expandingTildeInPath

    struct Match { let name: String; let arg: String; let phrase: String }

    static func match(_ said: String) -> Match? {
        let text = Briefing.clean(said)
        guard !text.isEmpty, let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        for f in files where f.hasSuffix(".json") {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let name = r["name"] as? String, let phrases = r["phrases"] as? [String] else { continue }
            for p in phrases {
                let phrase = Briefing.clean(p)
                if let brace = phrase.range(of: "{arg}") {
                    let pre = NSRegularExpression.escapedPattern(for: String(phrase[..<brace.lowerBound]))
                    let post = NSRegularExpression.escapedPattern(for: String(phrase[brace.upperBound...]))
                    guard let re = try? NSRegularExpression(pattern: "^" + pre + "(.+?)" + post + "$"),
                          let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                          let r1 = Range(m.range(at: 1), in: text) else { continue }
                    return Match(name: name, arg: String(text[r1]).trimmingCharacters(in: .whitespaces), phrase: p)
                } else if phrase == text {
                    return Match(name: name, arg: "", phrase: p)
                }
            }
        }
        return nil
    }

    /// Runs it (blocking, off the main thread). Returns (ok, the line to say).
    static func run(_ m: Match) -> (Bool, String) {
        let tool = NSString(string: "~/.local/bin/jarvis-run").expandingTildeInPath
        guard FileManager.default.isExecutableFile(atPath: tool) else { return (false, "The shortcut runner isn't installed.") }
        var args = ["recipe", m.name]
        if !m.arg.isEmpty { args.append(m.arg) }
        args.append("--quiet")
        let r = runProcess(tool, args, timeout: 180)
        let line = r.out.split(separator: "\n").first.map(String.init) ?? (r.code == 0 ? "Done." : "That shortcut didn't finish.")
        return (r.code == 0, line)
    }
}
