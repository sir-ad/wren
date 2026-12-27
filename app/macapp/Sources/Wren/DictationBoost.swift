// DictationBoost: bias Parakeet toward your terms ("Wren", "Acme", team names) with FluidAudio's CTC keyword spotter.
//
// Parakeet takes no text prompt (Whisper did), so a term it has never seen comes out as the nearest English words
// ("Wren" → "charges"). FluidAudio's answer is a second, small CTC model (Parakeet CTC 110M, ~106 MB, CC-BY-4.0, from
// huggingface.co/FluidInference/parakeet-ctc-110m-coreml, downloaded once beside the main model) that listens to the same
// audio, scores each vocabulary term against it frame by frame, and replaces a decoded word only when the term fits the
// sound better than the word does and the spelling is close enough (`VocabularyBoostingSession.rescore`).
//
// Cost: one extra CTC pass over the phrase. It runs on the phrase while the key is
// still held (DictationStream), so key-up only pays for the last phrase. The vocabulary is the dictionary
// (DictationDictionary.boostEntries: vocabulary.txt, team.md, glossary.md, today's attendees, `wrong => Right` aliases);
// the session is rebuilt in the background when one of those files changes, and the old one keeps serving meanwhile.
//
// Settings: dictation.boost (on/off). Eval knobs, never in the UI: dictation.boost.cbw, dictation.boost.sim.

import Foundation
import FluidAudio

final class DictationBoost: @unchecked Sendable {
    static let shared = DictationBoost()
    static var enabled: Bool { UserDefaults.standard.object(forKey: "dictation.boost") as? Bool ?? true }

    struct Result: Sendable { var text: String; var applied: [String]; var detected: [String] }

    private let lock = NSLock()
    private var models: CtcModels?
    private var session: VocabularyBoostingSession?
    private var sessionStamp = ""
    private var loading = false, building = false
    private var failedAt: Date?

    var ready: Bool { lock.lock(); defer { lock.unlock() }; return session != nil }

    /// Cheap to call on every key-down: loads the CTC model once, then keeps the session current with the dictionary.
    func warmUp() {
        guard Self.enabled else { return }
        let want = DictationDictionary.shared.boostEntries
        lock.lock()
        if (failedAt.map { Date().timeIntervalSince($0) < 300 } ?? false) || loading || building
            || (session != nil && sessionStamp == want.stamp) { lock.unlock(); return }
        let have = models
        if have == nil { loading = true } else { building = true }
        lock.unlock()
        Task.detached(priority: .utility) { [self] in
            let t0 = Date()
            do {
                let m: CtcModels
                if let have { m = have } else { m = try await CtcModels.downloadAndLoad(variant: .ctc110m) }
                let s = try await Self.makeSession(models: m, entries: want.entries)
                finish(models: m, session: s, stamp: want.stamp)
                wrenLog(String(format: "dictation: vocabulary booster ready, %d terms, %.1f s", want.entries.count, Date().timeIntervalSince(t0)))
            } catch {
                fail()
                wrenLog("dictation: vocabulary booster unavailable (\(error)); the sounds-like pass stays")
            }
        }
    }

    private func finish(models m: CtcModels, session s: VocabularyBoostingSession, stamp: String) {
        lock.lock(); defer { lock.unlock() }
        models = m; session = s; sessionStamp = stamp; loading = false; building = false
    }
    private func fail() { lock.lock(); defer { lock.unlock() }; loading = false; building = false; failedAt = Date() }
    private var current: VocabularyBoostingSession? { lock.lock(); defer { lock.unlock() }; return session }

    static var thresholds: VocabularyBoostingSession.Thresholds {
        let d = UserDefaults.standard
        return .init(cbw: d.object(forKey: "dictation.boost.cbw") != nil ? Float(d.double(forKey: "dictation.boost.cbw")) : nil,
                     minSimilarity: Float(d.object(forKey: "dictation.boost.sim") != nil ? d.double(forKey: "dictation.boost.sim") : 0.55))
    }

    private static func makeSession(models: CtcModels, entries: [(text: String, aliases: [String])]) async throws -> VocabularyBoostingSession {
        let terms = entries.map { CustomVocabularyTerm(text: $0.text, weight: nil, aliases: $0.aliases.isEmpty ? nil : $0.aliases) }
        return try await VocabularyBoostingSession(vocabulary: CustomVocabularyContext(terms: terms), ctcModels: models, thresholds: thresholds)
    }

    /// Which of the rescorer's replacements to keep. Measured on the term eval: turning a word Parakeet
    /// heard as a non-word ("Sorab") into a name has a score margin of 3 or more; turning ordinary words into a name ("three"
    /// → Leo, "mark ship" → Ruby, "swatted" → Ivy) is mostly under 3 or a loose spelling. So:
    ///  · a span containing a word that is itself one of your names stays as heard ("Ryan will" is not "Ryan Moore");
    ///  · ordinary English words are replaced only with a margin ≥ 3 and a close spelling (>0.6); that still turns
    ///    "time keep" into Timekeep and "ads" into ATS, but not "three" into Leo.
    static func accept(_ r: VocabularyRescorer.RescoringResult, keep: Set<String>) -> Bool {
        func bare(_ w: String) -> String { w.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" || $0 == " " } }
        let words = bare(r.originalWord).split(separator: " ").map(String.init)
        if words.contains(where: { keep.contains($0) }) || keep.contains(words.joined(separator: " ")) { return false }
        guard let to = r.replacementWord, let rs = r.replacementScore else { return false }
        let common = DictationDictionary.commonWords
        let ordinary = words.allSatisfy { !$0.contains(where: \.isLetter) || common.contains($0) }
        guard ordinary else { return true }
        let a = words.joined().filter(\.isLetter), b = to.lowercased().filter(\.isLetter)
        let sim = 1 - Double(DictationDictionary.distance(a, b)) / Double(max(1, max(a.count, b.count)))
        return rs - r.originalScore >= 3.0 && sim > 0.6
    }

    /// Async because the CTC pass is. nil = booster not ready, or nothing changed.
    func rescore(text: String, timings: [TokenTiming], samples: [Float]) async -> Result? {
        guard let s = current, !timings.isEmpty else { return nil }
        guard let out = await s.rescore(text: text, tokenTimings: timings, audioSamples: samples) else { return nil }
        // A word that is itself one of your terms stays as heard: Parakeet's "Ryan" must not become "Raju" because the
        // acoustics are close (both are in team.md). Rebuild the text from the replacements that remain.
        let keep = DictationDictionary.shared.termsIn(text, everyName: true)
        if ProcessInfo.processInfo.environment["WREN_BOOST_DEBUG"] != nil {      // eval only
            for r in out.replacements { print("    boost: \"\(r.originalWord)\" → \"\(r.replacementWord ?? "-")\" replace=\(r.shouldReplace) (\(r.reason)) keep=\(keep.sorted())") }
        }
        let all = out.replacements.filter(\.shouldReplace)
        let ok = all.filter { Self.accept($0, keep: keep) }
        var final = out.text
        if ok.count != all.count {
            final = text
            var from = 0
            for r in ok {
                guard let to = r.replacementWord else { continue }
                let ns = final as NSString
                let pattern = "\\b" + NSRegularExpression.escapedPattern(for: r.originalWord) + "\\b"
                let rng = ns.range(of: pattern, options: .regularExpression, range: NSRange(location: from, length: ns.length - from))
                guard rng.location != NSNotFound else { continue }
                final = ns.replacingCharacters(in: rng, with: to)
                from = rng.location + (to as NSString).length
            }
        }
        let applied = ok.compactMap(\.replacementWord)
        return Result(text: out.wasModified ? final : text, applied: applied, detected: out.detectedTerms)
    }
}
