// WakeName — is this caption text someone *calling* Jarvis, or just saying the word?
//
// The second wake path feeds the on-device speech recogniser's partial text here. It used to be a five-spelling
// regex anywhere in the text, so "…when I told Jarvis" woke it, while "Hey Jervis"-style mishearings outside the
// list didn't. Now:
//   • fuzzy: the word is folded to how it sounds (w→v, z→s, ee→i, a trailing h dropped) and compared to "jarvis"
//     by edit distance; ≤1 is the name, 2 or a known sound-alike ("travis", "service") is only "maybe";
//   • addressed: the name has to open the sentence ("Jarvis, …", "Hey Jarvis …"), follow a greeting, or close a
//     short question ("what's next, Jarvis?"). After "told / asked / about / the …" it's a mention, not a call;
//   • fused with the acoustic model: if the wake model came close in the last two seconds ("near"), the name
//     anywhere counts, and a "maybe" counts after a greeting.

import Foundation

enum WakeName {
    private static let greetings: Set<String> = ["hey", "hi", "hello", "ok", "okay", "yo", "hai", "hay", "he", "a", "arre", "oi"]
    private static let fillers: Set<String> = ["so", "um", "uh", "and", "oh", "right", "please", "yeah", "achha", "acha"]
    /// Words that make the name a mention ("I told Jarvis") rather than a call, even if the wake model came close.
    private static let mention: Set<String> = ["told", "tell", "telling", "ask", "asked", "asking", "about", "with", "using",
                                               "use", "called", "named", "said", "says", "say"]
    /// Weaker: "the Jarvis app" is a mention, but "the Jarvis" is also how "Hey Jarvis" gets misheard. These reject only
    /// when the wake model didn't come close.
    private static let softMention: Set<String> = ["the", "my", "to", "of", "that", "this", "like", "from", "for", "is", "was"]
    /// Seen in the logs and in the recogniser's output for Indian, British and American "Hey Jarvis".
    private static let soundAlikes: Set<String> = ["travis", "chavis", "charvis", "davis", "harvis", "garvis", "service", "jarvik", "jarred"]

    enum Strength { case name, maybe }

    /// Folded spelling: roughly how it sounds.
    static func fold(_ w: String) -> String {
        var s = w.lowercased()
        if s.hasSuffix("'s") { s.removeLast(2) }
        s = s.replacingOccurrences(of: "ee", with: "i").replacingOccurrences(of: "w", with: "v")
             .replacingOccurrences(of: "z", with: "s").replacingOccurrences(of: "ch", with: "j")
        if s.hasSuffix("sh") { s.removeLast() }                  // "jarvish"
        if s.hasSuffix("h") { s.removeLast() }
        return s
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var prev = row[0]; row[0] = i
            for j in 1...b.count {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return row[b.count]
    }

    static func strength(_ word: String) -> Strength? {
        let f = fold(word)
        guard f.count >= 4, f.count <= 8 else { return nil }
        if soundAlikes.contains(word.lowercased()) { return .maybe }
        let d = distance(f, "jarvis")
        if d <= 1 { return .name }
        // "javis", "jarvas", "jervis", "jarvi": distance 1–2 but they start like the name.
        if d == 2, f.hasPrefix("j") { return .maybe }
        return nil
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !($0.isLetter || $0 == "'") }).map(String.init).filter { !$0.isEmpty }
    }

    /// Why this text is someone calling Jarvis (for the log), or nil if it isn't.
    static func addressed(_ text: String, nearMiss: Bool) -> String? {
        let w = words(text)
        guard !w.isEmpty else { return nil }
        var best: String?
        for (i, word) in w.enumerated() {
            guard let s = strength(word) else { continue }
            let before = i > 0 ? w[i - 1] : ""
            let afterGreeting = greetings.contains(before)
            // Position ignoring a leading greeting/filler or two: "Hey Jarvis", "So, Jarvis", "Okay so Jarvis".
            let opens = w[..<i].allSatisfy { greetings.contains($0) || fillers.contains($0) } && i <= 2
            let mentioned = mention.contains(before)
            let soft = softMention.contains(before)
            let closesShort = i == w.count - 1 && w.count <= 8 && i > 0 && !mentioned && !soft
            switch s {
            case .name:
                if mentioned { continue }
                if opens { return afterGreeting ? "greeting + name" : "opens with the name" }
                if afterGreeting { return "greeting + name" }
                if nearMiss { return "name, and the wake model came close" }
                if closesShort { best = best ?? "ends a short question with the name" }
            case .maybe:
                if afterGreeting && nearMiss { return "greeting + \"\(word)\", and the wake model came close" }
                if opens && nearMiss { return "opens with \"\(word)\", and the wake model came close" }
            }
        }
        return best
    }
}
