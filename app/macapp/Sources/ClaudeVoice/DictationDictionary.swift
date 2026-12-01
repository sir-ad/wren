// DictationDictionary: the custom dictionary for dictation, built once and cached.
//
// Sources: ~/.jarvis/vocabulary.txt (your list; every term is applied), plus names and terms imported from
// ~/.jarvis/knowledge/team.md (bold full names) and glossary.md (first table column, acronyms and camel-case names only). Imported single words are only
// applied when they are not ordinary English words ("Will", "pod" stay as spoken); they still go into the refine
// prompt. The compiled form (terms, one alternation regex, the sounds-like index) is rebuilt only when one of the
// files changes (modification times), never per key-up (review L7).
//
// Parakeet has no text prompt (Whisper did), so names are fixed here: exact case-insensitive replace, and a
// sounds-like pass for non-words ("Charvis" → Jarvis) that never touches a real word.

import Foundation

final class DictationDictionary: @unchecked Sendable {
    static let shared = DictationDictionary()
    private let lock = NSLock()
    private var stamp = ""
    private var explicit: [String] = []        // vocabulary.txt
    private var imported: [String] = []        // team + glossary (all)
    private var applied: [String] = []         // what the exact-replace pass uses
    private var names = ""                     // for refine prompts
    private var rxKey = "", rx: NSRegularExpression?, canon: [String: String] = [:]
    private var phonetic: [String: [String]] = [:]
    private var aliases: [String: String] = [:]   // "charges => Jarvis" lines in vocabulary.txt: wrong (lowercase) → right
    private static let home = NSString(string: "~/.jarvis").expandingTildeInPath
    private var files: [String] { [Vocabulary.file, Self.home + "/knowledge/team.md", Self.home + "/knowledge/glossary.md",
                                   NSString(string: "~/.jarvis/preflight/agenda.json").expandingTildeInPath] }

    var terms: [String] { refresh(); return applied }
    /// Terms for the acoustic booster (DictationBoost): the applied terms, each with its `wrong => Right` aliases,
    /// plus the stamp of the files they came from (a change means the booster must rebuild).
    var boostEntries: (stamp: String, entries: [(text: String, aliases: [String])]) {
        refresh()
        lock.lock(); defer { lock.unlock() }
        var byRight: [String: [String]] = [:]
        for (wrong, right) in aliases { byRight[right.lowercased(), default: []].append(wrong) }
        var seen = Set<String>(), out: [(String, [String])] = []
        // Every name, ordinary-looking or not: the exact-replace pass skips "Ryan" (it is in the English word list), but
        // the booster needs it as a competitor so "Ryan" is not turned into "Raju" by a close sound.
        for t in explicit + imported where seen.insert(t.lowercased()).inserted {
            if t.count > 6, t == t.uppercased() { continue }       // Jira keys like AIHELPDESK: the spotter fires on ordinary words
            out.append((t, byRight[t.lowercased()] ?? []))
        }
        for (right, wrongs) in byRight where seen.insert(right).inserted {      // an alias whose target isn't a listed term
            out.append((aliases.first(where: { $0.value.lowercased() == right })?.value ?? right, wrongs))
        }
        return (stamp, out)
    }
    /// "Name, Name, …" for the refine prompt: vocabulary, today's attendees, imported names (capped).
    var promptNames: String { refresh(); return names }

    private func refresh() {
        lock.lock(); defer { lock.unlock() }
        let now = files.map { p -> String in
            let t = (try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(Int(t))"
        }.joined(separator: ":")
        if now == stamp { return }
        stamp = now
        Vocabulary.ensureFile()
        let all = Self.lines(Vocabulary.file).filter { !$0.hasPrefix("#") && $0.count >= 2 && $0.contains(where: \.isLetter) }
        aliases = [:]
        for l in all where l.contains("=>") {
            let p = l.components(separatedBy: "=>").map { $0.trimmingCharacters(in: .whitespaces) }
            if p.count == 2, !p[0].isEmpty, !p[1].isEmpty { aliases[p[0].lowercased()] = p[1] }
        }
        explicit = all.filter { !$0.contains("=>") }
        let known = Set((all.filter { !$0.contains("=>") } + Self.importTeam(Self.home + "/knowledge/team.md") + Self.importGlossary(Self.home + "/knowledge/glossary.md")).map { $0.lowercased() })
        for (term, wrongs) in Self.builtinAliases where known.contains(term.lowercased()) {      // only for terms you actually have
            for w in wrongs where aliases[w.lowercased()] == nil { aliases[w.lowercased()] = term }
        }
        imported = Self.importTeam(Self.home + "/knowledge/team.md") + Self.importGlossary(Self.home + "/knowledge/glossary.md")
        let common = Self.commonWords
        var seen = Set<String>(), out: [String] = []
        for t in explicit where seen.insert(t.lowercased()).inserted { out.append(t) }
        for t in imported where seen.insert(t.lowercased()).inserted {
            // Multi-word names always; a single word only if it is not an ordinary word.
            if t.contains(" ") || !common.contains(t.lowercased()) { out.append(t) }
        }
        applied = out
        var prompt = Vocabulary.whisperPrompt().components(separatedBy: ", ").filter { !$0.isEmpty }
        var have = Set(prompt.map { $0.lowercased() })
        for t in imported where have.insert(t.lowercased()).inserted { prompt.append(t) }
        names = String(prompt.joined(separator: ", ").prefix(900))
        rxKey = ""    // recompile on next apply
        phonetic = [:]
        for t in applied where t.count >= 4 && !t.contains(" ") && t.allSatisfy({ $0.isLetter }) && !t.dropFirst().contains(where: \.isUppercase) {
            phonetic[Self.key(t), default: []].append(t)      // plain names and words (Jarvis, Vanderberg); acronyms are left to the exact pass
        }
        jarvisLog("dictation: dictionary \(applied.count) terms (\(explicit.count) yours, \(imported.count) imported)")
    }

    /// Dictionary terms (canonical spelling, lowercase) that occur as whole words in `text`. `everyName` also counts
    /// names that are ordinary English words (Ryan, Singh), which the exact-replace pass leaves alone.
    func termsIn(_ text: String, everyName: Bool = false) -> Set<String> {
        let low = " " + String(text.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }) + " "
        var out = Set<String>()
        for t in (everyName ? boostEntries.entries.map(\.text) : terms) {
            let k = t.lowercased()
            if low.contains(" " + k + " ") { out.insert(k) }
        }
        return out
    }

    /// Exact replace (one cached regex), then the sounds-like pass.
    func apply(_ text: String, terms: [String]) -> String {
        lock.lock()
        let key = terms.joined(separator: "\u{1}") + "\u{2}" + aliases.keys.sorted().joined(separator: "\u{1}")
        if key != rxKey {
            rxKey = key
            var c = Dictionary(terms.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            for (wrong, right) in aliases { c[wrong] = right }
            canon = c
            let alt = (terms + Array(aliases.keys)).sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            rx = alt.isEmpty ? nil : try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])(?:" + alt + ")(?![\\p{L}\\p{N}])", options: [.caseInsensitive])
        }
        let re = rx, map = canon, ph = phonetic
        lock.unlock()
        var s = text
        if let re {
            let ns = s as NSString
            var out = "", last = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let hit = ns.substring(with: m.range)
                out += map[hit.lowercased()] ?? hit
                last = m.range.location + m.range.length
            }
            s = out + ns.substring(from: last)
        }
        guard !ph.isEmpty, let word = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])[A-Za-z]{3,}(?![\\p{L}\\p{N}])") else { return s }
        return Self.soundsLike(s, word: word, map: map, ph: ph)
    }

    /// Words, and pairs of neighbouring words, that sound like a dictionary name but aren't an ordinary word:
    /// "Charvis" → Jarvis, "Vander berg" → Vanderberg. Never touches an ordinary English word (an alias line is the way
    /// to turn "charges" into Jarvis), and a pair needs one part that isn't a word.
    static func soundsLike(_ s: String, word: NSRegularExpression, map: [String: String], ph: [String: [String]]) -> String {
        let common = Self.commonWords
        let ns = s as NSString
        let ms = word.matches(in: s, range: NSRange(location: 0, length: ns.length))
        var out = "", last = 0, i = 0
        func put(_ r: NSRange, _ with: String) {
            out += ns.substring(with: NSRange(location: last, length: r.location - last)) + with
            last = r.location + r.length
        }
        while i < ms.count {
            let m = ms[i], w = ns.substring(with: m.range), lw = w.lowercased()
            if map[lw] != nil { i += 1; continue }
            if i + 1 < ms.count {
                let n = ms[i + 1]
                let gap = ns.substring(with: NSRange(location: m.range.location + m.range.length, length: n.range.location - m.range.location - m.range.length))
                let w2 = ns.substring(with: n.range).lowercased()
                let cat = lw + w2
                if gap == " ", cat.count >= 6, map[w2] == nil, !(common.contains(lw) && common.contains(w2)),
                   let best = ph[Self.key(cat)]?.first(where: { Self.distance($0.lowercased(), cat) <= 1 }) {
                    put(NSRange(location: m.range.location, length: n.range.location + n.range.length - m.range.location), best)
                    i += 2; continue
                }
            }
            if w.count >= 4, !common.contains(lw), let cands = ph[Self.key(w)],
               let best = cands.first(where: { Self.distance($0.lowercased(), lw) <= (w.count >= 5 ? 2 : 1) }) { put(m.range, best) }
            i += 1
        }
        return out + ns.substring(from: last)
    }

    /// How Parakeet and Whisper both spell a few product names when they have never seen them (measured on the term eval,
    /// plan v5-dictation.md). Used only when the term is in your dictionary; your own `wrong => Right` lines win.
    /// Real words ("charges") are never here: the booster hears those acoustically, or you add an alias line yourself.
    static let builtinAliases: [String: [String]] = [
        "Acme": ["Ackme", "Ack me"],
        "Timekeep": ["time keep", "timeoffice"],
        "helpAI": ["one AI", "one A I", "1 AI", "1AI"],
        "Jarvis": ["Jarvish", "Jervis", "Jarwis", "Javis", "Charvis"],
    ]

    // MARK: Importers

    private static func lines(_ path: String) -> [String] {
        ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// "**Ken Jones, Founder.**" → "Ken Jones", "Ken", "Jones".
    private static func importTeam(_ path: String) -> [String] {
        guard let s = try? String(contentsOfFile: path, encoding: .utf8),
              let re = try? NSRegularExpression(pattern: #"\*\*([A-Z][A-Za-z'’\-]+(?: [A-Z][A-Za-z'’\-]+){1,2})[,.*]"#) else { return [] }
        var out: [String] = []
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range(at: 1), in: s) else { continue }
            let full = String(s[r]); out.append(full)
            for part in full.split(separator: " ") where part.count >= 4 { out.append(String(part)) }
        }
        return out
    }

    /// First column of the markdown tables: `| CL | Project Lark … |` → "CL".
    private static func importGlossary(_ path: String) -> [String] {
        var out: [String] = []
        for l in lines(path) where l.hasPrefix("|") {
            let cell = l.split(separator: "|", omittingEmptySubsequences: false).dropFirst().first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            let t = cell.replacingOccurrences(of: "`", with: "")
            // Only acronyms and camel-case names (CL, NFR, HubSpot, Acme): a capitalised ordinary word or phrase
            // ("Grooming", "Command Center") must not be forced to a capital in running prose.
            guard t.count >= 2, t.count <= 24, t.lowercased() != "term", !t.contains(" "), !t.contains("-"), !t.contains("/"),
                  t.dropFirst().contains(where: \.isUppercase) else { continue }
            out.append(t)
        }
        return out
    }

    // MARK: Words and sounds

    /// Ordinary English words, lowercase (macOS ships /usr/share/dict/words). Loaded once.
    static let commonWords: Set<String> = {
        guard let s = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else { return [] }
        return Set(s.split(separator: "\n").map { $0.lowercased() })
    }()

    /// A small metaphone: ch/j/soft g → J, soft c → S, ph → F, vowels dropped after the first letter, doubles merged.
    static func key(_ w: String) -> String {
        var c = Array(w.lowercased().filter { $0.isLetter })
        for p in ["kn", "gn", "pn", "wr"] where String(c.prefix(2)) == p { c.removeFirst() }
        var out = "", i = 0
        func at(_ j: Int) -> Character { j >= 0 && j < c.count ? c[j] : " " }
        while i < c.count {
            let ch = c[i]; var add = ""
            switch ch {
            case "a", "e", "i", "o", "u": add = i == 0 ? "a" : ""
            case "c": if at(i + 1) == "h" { add = "j"; i += 1 } else if "eiy".contains(at(i + 1)) { add = "s" } else if at(i + 1) == "k" { add = "k"; i += 1 } else { add = "k" }
            case "g": add = "eiy".contains(at(i + 1)) ? "j" : "g"
            case "d": if at(i + 1) == "g" { add = "j"; i += 1 } else { add = "d" }
            case "p": if at(i + 1) == "h" { add = "f"; i += 1 } else { add = "p" }
            case "s": if at(i + 1) == "h" { add = "x"; i += 1 } else { add = "s" }
            case "t": if at(i + 1) == "h" { add = "0"; i += 1 } else { add = "t" }
            case "q": add = "k"
            case "z": add = "s"
            case "x": add = "ks"
            case "h", "y", "w": add = i == 0 ? String(ch) : ""
            default: add = String(ch)
            }
            if !add.isEmpty, out.last.map({ String($0) }) != add { out += add }
            i += 1
        }
        return out
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }; if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
            prev = cur
        }
        return prev[y.count]
    }
}
