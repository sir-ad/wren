// DictationHybrid: a second opinion from warm Whisper (with the vocabulary prompt) on a phrase Parakeet was unsure of.
//
// Parakeet is fast (~60 ms) but takes no prompt; Whisper takes the vocabulary as a prompt but needs ~1 s a phrase. So
// Parakeet answers first and the phrase goes on its way; when Parakeet reported shaky words (token confidence under
// `dictation.shakyBelow`) and the booster found nothing for them, the same audio is sent to Whisper on a separate queue.
// Its text replaces Parakeet's only when it passes `prefer`: it must contain a dictionary term that Parakeet's text
// lacks, and that term must sound like one of Parakeet's shaky words (so a prompt echo can't invent a name). A reply
// that arrives after key-up is dropped: the hybrid never delays the text (DictationStream.close).
//
// Setting: dictation.hybrid (on/off).

import Foundation

enum DictationHybrid {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "dictation.hybrid") as? Bool ?? true }

    /// Worth a Whisper pass? Parakeet only, with shaky words, and the booster didn't already put a term in.
    static func wantsSecondOpinion(_ h: DictationEngine.Heard) -> Bool {
        enabled && h.engine == .parakeet && !h.shaky.isEmpty && h.applied.isEmpty
    }

    /// Whisper's text if it is clearly the better one for this phrase, else nil (keep Parakeet's).
    static func prefer(parakeet p: String, whisper w: String, shaky: [String]) -> String? {
        let dict = DictationDictionary.shared
        let pw = dict.apply(p, terms: dict.terms), ww = dict.apply(w, terms: dict.terms)
        let had = dict.termsIn(pw), got = dict.termsIn(ww)
        let extra = got.subtracting(had)
        guard !extra.isEmpty else { return nil }
        // Every extra term must sound like a shaky word, or a pair of neighbouring words, of Parakeet's text.
        let words = p.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        let candidates = Set(words.filter { s in shaky.contains { $0.lowercased() == s.lowercased() } }
                             + zip(words, words.dropFirst()).filter { a, b in shaky.contains { $0.lowercased() == a.lowercased() || $0.lowercased() == b.lowercased() } }.map { "\($0) \($1)" })
        for term in extra {
            let tk = DictationDictionary.key(term)
            let near = candidates.contains { c in
                let ck = DictationDictionary.key(c)
                return DictationDictionary.distance(tk, ck) <= max(2, tk.count / 2)
            }
            if !near { return nil }
        }
        return w
    }
}
