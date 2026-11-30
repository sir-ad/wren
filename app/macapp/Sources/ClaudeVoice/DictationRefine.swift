// DictationRefine: clean each phrase while you are still talking.
//
// Each finished phrase (DictationStream) is handed here the moment its text arrives. A serial queue runs the
// rule clean-up (SpokenEdits, fillers) and then a small local model, in this order: Apple's on-device model
// (macOS 26), then LocalBrain's llama-server (only when already warm). Cloud is off unless the user turns on
// `dictation.cloudRefine`; then `claude -p` runs with every tool off (review H1). A refine that fails a guard
// is dropped and the rule-cleaned phrase stands in (DictationGuard, with its deterministic meaning invariant, then
// the optional Jev meaning check, off by default). At key-up only
// the last phrase can still be pending; the caller waits for it at most `tailBudget`.
//
// What "right" means is written in DictationSpec.md.

import Foundation

/// The deterministic meaning invariant (audit F05). A refine may change case, punctuation, fillers and wording, but
/// never the things that flip a sentence: numbers (digits and spoken numbers, compared by value), negators and the
/// dictionary's names. Each is compared as a multiset between the rule-cleaned phrase and the refine. No regex, no
/// allocation beyond a few small arrays: tens of microseconds a phrase, so it runs on every refine before any Jev call.
enum DictationInvariant {
    private static let negators: Set<String> = ["not", "no", "never", "without", "none", "nothing", "cannot", "nobody", "neither", "nor"]
    private static let fillers: Set<String> = ["um", "uh", "uhm", "erm", "er", "hmm", "mm", "mhm", "ah"]
    /// Spoken numbers: units and teens (with ordinals), tens, and the multipliers.
    private static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9, "tenth": 10,
        "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "sixteenth": 16, "seventeenth": 17,
        "eighteenth": 18, "nineteenth": 19]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "twentieth": 20, "thirtieth": 30, "fortieth": 40, "fiftieth": 50]
    private static let multipliers: [String: Int] = ["thousand": 1_000, "lakh": 100_000, "lakhs": 100_000, "million": 1_000_000, "crore": 10_000_000, "crores": 10_000_000]

    private static let namesLock = NSLock()
    private static var namesStamp = "", namesCache = Set<String>()
    /// Every word of every dictionary term (lowercase). Rebuilt only when the dictionary files change.
    static func dictionaryNames() -> Set<String> {
        let e = DictationDictionary.shared.boostEntries
        namesLock.lock(); defer { namesLock.unlock() }
        if e.stamp == namesStamp { return namesCache }
        var set = Set<String>()
        for entry in e.entries {
            for w in entry.text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }) where w.count >= 2 { set.insert(String(w)) }
        }
        namesStamp = e.stamp; namesCache = set
        return set
    }

    /// Meaning markers of `text`, one string each: "#25" a number (by value), "!" a negator, "@tara" a dictionary name.
    static func markers(_ text: String, names: Set<String>) -> [String] {
        var out: [String] = []
        let c = Array(text.lowercased())
        let n = c.count
        // a run of spoken-number words ("twenty five", "one hundred twenty") is flushed as one value
        var total = 0, cur = 0, last = 0, active = false      // last: 1 unit, 2 tens, 3 hundred, 4 multiplier
        func emit() { if active { out.append("#\(total + cur)") }; total = 0; cur = 0; last = 0; active = false }
        func isDigit(_ i: Int) -> Bool { i < n && c[i].isASCII && c[i].isNumber }
        var i = 0, broke = false
        while i < n {
            let ch = c[i]
            if isDigit(i) {
                emit()
                var whole = "", j = i
                while j < n {
                    if isDigit(j) { whole.append(c[j]); j += 1 }
                    else if c[j] == ",", isDigit(j + 1), isDigit(j + 2) { j += 1 }      // 15,000 and 1,50,000
                    else { break }
                }
                var frac = ""
                if j < n, c[j] == ".", isDigit(j + 1) { j += 1; while isDigit(j) { frac.append(c[j]); j += 1 } }
                while whole.count > 1, whole.first == "0" { whole.removeFirst() }
                out.append("#" + whole + (frac.isEmpty ? "" : "." + frac))
                i = j; broke = false
            } else if ch.isLetter {
                var w = "", j = i
                while j < n, c[j].isLetter || ((c[j] == "'" || c[j] == "’") && j + 1 < n && c[j + 1].isLetter) {
                    w.append(c[j] == "’" ? "'" : c[j]); j += 1
                }
                i = j
                defer { broke = false }
                if broke { emit() }
                if negators.contains(w) || w.hasSuffix("n't") { emit(); out.append("!"); continue }
                if let v = units[w] {
                    if last == 1 || (last == 2 && v >= 10) { emit() }
                    cur += v; last = 1; active = true; continue
                }
                if let v = tens[w] {
                    if last == 1 || last == 2 { emit() }
                    cur += v; last = 2; active = true; continue
                }
                if w == "hundred" {
                    cur = (cur == 0 ? 1 : cur) * 100; last = 3; active = true; continue
                }
                if let m = multipliers[w] {
                    total += (cur == 0 ? 1 : cur) * m; cur = 0; last = 4; active = true; continue
                }
                if w == "and", last == 3 || last == 4 { continue }      // "one hundred and twenty"
                emit()
                let base = w.hasSuffix("'s") ? String(w.dropLast(2)) : w
                if names.contains(base) { out.append("@" + base) }
            } else {
                if ch != " " && ch != "-" && ch != "\t" { broke = true }
                i += 1
            }
        }
        emit()
        return out
    }

    /// nil when numbers, negators and names agree as multisets; else which kinds differ (never the values: they are dictated text).
    static func violation(rules: String, refined: String, names: Set<String>) -> String? {
        let a = markers(rules, names: names), b = markers(refined, names: names)
        if a.count == b.count, a.sorted() == b.sorted() { return nil }
        var diff: [String: Int] = [:]
        for x in a { diff[x, default: 0] += 1 }
        for x in b { diff[x, default: 0] -= 1 }
        var kinds = Set<Character>()
        for (k, v) in diff where v != 0 { if let f = k.first { kinds.insert(f) } }
        var parts: [String] = []
        if kinds.contains("!") { parts.append("negation") }
        if kinds.contains("#") { parts.append("number") }
        if kinds.contains("@") { parts.append("name") }
        return parts.isEmpty ? nil : parts.joined(separator: "+") + " changed"
    }

    /// True when the refine changed only case, punctuation, listed fillers or a doubled word: nothing for Jev to judge.
    static func onlyCosmetic(_ a: String, _ b: String) -> Bool { plainWords(a) == plainWords(b) }

    private static func plainWords(_ s: String) -> [String] {
        var out: [String] = [], w = ""
        func flush() {
            guard !w.isEmpty else { return }
            if !fillers.contains(w), out.last != w { out.append(w) }
            w = ""
        }
        let c = Array(s.lowercased())
        for (i, ch) in c.enumerated() {
            if ch.isLetter || ch.isNumber { w.append(ch) }
            else if (ch == "'" || ch == "’"), !w.isEmpty, i + 1 < c.count, c[i + 1].isLetter { w.append("'") }
            else { flush() }
        }
        flush()
        return out
    }
}

enum DictationGuard {
    private static let words = try! NSRegularExpression(pattern: "[a-z]{4,}")
    private static func content(_ s: String) -> [String] {
        let l = s.lowercased()
        return words.matches(in: l, range: NSRange(l.startIndex..., in: l)).compactMap { Range($0.range, in: l).map { String(l[$0]) } }
    }
    /// Words a refine may introduce without it being a new fact: number, date and time vocabulary.
    private static let allowed: Set<String> = ["january", "february", "march", "april", "june", "july", "august", "september", "october",
        "november", "december", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "percent", "noon", "midnight"]
    private static let replyStarts = ["sure", "here is", "here's", "certainly", "of course", "i can't", "i cannot", "i'm sorry",
        "as an ai", "cleaned text", "fragment:", "output:", "the cleaned"]

    /// nil = fine; otherwise why it was rejected. `input` is the rule-cleaned phrase. `nameTokens` are the dictionary's
    /// words (`DictationInvariant.dictionaryNames()`); numbers and negators are checked whether or not any are given.
    static func reject(input: String, output: String, names: String, nameTokens: Set<String> = []) -> String? {
        let i = input.count, o = output.count
        if o == 0 { return "empty" }
        if let why = DictationInvariant.violation(rules: input, refined: output, names: nameTokens) { return why }
        if Double(o) > Double(i) * 1.6 + 20 { return "too long (\(o) vs \(i))" }
        if i >= 25, Double(o) < Double(i) * 0.3 - 5 { return "too short (\(o) vs \(i))" }
        let low = output.lowercased()
        if replyStarts.contains(where: { low.hasPrefix($0) && !input.lowercased().hasPrefix($0) }) { return "looks like a reply" }
        let known = Set(content(input)).union(content(names)).union(allowed)
        let out = content(output)
        guard out.count >= 4 else { return nil }
        let knownPrefix = Set(known.map { String($0.prefix(4)) })
        let novel = out.filter { !known.contains($0) && !knownPrefix.contains(String($0.prefix(4))) }
        if Double(novel.count) > Double(out.count) * 0.2 { return "new words: \(novel.prefix(4).joined(separator: ","))" }
        return nil
    }

    /// Models wrap answers in quotes or label them.
    static func unwrap(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for label in ["Cleaned text:", "Output:", "Fragment:"] where t.hasPrefix(label) { t = String(t.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        if t.count > 2, (t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("“") && t.hasSuffix("”")) { t = String(t.dropFirst().dropLast()) }
        return t
    }
}

final class PhraseRefiner: @unchecked Sendable {
    struct Done { var text: String; var how: String; var ms: Int }

    /// Opt-in (U5, local first): the deterministic invariant in DictationGuard runs always; Jev only when the user turns this on.
    static var jevCheck: Bool { UserDefaults.standard.object(forKey: "dictation.jevCheck") as? Bool ?? false }
    static var cloud: Bool { UserDefaults.standard.object(forKey: "dictation.cloudRefine") as? Bool ?? false }
    /// How long key-up waits for the last phrase's refine; past it, the rule-cleaned phrase is typed. Unless
    /// `dictation.tailBudgetMs` is set, it is 0.22 s when the model has recently answered inside that, else 0: waiting
    /// for a model that takes seconds only delays the text (Qwen 4B: 1–3 s a phrase; Apple's model is much faster).
    static var tailBudget: TimeInterval {
        if UserDefaults.standard.object(forKey: "dictation.tailBudgetMs") != nil { return UserDefaults.standard.double(forKey: "dictation.tailBudgetMs") / 1000 }
        return modelMs <= 180 ? 0.22 : 0
    }
    /// Smoothed time of the last model answers (ms). Starts pessimistic.
    private(set) static var modelMs: Double = 1500
    private static let msLock = NSLock()
    private static func noteModel(ms: Int) { msLock.lock(); modelMs = modelMs * 0.6 + Double(ms) * 0.4; msLock.unlock() }

    private let q = DispatchQueue(label: "jarvis.dictation.refine", qos: .userInitiated)
    private let cond = NSCondition()
    private var done: [Int: Done] = [:]
    private var submitted = 0
    private let style: DictationStyle, app: String?, names: String, enabled: Bool
    private let nameTokens: Set<String>
    private var before: String?     // text already in the field, then the previous phrase (refine queue only)
    var log: (String) -> Void = { jarvisLog($0) }
    /// Eval only (`--dictation-check`): sees the text before and after a model. Never set in the app: dictated text stays out of the log.
    var trace: ((String, String, String) -> Void)?

    init(style: DictationStyle, app: String?, before: String?, enabled: Bool) {
        self.style = style; self.app = app; self.before = before; self.enabled = enabled
        self.names = DictationDictionary.shared.promptNames
        self.nameTokens = DictationInvariant.dictionaryNames()
    }

    /// The text already in the field, if the first phrase hasn't been refined yet.
    func setBefore(_ s: String?) { q.async { [self] in if before == nil { before = s } } }

    /// Any thread. `raw` is the recogniser's text for one phrase.
    func submit(index: Int, raw: String) {
        cond.lock(); submitted += 1; cond.unlock()
        q.async { [self] in
            let t0 = Date()
            var result = work(raw)
            result.ms = Int(Date().timeIntervalSince(t0) * 1000)
            if ["apple", "local", "cloud"].contains(result.how) { Self.noteModel(ms: result.ms) }
            cond.lock(); done[index] = result; cond.broadcast(); cond.unlock()
        }
    }

    /// Wait until every submitted phrase is done or the deadline passes; returns what is ready.
    func collect(count: Int, deadline: Date) -> [Int: Done] {
        cond.lock(); defer { cond.unlock() }
        while done.count < count, cond.wait(until: deadline) {}
        return done
    }

    private func work(_ raw: String) -> Done {
        let rules = DictationCleanup.understand(raw).text
        defer { if !rules.isEmpty { before = rules } }
        let words = rules.split(whereSeparator: \.isWhitespace).count
        guard enabled, style != .verbatim, words >= 3 else { return Done(text: rules, how: "rules", ms: 0) }
        var out: String?, how = "rules"
        let ctx = before
        if TypedBrain.isAvailable,
           let r = TypedBrain.polish(DictationSpec.appleRequest(rules, style: style, names: names, before: ctx, app: app), timeout: 4), !r.isEmpty {
            out = r; how = "apple"
        } else if LocalBrain.shared.isAvailable, LocalBrain.shared.isWarm,
                  let r = LocalBrain.shared.complete(system: DictationSpec.system(style: style, names: names, app: app), user: DictationSpec.user(rules, before: ctx),
                                                     maxTokens: 220, timeout: 4), !r.isEmpty {
            out = r; how = "local"
        } else if Self.cloud, let r = cloudRefine(DictationSpec.appleRequest(rules, style: style, names: names, before: ctx, app: app)), !r.isEmpty {
            out = r; how = "cloud"
        }
        trace?(how, rules, out ?? "(none)")
        guard var text = out.map(DictationGuard.unwrap) else { return Done(text: rules, how: "rules", ms: 0) }
        if let why = DictationGuard.reject(input: rules, output: text, names: names, nameTokens: nameTokens) {
            log("dictation: refine dropped (\(why)); using the rule-cleaned phrase")
            return Done(text: rules, how: "rules (guard)", ms: 0)
        }
        if text != rules, Self.jevCheck, !DictationInvariant.onlyCosmetic(rules, text), rules.split(separator: " ").count >= 4,
           let p = Jev.polishIsFaithful(raw: rules, polished: text), p < 0.5 {
            log("dictation: Jev says the refine changed the meaning (\(String(format: "%.2f", p))); using the rule-cleaned phrase")
            text = rules; how = "rules (jev)"
        }
        return Done(text: text, how: how, ms: 0)
    }

    /// Off by default. `claude -p` with every tool off, no hooks or settings, nothing saved (review H1).
    private func cloudRefine(_ prompt: String) -> String? {
        guard let path = Self.claudeBinary else { return nil }
        let dir = NSString(string: "~/.jarvis/work").expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let r = runProcess(path, ["-p", prompt, "--model", "haiku", "--max-turns", "1", "--output-format", "text",
                                  "--tools", "", "--permission-mode", "plan", "--no-session-persistence", "--setting-sources", ""],
                           cwd: dir, timeout: 12)
        let t = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.code == 0 && !t.isEmpty ? t : nil
    }
    private static var claudeBinary: String? {
        ["~/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"].map { NSString(string: $0).expandingTildeInPath }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
