// DictationRefine: clean each phrase while you are still talking.
//
// Each finished phrase (DictationStream) is handed here the moment its text arrives. A serial queue runs the
// rule clean-up (SpokenEdits, fillers) and then a small local model, in this order: Apple's on-device model
// (macOS 26), then LocalBrain's llama-server (only when already warm). Cloud is off unless the user turns on
// `dictation.cloudRefine`; then `claude -p` runs with every tool off (review H1). A refine that fails a guard
// is dropped and the rule-cleaned phrase stands in (DictationGuard, then the Jev meaning check). At key-up only
// the last phrase can still be pending; the caller waits for it at most `tailBudget`.
//
// What "right" means is written in DictationSpec.md.

import Foundation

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

    /// nil = fine; otherwise why it was rejected.
    static func reject(input: String, output: String, names: String) -> String? {
        let i = input.count, o = output.count
        if o == 0 { return "empty" }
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

    static var jevCheck: Bool { UserDefaults.standard.object(forKey: "dictation.jevCheck") as? Bool ?? true }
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
    private var before: String?     // text already in the field, then the previous phrase (refine queue only)
    var log: (String) -> Void = { jarvisLog($0) }
    /// Eval only (`--dictation-check`): sees the text before and after a model. Never set in the app: dictated text stays out of the log.
    var trace: ((String, String, String) -> Void)?

    init(style: DictationStyle, app: String?, before: String?, enabled: Bool) {
        self.style = style; self.app = app; self.before = before; self.enabled = enabled
        self.names = DictationDictionary.shared.promptNames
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
        if let why = DictationGuard.reject(input: rules, output: text, names: names) {
            log("dictation: refine dropped (\(why)); using the rule-cleaned phrase")
            return Done(text: rules, how: "rules (guard)", ms: 0)
        }
        if text != rules, Self.jevCheck, rules.split(separator: " ").count >= 4,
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
