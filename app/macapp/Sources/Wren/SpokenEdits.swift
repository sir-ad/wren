// SpokenEdits — dictation that follows what you meant, not only what you said.
// People edit while they talk: they take things back ("scratch that"), fix themselves ("meet at 3, no wait, 4"),
// spell a name Whisper got wrong ("Alex, spelled A-L-E-X"), say "I said Freya" when it heard "Freja", or ask
// for a mark ("question mark", "new bullet"). The text is typed once, at release, so all of that can be settled
// in the transcript before anything reaches the page: no typing and backspacing.
//
// Deterministic and instant. It acts only on clear signals (a command that is a whole sentence, or a strong
// marker like "no wait"); anything ambiguous ("I mean", "actually") is left for the polish step, which now knows
// about self-corrections too. Fixes that are about hearing (a name heard wrong) are remembered, so the next
// dictation gets that word right from Whisper itself.

import Foundation

enum SpokenEdits {
    enum Key: String { case enter, tab }

    struct Result {
        var text = ""
        var notes: [String] = []                          // what was understood, for the log
        var keys: [Key] = []                              // "press enter" at the very end: pressed after typing
        var learned: [(wrong: String, right: String)] = []
    }

    // MARK: Small helpers

    static func key(_ t: String) -> String { t.lowercased().filter { $0.isLetter || $0.isNumber } }
    private static func words(_ s: String) -> [String] { s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init) }
    private static func keys(_ s: String) -> [String] { words(s).map(key).filter { !$0.isEmpty } }
    private static func endsStop(_ t: String) -> Bool { t.last.map { ".!?".contains($0) } ?? false }
    private static func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    private static func lower(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }
    private static func isAllCaps(_ s: String) -> Bool { s.count > 1 && s.filter(\.isLetter).allSatisfy(\.isUppercase) }
    private static func stripEnds(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!?\"'")) }
    /// A word left dangling by a cut: drop the comma or dash it ended on.
    private static func unhang(_ t: String) -> String { t.trimmingCharacters(in: CharacterSet(charactersIn: ",;:-–—")) }

    /// Capture groups of the first match ("" for a group that didn't take part), or nil.
    private static func rx(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    private static func sub(_ s: String, _ pattern: String, _ with: (String, [String]) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        var out = "", last = s.startIndex
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let whole = Range(m.range, in: s) else { continue }
            out += s[last..<whole.lowerBound]
            let groups = (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
            out += with(groups[0], groups)
            last = whole.upperBound
        }
        return out + s[last...]
    }

    /// 0…1, how alike two spellings are (edit distance on letters, a small bonus for the same first letter).
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(key(a)), y = Array(key(b))
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
            prev = cur
        }
        let base = 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
        return min(1, base + (x[0] == y[0] ? 0.1 : 0))
    }

    private static func splitSentences(_ s: String) -> [String] {
        let abbreviations: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "vs", "eg", "ie"]
        var out: [String] = [], cur = ""
        let chars = Array(s)
        for (i, ch) in chars.enumerated() {
            cur.append(ch)
            guard ".!?".contains(ch), i + 1 == chars.count || chars[i + 1] == " " || chars[i + 1] == "\n" else { continue }
            if ch == ".", let w = words(cur).last, abbreviations.contains(key(w)) { continue }
            let t = cur.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { out.append(t) }
            cur = ""
        }
        let tail = cur.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { out.append(tail) }
        return out
    }

    // MARK: Commands that are a whole sentence

    private static let eraseSentence: Set<String> = ["scratch that", "delete that", "undo that", "strike that", "forget that", "cancel that",
        "remove that", "take that back", "never mind", "nevermind", "scratch that sentence", "delete that sentence",
        "scratch the last sentence", "delete the last sentence", "remove the last sentence"]
    private static let clearAll: Set<String> = ["start over", "start again", "clear everything", "clear all", "delete everything",
        "erase everything", "scratch everything", "scratch all of that", "delete all of that"]
    private static let enterKeys: Set<String> = ["press enter", "press return", "hit enter", "hit return"]
    private static let tabKeys: Set<String> = ["press tab", "hit tab"]
    private static let numberWords = ["a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10]
    /// Said right after something you want to change: "no wait", "wait no", "or rather, …". `comma`: only counts
    /// right after a comma ("…Ryan, make that Freya"), never in prose ("can you make that bigger").
    private static let markers: [(keys: [String], comma: Bool)] = [
        (["sorry", "i", "meant"], false), (["sorry", "i", "mean"], false),
        (["actually", "make", "that"], false), (["actually", "make", "it"], false), (["make", "it"], true),
        (["no", "wait"], false), (["wait", "no"], false), (["no", "sorry"], false), (["no", "actually"], false),
        (["actually", "no"], true), (["or", "rather"], true), (["make", "that"], true), (["no", "no"], false)]

    private static func isBareMarker(_ cmd: [String]) -> Bool { markers.contains { $0.keys == cmd } }

    // MARK: Apply

    static func apply(_ input: String, fixes: [String: String] = [:], vocab: [String] = []) -> Result {
        var r = Result()
        var out: [String] = []
        var queue = splitSentences(input)
        var i = 0
        func note(_ s: String) { r.notes.append(s) }
        func restAreKeys(_ from: Int) -> Bool {
            queue[from...].allSatisfy { let c = keys($0).joined(separator: " "); return enterKeys.contains(c) || tabKeys.contains(c) }
        }

        // "…ship it, then press enter": the last sentence ends in the command.
        if let last = queue.last, let m = rx(#"(?i)^(.*\S)[,\s]+(?:and )?then (?:press|hit) (enter|return|tab)[.!?]*$"#, last) {
            queue[queue.count - 1] = unhang(m[1]) + "."
            queue.append("press " + m[2])
        }
        while i < queue.count {
            var s = queue[i]; i += 1
            var cmd = keys(s)
            while cmd.count > 1, ["please", "ok", "okay", "so", "hey", "and"].contains(cmd[0]) { cmd.removeFirst() }
            let c = cmd.joined(separator: " ")

            // — erase. "scratch that" takes back the last thing said: Whisper often joins what you said with commas, so
            // that is the last clause when what's left still stands on its own; "that sentence" is the whole sentence.
            if eraseSentence.contains(c) {
                if let last = out.popLast() {
                    let whole = c.contains("sentence")
                    let (kept, gone) = whole ? ("", last) : trimLastClause(last)
                    if !kept.isEmpty { out.append(kept) }
                    note("erased: \"\(gone)\"")
                }
                continue
            }
            if clearAll.contains(c) {
                if !out.isEmpty { note("cleared everything said so far") }
                out = []; continue
            }
            if let m = rx(#"^(?:delete|remove|erase|scratch) (?:the )?last (?:(\w+) )?(word|words|sentence|sentences)$"#, c) {
                let n = Int(m[1]) ?? numberWords[m[1]] ?? 1
                if m[2].hasPrefix("sentence") { for _ in 0..<n where !out.isEmpty { out.removeLast() } }
                else { dropWords(n, &out) }
                note("deleted the last \(n) \(m[2])"); continue
            }
            // — keys, only at the very end (the text is pasted first, then the key is pressed)
            if enterKeys.contains(c) || tabKeys.contains(c), restAreKeys(i - 1) {
                r.keys.append(enterKeys.contains(c) ? .enter : .tab); note("will press \(enterKeys.contains(c) ? "Return" : "Tab")"); continue
            }
            // — "change X to Y" / "replace X with Y", only when X is really there
            if let m = rx(#"(?i)^(?:please )?(?:replace|change|correct) (.+?) (?:with|to|into) (.+?)[.!?]*$"#, s) {
                let x = stripEnds(m[1]), y = stripEnds(m[2])
                if words(x).count <= 4, words(y).count <= 5, let was = replaceLast(&out, find: x, with: y) {
                    note("changed \"\(was)\" to \"\(y)\"")
                    learn(&r, wrong: was, right: y, min: 0.5)
                    continue
                }
            }
            // — "I said Freya, not Freja" / "no, I said Freya"
            if let m = rx(#"(?i)^(?:(?:no|sorry),? )*i (?:said|meant|mean) (.+?),? not (.+?)[.!?]*$"#, s),
               let was = replaceLast(&out, find: stripEnds(m[2]), with: stripEnds(m[1])) {
                note("changed \"\(was)\" to \"\(stripEnds(m[1]))\"")
                learn(&r, wrong: was, right: stripEnds(m[1]), min: 0.5)
                continue
            }
            if let m = rx(#"(?i)^(?:(?:no|sorry),? )*i (said|meant|mean) (.+?)[.!?]*$"#, s), words(m[2]).count <= 3,
               let (was, now) = fuzzyReplace(&out, with: stripEnds(m[2]), threshold: m[1].lowercased() == "said" ? 0.45 : 0.6) {
                note("heard \"\(was)\", you said \"\(now)\"")
                learn(&r, wrong: was, right: now, min: 0.45)
                continue
            }
            // — a strong marker standing alone: it corrects what came before it with the sentence after it
            if isBareMarker(cmd) {
                if i < queue.count, let prev = out.popLast() {
                    let next = queue[i]; i += 1
                    var x = words(prev)
                    if let l = x.last { x[x.count - 1] = l.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,;:")) }
                    let y = words(next)
                    let (fixed, was) = correct(x: x, y: y, vocab: vocab)
                    out.append(fixed.joined(separator: " "))
                    note("corrected \"\(was)\" to \"\(y.map { $0 }.joined(separator: " "))\"")
                } // a "no wait" with nothing to correct, or nothing after it, is just hesitation
                continue
            }

            // — "…, scratch that": takes back what came before it in this sentence (or the last sentence)
            if let m = rx(#"(?i)^(.*?)(?:^|[\s,;:.]+)(?:scratch that|strike that)\b[,.!?]*\s*(.*)$"#, s) {
                var before = unhang(m[1]).trimmingCharacters(in: .whitespaces)
                if !keys(before).isEmpty {
                    let (kept, gone) = trimLastClause(before)
                    note("took back: \"\(gone)\"")
                    before = kept
                    if !kept.isEmpty { out.append(kept.hasSuffix(".") || kept.hasSuffix("?") || kept.hasSuffix("!") ? kept : kept + ".") }
                } else if let last = out.popLast() {
                    let (kept, gone) = trimLastClause(last)
                    if !kept.isEmpty { out.append(kept) }
                    note("erased: \"\(gone)\"")
                }
                let after = m[2].trimmingCharacters(in: .whitespaces)
                if !after.isEmpty { s = cap(after) } else { continue }
            }

            // — spelled out: "Aalex, spelled A-L-E-X"
            if let done = spelled(s, out: &out, vocab: vocab, r: &r) {
                if done.isEmpty { continue }
                s = done
            }

            // — corrections inside the sentence: "meet at 3, no wait, 4"
            var guardCount = 0
            while guardCount < 5, let (start, len) = findMarker(words(s)) {
                guardCount += 1
                var toks = words(s)
                let rest = Array(toks[(start + len)...])
                // the corrected part: up to and including the first word that ends in , ; . ! ?
                var yEnd = 0
                while yEnd < rest.count, yEnd < 12 {
                    yEnd += 1
                    if let l = rest[yEnd - 1].last, ",;.!?".contains(l) { break }
                }
                let y = Array(rest[0..<yEnd]), tail = Array(rest[yEnd...])
                var x = Array(toks[0..<start])
                if x.isEmpty, let prev = out.popLast() { x = words(prev); if let l = x.last { x[x.count - 1] = l.trimmingCharacters(in: CharacterSet(charactersIn: ".!?")) } }
                if let l = x.last { let u = unhang(l); if u.isEmpty { x.removeLast() } else { x[x.count - 1] = u } }
                if y.isEmpty { toks = x + tail; s = toks.joined(separator: " "); continue }    // marker at the end: hesitation
                let (fixed, was) = correct(x: x, y: y, vocab: vocab)
                if words(was).count == 1, y.count == 1 { learn(&r, wrong: was, right: stripEnds(y[0]), min: 0.6) }
                note("corrected \"\(was)\" to \"\(y.joined(separator: " "))\"")
                s = (fixed + tail).joined(separator: " ")
            }

            // — letters said one by one, with no lead-in ("A P I"): an acronym
            s = sub(s, #"\b[A-Z](?:[- ][A-Z]){2,}\b"#) { m, _ in m.filter { $0.isLetter } }
            if !s.isEmpty { out.append(s) }
        }

        var text = out.joined(separator: " ")
        text = speakPunctuation(text, &r)
        for (wrong, right) in fixes {
            let re = "(?i)\\b" + NSRegularExpression.escapedPattern(for: wrong) + "\\b"
            text = text.replacingOccurrences(of: re, with: right, options: .regularExpression)
        }
        r.text = text
        return r
    }

    // MARK: Pieces

    private static func learn(_ r: inout Result, wrong: String, right: String, min: Double) {
        let w = stripEnds(wrong), g = stripEnds(right)
        guard w.count >= 3, g.count >= 3, !w.contains(" "), !g.contains(" "), key(w) != key(g), similarity(w, g) >= min else { return }
        let calendar: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
                                     "april", "june", "july", "august", "september", "october", "november", "december"]
        guard !calendar.contains(key(w)), !calendar.contains(key(g)), w.rangeOfCharacter(from: .decimalDigits) == nil else { return }
        if !r.learned.contains(where: { $0.wrong.lowercased() == w.lowercased() }) { r.learned.append((w, g)) }
    }

    /// Without the last clause, if what's left is a thought of its own (4+ words); else nothing is kept.
    private static func trimLastClause(_ sentence: String) -> (kept: String, gone: String) {
        let t = words(sentence)
        guard t.count > 1, let c = t.indices.dropLast().last(where: { t[$0].last.map { ",;".contains($0) } ?? false }), c + 1 >= 4 else { return ("", sentence) }
        let stop = t.last?.last.flatMap { ".!?".contains($0) ? String($0) : nil } ?? "."
        var kept = Array(t[0...c]); kept[c] = unhang(kept[c]) + stop
        return (kept.joined(separator: " "), t[(c + 1)...].joined(separator: " "))
    }

    private static func dropWords(_ n: Int, _ out: inout [String]) {
        var left = n
        while left > 0, var s = out.popLast() {
            var t = words(s)
            let stop = t.last.flatMap { $0.last }.flatMap { ".!?".contains($0) ? String($0) : nil } ?? ""
            while left > 0, !t.isEmpty { t.removeLast(); left -= 1 }
            if t.isEmpty { continue }
            t[t.count - 1] = unhang(t[t.count - 1]) + (endsStop(t[t.count - 1]) ? "" : stop)
            s = t.joined(separator: " ")
            out.append(s)
        }
    }

    /// Finds the last whole-word, case-insensitive `find` in what's been said and swaps in `y`. Returns what was there.
    private static func replaceLast(_ out: inout [String], find: String, with y: String) -> String? {
        guard !find.isEmpty else { return nil }
        for idx in stride(from: out.count - 1, through: 0, by: -1) {
            let s = out[idx]
            var upTo = s.endIndex
            while let rng = s.range(of: find, options: [.caseInsensitive, .backwards], range: s.startIndex..<upTo) {
                let before = rng.lowerBound > s.startIndex ? s[s.index(before: rng.lowerBound)] : " "
                let after = rng.upperBound < s.endIndex ? s[rng.upperBound] : " "
                if !(before.isLetter || before.isNumber), !(after.isLetter || after.isNumber) {
                    let found = String(s[rng])
                    var rep = y
                    if rng.lowerBound == s.startIndex, found.first?.isUppercase == true { rep = cap(rep) }
                    var ns = s; ns.replaceSubrange(rng, with: rep)
                    out[idx] = ns
                    return found
                }
                if rng.lowerBound == s.startIndex { break }
                upTo = rng.lowerBound
            }
        }
        return nil
    }

    /// "I said Freya" with no "not …": the stretch of the last two sentences that sounds most like it is what was
    /// misheard. Nothing close enough → nil (the polish step gets a go).
    private static func fuzzyReplace(_ out: inout [String], with y: String, threshold: Double) -> (String, String)? {
        let n = words(y).count
        guard n > 0, key(y).count >= 3 else { return nil }
        var best: (score: Double, idx: Int, start: Int)?
        for idx in stride(from: out.count - 1, through: max(0, out.count - 2), by: -1) {
            let t = words(out[idx])
            guard t.count >= n else { continue }
            for st in 0...(t.count - n) {
                let w = t[st..<(st + n)].map(stripEnds).joined(separator: " ")
                guard key(w) != key(y) else { return nil }          // already right
                let sc = similarity(w, y)
                if sc >= threshold, sc >= (best?.score ?? 0) { best = (sc, idx, st) }
            }
        }
        guard let b = best else { return nil }
        var t = words(out[b.idx])
        let slice = t[b.start..<(b.start + n)]
        let was = slice.map(stripEnds).joined(separator: " ")
        let stop = slice.last.flatMap { w in w.last.flatMap { ",.;:!?".contains($0) ? String($0) : nil } } ?? ""
        var now = words(y)
        if b.start == 0 || endsStop(t[b.start - 1]) { now[0] = cap(now[0]) }
        now[now.count - 1] += stop
        t.replaceSubrange(b.start..<(b.start + n), with: now)
        out[b.idx] = t.joined(separator: " ")
        return (was, stripEnds(y))
    }

    /// The 1–2 words among the last 8 that sound most like `target` (≥ 0.4), the latest on a tie.
    private static func bestWindow(_ t: [String], like target: String) -> Range<Int>? {
        var best: (Double, Range<Int>)?
        for n in 1...2 {
            guard t.count >= n else { continue }
            for st in max(0, t.count - 8 - n + 1)...(t.count - n) {
                let w = t[st..<(st + n)].map(stripEnds).joined(separator: " ")
                guard key(w).count >= 3, key(w) != key(target) else { continue }
                let sc = similarity(w, target) - (n == 2 ? 0.05 : 0)
                if sc >= 0.4, sc >= (best?.0 ?? 0) { best = (sc, st..<(st + n)) }
            }
        }
        return best?.1
    }

    private static func findMarker(_ toks: [String]) -> (Int, Int)? {
        let ks = toks.map(key)
        for idx in 0..<toks.count {
            for m in markers where idx + m.keys.count <= toks.count && Array(ks[idx..<(idx + m.keys.count)]) == m.keys {
                if m.comma {
                    guard idx > 0, let l = toks[idx - 1].last, ",;-–—".contains(l) else { continue }
                }
                return (idx, m.keys.count)
            }
        }
        return nil
    }

    /// Swap the part of `x` the correction `y` is about for `y`. Which part: where `y` repeats a word from the end
    /// of `x` ("to the mall" → "to the park"); a whole name for a name; one number for a number; else as many
    /// words as `y` has. Never reaches back past a comma. Returns the new words and what was replaced.
    private static func correct(x: [String], y: [String], vocab: [String]) -> ([String], String) {
        guard !x.isEmpty else { return (y, "") }
        var clauseStart = 0
        for (idx, t) in x.enumerated() where idx < x.count - 1 { if let c = t.last, ",;:.!?".contains(c) { clauseStart = idx + 1 } }
        func startsSentence(_ idx: Int) -> Bool { idx == 0 || endsStop(x[idx - 1]) }
        let yk = y.map(key)
        var range = max(clauseStart, x.count - y.count)..<x.count

        func isNumeric(_ t: String) -> Bool {
            let k = key(t)
            return k.contains(where: \.isNumber) || ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"].contains(k)
        }
        if y.count == 1, isNumeric(y[0]), let n = (clauseStart..<x.count).last(where: { isNumeric(x[$0]) }), x.count - n <= 3 {
            range = n..<(n + 1)
        } else if y.count <= 3, y.allSatisfy({ $0.first?.isUppercase == true }), x.count > clauseStart,
                  x[x.count - 1].first?.isUppercase == true, !startsSentence(x.count - 1) {
            var s = x.count - 1
            while s - 1 >= clauseStart, x[s - 1].first?.isUppercase == true, !startsSentence(s - 1), !endsStop(x[s - 1]) { s -= 1 }
            range = s..<x.count
        } else if y.count >= 2, let first = yk.first, !first.isEmpty {
            var best: Int?
            for p in max(clauseStart, x.count - (y.count + 2))..<x.count where key(x[p]) == first {
                let rem = x.count - p
                if best == nil || abs(rem - y.count) < abs(best! - y.count) { best = rem }
            }
            if let b = best { range = (x.count - b)..<x.count }
        }
        var ny = y
        if let f = ny.first, f.first?.isUppercase == true, !isAllCaps(f), !vocab.contains(where: { key($0) == key(f) }),
           let was = x[range.lowerBound].first, was.isLowercase, !startsSentence(range.lowerBound), f.count > 1, !f.hasPrefix("I'") , key(f) != "i" {
            ny[0] = lower(f)
        }
        if startsSentence(range.lowerBound), let f = ny.first { ny[0] = cap(f) }
        // Y ended the sentence ("…4."), but something of X still follows it ("3 pm"): the full stop goes to the end.
        var stop = ""
        if range.upperBound < x.count, let l = ny.last?.last, ".!?".contains(l) {
            stop = String(l); ny[ny.count - 1].removeLast()
        }
        var fixed = x
        let was = x[range].map(stripEnds).joined(separator: " ")
        fixed.replaceSubrange(range, with: ny)
        if !stop.isEmpty { fixed[fixed.count - 1] += stop }
        return (fixed, was)
    }

    /// "Aalex, spelled A-L-E-X." → "Alex." (or the last word before it, when it starts the sentence).
    /// nil: no lead-in; "": handled, nothing left to add.
    private static func spelled(_ s: String, out: inout [String], vocab: [String], r: inout Result) -> String? {
        let toks = words(s)
        guard let lead = toks.firstIndex(where: { ["spelled", "spelt", "spelling"].contains(key($0)) }) else { return nil }
        func letterToken(_ t: String) -> String? {
            let core = t.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?"))
            let parts = core.split(whereSeparator: { $0 == "-" || $0 == "." }).map(String.init)
            guard !parts.isEmpty, parts.allSatisfy({ $0.count == 1 && $0.first!.isLetter }) else { return nil }
            if parts.count == 1 { return core.first!.isUppercase ? core : nil }     // a lone "a" is an article
            return parts.joined()
        }
        var j = lead + 1, letters = ""
        while j < toks.count, let l = letterToken(toks[j]) { letters += l; j += 1 }
        guard letters.count >= 2 else { return nil }
        let endStop = (j > lead + 1 && j == toks.count) ? toks[j - 1].last.flatMap { ".!?".contains($0) ? String($0) : nil } ?? "" : ""
        let word: String
        if let v = vocab.first(where: { key($0) == key(letters) }) { word = v }
        else if letters.count <= 3 { word = letters.uppercased() }
        else { word = cap(letters.lowercased()) }
        var before = Array(toks[0..<lead])
        while let l = before.last, ["thats", "its", "is", "it", "that", "how", "as"].contains(key(l)) { before.removeLast() }
        let rest = Array(toks[j...])
        var wrong = "", inPrevious = false
        /// The words that sound most like the spelling, among the last few: "ping out Lex about the release,
        /// that's spelled A-L-E-X" is about "Lex", not "release".
        func swap(_ t: inout [String]) -> Bool {
            var range = (t.count - 1)..<t.count
            if let b = bestWindow(t, like: word) { range = b }
            wrong = t[range].map(stripEnds).joined(separator: " ")
            let trailing = t[range].last?.last.flatMap { ",.;:!?".contains($0) ? String($0) : nil } ?? ""
            t.replaceSubrange(range, with: [word + trailing])
            return true
        }
        if !before.isEmpty { _ = swap(&before) }
        else if var t = out.popLast().map(words), !t.isEmpty { _ = swap(&t); out.append(t.joined(separator: " ")); inPrevious = true }
        else { before = [word] }
        if !wrong.isEmpty { r.notes.append("spelled: \"\(wrong)\" is \"\(word)\"") }
        learn(&r, wrong: wrong, right: word, min: 0.4)
        if inPrevious { return rest.joined(separator: " ") }          // the fix went into the sentence before; "" = nothing left
        if rest.isEmpty, let l = before.last { before[before.count - 1] = unhang(l) }       // "…Alex," + spelling → "…Alex."
        return (before + rest).joined(separator: " ") + (rest.isEmpty ? endStop : "")
    }

    // MARK: Spoken marks

    private static func speakPunctuation(_ s: String, _ r: inout Result) -> String {
        var t = s
        let before = t
        func stops(_ pattern: String, _ mark: String) {
            t = sub(t, pattern) { _, _ in mark }
        }
        stops(#"(?i)\s*,?\s*\bquestion mark\b[.,?!]?"#, "?")
        stops(#"(?i)\s*,?\s*\bexclamation (?:mark|point)\b[.,?!]?"#, "!")
        stops(#"(?i)\s*,?\s*\bfull stop\b[.,]?"#, ".")
        stops(#"(?i)\s*\bopen (?:bracket|parenthesis|parentheses|paren)\b[,.]?\s*"#, " (")
        stops(#"(?i)\s*,?\s*\bclose (?:bracket|parenthesis|parentheses|paren)\b[,.]?"#, ")")
        stops(#"(?i)\s*\bopen quote\b[,.]?\s*"#, " \"")
        stops(#"(?i)\s*,?\s*\b(?:close quote|end quote|unquote)\b[,.]?"#, "\"")
        t = sub(t, #"(?i),?\s*\b(?:bullet point|next bullet|new bullet)\b[,.:]?\s*(\p{L})?"#) { _, g in "\n- " + (g.count > 1 ? g[1].uppercased() : "") }
        t = sub(t, #"(?i)\ball caps (\S+)"#) { _, g in stripEnds(g[1]).uppercased() + (g[1].last.flatMap { ",.;:!?".contains($0) ? String($0) : nil } ?? "") }
        t = t.replacingOccurrences(of: #"\( +"#, with: "(", options: .regularExpression)
        // a mark you asked for starts a new sentence: capitalise what follows it
        t = sub(t, #"([.?!]) (\p{Ll})"#) { _, g in g[1] + " " + g[2].uppercased() }
        // Whisper hears "question mark" and puts a "?" on the end of the whole thing: that one is not a question.
        if t != before, !before.lowercased().contains("question mark?"), t.hasSuffix("?") {
            let lastSentence = t.components(separatedBy: CharacterSet(charactersIn: ".!?")).dropLast().last ?? ""
            let first = key(words(lastSentence).first ?? "")
            let asks: Set<String> = ["is", "are", "do", "does", "did", "can", "could", "would", "will", "should", "what", "why", "how", "when", "where", "who", "which", "was", "were", "have", "has"]
            if !asks.contains(first) { t.removeLast(); t += "." }
        }
        if t != before { r.notes.append("spoken marks applied") }
        return t.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - What you've taught it

/// Words Whisper heard wrong that you put right out loud ("Alex, spelled A-L-E-X", "I said Freya, not Freja").
/// Applied to every later dictation, and the right spelling joins the vocabulary Whisper is primed with.
enum DictationFixes {
    static let file = NSString(string: "~/.wren/dictation-fixes.json").expandingTildeInPath

    static func load() -> [String: String] {
        guard let d = FileManager.default.contents(atPath: file),
              let m = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return [:] }
        return m
    }

    private static let writeLock = NSLock()

    static func learn(_ pairs: [(wrong: String, right: String)]) {
        guard !pairs.isEmpty, !Privacy.isOff else { return }
        writeLock.lock()
        defer { writeLock.unlock() }
        var m = load()
        for p in pairs where m.count < 200 { m[p.wrong.lowercased()] = p.right }
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: file), options: .atomic)
        }
        // Whisper hears the right spelling next time, so the fix is rarely needed.
        Vocabulary.ensureFile()
        let current = (try? String(contentsOfFile: Vocabulary.file, encoding: .utf8)) ?? ""
        let have = Set(current.lowercased().split(separator: "\n").map(String.init))
        var additions: [String] = []
        for p in pairs where p.right.contains(where: \.isUppercase) && !have.contains(p.right.lowercased()) {
            additions.append(p.right)
        }
        if !additions.isEmpty {
            let sep = current.isEmpty || current.hasSuffix("\n") ? "" : "\n"
            let updated = current + sep + additions.joined(separator: "\n") + "\n"
            try? updated.write(toFile: Vocabulary.file, atomically: true, encoding: .utf8)
        }
    }
}
