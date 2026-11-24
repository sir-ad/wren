// DictationStyle: how dictated text should read in the app you're typing into, and the custom dictionary's
// exact-replace pass. Rule-based and local (no model call, about a millisecond at key-up). The style also reaches
// the refine step as one instruction (DictationCleanup.polishPrompt), so a polish keeps the same register.
//
// The app → style map: built-in defaults below, plus ~/.jarvis/dictation-styles.json ({"<bundle id>": "casual"}).
// The file wins over the defaults and can add apps; a parent id ("com.jetbrains") covers its apps.
// Find an app's bundle id with: osascript -e 'id of app "Discord"'

import Foundation

enum DictationStyle: String {
    case casual, formal, prompt, plain

    /// One line for the refine prompt. Empty for plain, so the prompt stays as it was.
    var instruction: String {
        switch self {
        case .casual: return "This goes into a casual chat: lowercase is fine where the speaker used it, no full stop at the very end, keep it short."
        case .formal: return "This goes into a work email or message: sentence case and full punctuation, no slang."
        case .prompt: return "This is a prompt to a coding assistant: clear imperative prose. Keep code identifiers, file names, paths and commands exactly as spoken."
        case .plain: return ""
        }
    }
}

enum DictationStyles {
    static let file = NSString(string: "~/.jarvis/dictation-styles.json").expandingTildeInPath

    /// Shipped defaults (bundle ids checked against the installed apps where possible; edit the file to change).
    static let builtin: [String: DictationStyle] = [
        "com.hnc.Discord": .casual,
        "net.whatsapp.WhatsApp": .casual,
        "com.apple.MobileSMS": .casual,
        "ru.keepcoder.Telegram": .casual,
        "com.tinyspeck.slackmacgap": .formal,
        "com.microsoft.teams2": .formal,
        "com.microsoft.Outlook": .formal,
        "com.apple.mail": .formal,
        "com.apple.Terminal": .prompt,
        "com.googlecode.iterm2": .prompt,
        "com.mitchellh.ghostty": .prompt,
        "com.todesktop.230313mzl4w4u92": .prompt,   // Cursor
        "com.microsoft.VSCode": .prompt,
        "com.anthropic.claudefordesktop": .prompt,
    ]

    /// Writes the seed file once, so the user has something to edit.
    static func ensureFile() {
        guard !FileManager.default.fileExists(atPath: file) else { return }
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        let seed = Dictionary(uniqueKeysWithValues: builtin.map { ($0.key, $0.value.rawValue) })
        if let data = try? JSONSerialization.data(withJSONObject: seed, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: file))
        }
    }

    /// Built-in defaults, then the user's file on top. Unknown style names are ignored.
    static func merged() -> [String: DictationStyle] {
        ensureFile()
        var out = builtin
        if let d = FileManager.default.contents(atPath: file),
           let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: String] {
            for (app, name) in obj { if let s = DictationStyle(rawValue: name) { out[app] = s } }
        }
        return out
    }

    static func style(for bundle: String?) -> DictationStyle {
        guard let b = bundle, !b.isEmpty else { return .plain }
        let all = merged()
        if let s = all[b] { return s }
        // The longest parent id that matches wins ("com.jetbrains" covers "com.jetbrains.intellij").
        return all.filter { b.hasPrefix($0.key + ".") }.max { $0.key.count < $1.key.count }?.value ?? .plain
    }

    /// Terms from ~/.jarvis/vocabulary.txt (the same file that primes Whisper), one per line.
    static func dictionaryTerms() -> [String] {
        guard let s = try? String(contentsOfFile: Vocabulary.file, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && $0.count >= 2 && $0.contains(where: \.isLetter) }
    }

    /// Exact replace with the spelling from the dictionary, case-insensitive, whole words only.
    /// "acme" and "ACME" become "Acme"; "prd" inside "prdx" is left alone.
    static func applyDictionary(_ text: String, terms: [String]) -> String {
        var s = text
        for t in terms {
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: t) + "(?![\\p{L}\\p{N}])"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s),
                                            withTemplate: NSRegularExpression.escapedTemplate(for: t))
        }
        return s
    }

    /// Final pass before typing: dictionary spellings, then the app's register.
    static func finish(_ text: String, style: DictationStyle) -> String {
        let terms = dictionaryTerms()
        return shape(applyDictionary(text, terms: terms), style: style, terms: terms)
    }

    /// Register rules. Conservative on purpose: a wrong capital or a dropped word is worse than none.
    static func shape(_ text: String, style: DictationStyle, terms: [String]) -> String {
        guard style != .plain else { return text }
        // Spoken filler at the start of a line ("Like, we should…", "You know, I think…").
        var s = text.replacingOccurrences(of: #"(?im)^(?:like|you know),\s+"#, with: "", options: .regularExpression)
        switch style {
        case .casual:
            let keep = Set(terms.map { $0.lowercased() })
            s = lowerLineStarts(s, keep: keep)
            if s.hasSuffix("."), !s.hasSuffix("..") { s.removeLast() }
        case .formal:
            s = s.replacingOccurrences(of: #"(?<![\w'’])i(?=['’](?:m|ll|d|ve)\b|[\s.,!?;:]|$)"#, with: "I",
                                       options: .regularExpression)
            if let last = s.last, last.isLetter || last.isNumber, s.split(separator: " ").count >= 4 { s += "." }
        case .prompt, .plain:
            break   // identifiers, paths and commands stay exactly as spoken
        }
        return s
    }

    /// Casual: a line starting with a capital goes lowercase, unless it is a dictionary term, "I", or an acronym.
    private static func lowerLineStarts(_ s: String, keep: Set<String>) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let word = String(line.prefix { $0 != " " })
            guard let first = word.first, first.isUppercase, !keep.contains(word.lowercased()) else { return String(line) }
            if word == "I" || (word.hasPrefix("I") && !(word.dropFirst().first?.isLetter ?? false)) { return String(line) }
            if word.dropFirst().contains(where: \.isUppercase) { return String(line) }   // Acme, JIRA
            return String(first).lowercased() + line.dropFirst()
        }.joined(separator: "\n")
    }
}
