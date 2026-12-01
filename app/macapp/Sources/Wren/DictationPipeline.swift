// DictationPipeline: from the recogniser's phrases to the text that is typed at key-up.
//
// Phrases were already recognised and refined while the key was held (DictationStream, PhraseRefiner). Here they are
// stitched into one text. Anything that reaches across phrases ("scratch that", "no wait", "new line", a press-key
// command) is handled on the whole text by the rule engine as before, and only then is the whole text refined, with
// the same models and guards, because per-phrase refine can't see across a boundary.

import Foundation

enum DictationPipeline {
    struct Output {
        var text: String
        var understood: (text: String, edits: SpokenEdits.Result)
        var path: String       // "phrases" | "whole" | "rules"
        var refineMs: Int
    }

    static func run(raw: String, stream: DictationStream?, refiner: PhraseRefiner?, style: DictationStyle, app: String?,
                    before: String?, polish: Bool) -> Output {
        let t0 = Date()
        let understood = DictationCleanup.understand(raw)
        let cross = !understood.edits.notes.isEmpty || !understood.edits.keys.isEmpty
        let phrases = stream?.phraseTexts ?? []
        if let refiner, let stream, !cross, style != .verbatim, !phrases.isEmpty {
            let got = refiner.collect(count: phrases.count, deadline: Date().addingTimeInterval(PhraseRefiner.tailBudget))
            let parts = phrases.indices.map { i -> String in got[i]?.text ?? DictationCleanup.understand(phrases[i]).text }
            for i in phrases.indices {
                let g = got[i]
                refiner.log("dictation: phrase \(i + 1) refine: \(g.map { "\($0.how) \($0.ms) ms" } ?? "not ready, rules text")")
            }
            return Output(text: join(parts, spans: stream.phraseSpans), understood: understood, path: "phrases",
                          refineMs: Int(Date().timeIntervalSince(t0) * 1000))
        }
        var text = understood.text
        var path = "rules"
        if polish, style != .verbatim, !text.isEmpty, DictationCleanup.needsPolish(text) {
            let one = PhraseRefiner(style: style, app: app, before: before, enabled: true)
            one.submit(index: 0, raw: text)
            if let d = one.collect(count: 1, deadline: Date().addingTimeInterval(4))[0], d.how.hasPrefix("rules") == false {
                text = d.text; path = "whole"
            }
        }
        return Output(text: text, understood: understood, path: path, refineMs: Int(Date().timeIntervalSince(t0) * 1000))
    }

    /// Phrases were cut at pauses, and the recogniser ends every phrase as if it were a sentence ("… for people." then
    /// "For people who…"). A short gap and a word that continues a sentence means one sentence: the full stop goes and
    /// the next phrase starts lowercase. Only continuation words are lowercased, never a name.
    static func join(_ parts: [String], spans: [(start: Int, end: Int)]) -> String {
        var out = ""
        for (i, p0) in parts.enumerated() where !p0.isEmpty {
            var p = p0
            if !out.isEmpty {
                let gap = i < spans.count && i > 0 ? Double(spans[i].start - spans[i - 1].end) / 16000 : 9
                let first = String(p.prefix { !$0.isWhitespace && !",.!?;:".contains($0) }).lowercased()
                if gap < 0.7, DictationContext.continuers.contains(first), first != "i",
                   out.hasSuffix("."), !out.hasSuffix(".."), let c = p.first, c.isUppercase {
                    out.removeLast()
                    p = c.lowercased() + p.dropFirst()
                }
                out += out.hasSuffix("\n") ? "" : " "
            }
            out += p
        }
        return out
    }
}
