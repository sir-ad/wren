// QuickAnswer — maths, time and date answered exactly and instantly (no model, no network).
// Anything it can't parse with certainty returns nil and goes the normal route.

import Foundation

enum QuickAnswer {
    static func answer(_ raw: String) -> String? {
        let t = Briefing.clean(raw)
        if t.range(of: #"^(what('s| is) the )?time( is it)?( now)?$|^what time is it( now)?$"#, options: .regularExpression) != nil {
            let f = DateFormatter(); f.dateFormat = "HH:mm"
            return "It's \(f.string(from: Date()))."
        }
        if t.range(of: #"^(what('s| is) )?(the )?(date|day)( is it)?( today)?$|^what day is it( today)?$|^what('s| is) today'?s date$"#,
                   options: .regularExpression) != nil {
            let f = DateFormatter(); f.dateFormat = "EEEE, d MMMM"
            return "It's \(f.string(from: Date()))."
        }
        if t.range(of: #"^(how much |what'?s (the |my )?)?battery( level| left| status)?( left| is left)?$|^how'?s (the |my )?battery$"#,
                   options: .regularExpression) != nil {
            return battery()
        }
        return maths(t)
    }

    static func battery() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g", "batt"]
        let out = Pipe(); p.standardOutput = out
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard let r = s.range(of: #"\d{1,3}%"#, options: .regularExpression) else { return nil }
        let pct = String(s[r])
        let charging = s.contains("AC Power") ? (s.contains("charged") ? ", fully charged" : ", charging") : ""
        var left = ""
        if let t = s.range(of: #"\d+:\d{2} remaining"#, options: .regularExpression) {
            let parts = s[t].split(separator: " ")[0].split(separator: ":").compactMap { Int($0) }
            if parts.count == 2, parts[0] + parts[1] > 0 {
                left = parts[0] > 0 ? ", about \(parts[0]) h \(parts[1]) min left" : ", about \(parts[1]) min left"
            }
        }
        return "\(pct)\(charging)\(left)."
    }

    /// "what's 18% of 2400", "12 times 7.5", "calculate (3+4)*2", "square root of 81".
    static func maths(_ t0: String) -> String? {
        guard t0.rangeOfCharacter(from: .decimalDigits) != nil else { return nil }
        var t = " " + t0.replacingOccurrences(of: ",", with: "") + " "
        for p in [#"^\s*(what('s| is)|calculate|compute|how much is)\s+"#, #"\?"#] {
            t = t.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }
        // N% of M
        if let r = t.range(of: #"^\s*([\d.]+)\s*(%|percent)\s+of\s+([\d.]+)\s*$"#, options: .regularExpression),
           r.lowerBound == t.startIndex {
            let nums = t.matches(#"[\d.]+"#).compactMap(Double.init)
            if nums.count == 2 { return format(nums[0] / 100 * nums[1]) }
        }
        if let r = t.range(of: #"^\s*(the )?square root of\s+([\d.]+)\s*$"#, options: .regularExpression), r.lowerBound == t.startIndex,
           let n = t.matches(#"[\d.]+"#).compactMap(Double.init).first {
            return format(n.squareRoot())
        }
        let words: [(String, String)] = [(#"\bmultiplied by\b"#, "*"), (#"\btimes\b"#, "*"), (#"(?<=\d)\s*x\s*(?=\d)"#, "*"),
                                         ("×", "*"), (#"\bdivided by\b"#, "/"), (#"\bover\b"#, "/"), ("÷", "/"),
                                         (#"\bplus\b"#, "+"), (#"\bminus\b"#, "-"), (#"\bsquared\b"#, "**2")]
        for (w, op) in words { t = t.replacingOccurrences(of: w, with: " \(op) ", options: .regularExpression) }
        t = t.trimmingCharacters(in: .whitespaces)
        // Only digits, operators, dots, parentheses and spaces may remain.
        guard t.range(of: #"^[\d.\s+\-*/()]+$"#, options: .regularExpression) != nil,
              t.range(of: #"[+\-*/]"#, options: .regularExpression) != nil else { return nil }
        // "a ** 2" → "a * a" for NSExpression
        t = t.replacingOccurrences(of: #"([\d.]+)\s*\*\s*\*\s*2"#, with: "($1*$1)", options: .regularExpression)
        // NSExpression raises (crashes) on malformed input: accept only a strict grammar.
        let num = #"\d+(\.\d+)?"#
        let term = #"\(*\s*-?"# + num + #"\s*\)*"#
        guard t.range(of: "^\\s*" + term + #"(\s*[+\-*/]\s*"# + term + ")*\\s*$", options: .regularExpression) != nil,
              t.filter({ $0 == "(" }).count == t.filter({ $0 == ")" }).count else { return nil }
        var depth = 0
        for c in t { if c == "(" { depth += 1 } else if c == ")" { depth -= 1; if depth < 0 { return nil } } }
        // Integers → floating point so 7/2 = 3.5
        t = t.replacingOccurrences(of: #"(?<![\d.])(\d+)(?![\d.])"#, with: "$1.0", options: .regularExpression)
        let ex = NSExpression(format: t)
        guard let v = ex.expressionValue(with: nil, context: nil) as? NSNumber else { return nil }
        return format(v.doubleValue)
    }

    static func format(_ v: Double) -> String? {
        guard v.isFinite else { return nil }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = abs(v) < 1 ? 4 : 2
        f.locale = Locale(identifier: "en_IN")
        return "That's \(f.string(from: NSNumber(value: v)) ?? String(v))."
    }
}

private extension String {
    func matches(_ p: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: p) else { return [] }
        return re.matches(in: self, range: NSRange(startIndex..., in: self)).compactMap { Range($0.range, in: self).map { String(self[$0]) } }
    }
}
