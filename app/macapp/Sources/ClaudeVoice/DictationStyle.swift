// DictationStyle: how dictated text should read in the app you're typing into, and the custom dictionary's
// exact-replace pass. Rule-based and local (no model call, about a millisecond at key-up). The style also reaches
// the refine step as one instruction (DictationCleanup.polishPrompt), so a polish keeps the same register.
//
// The app → style map: built-in defaults below, plus ~/.jarvis/dictation-styles.json ({"<bundle id>": "casual"}).
// The file wins over the defaults and can add apps; a parent id ("com.jetbrains") covers its apps.
// Find an app's bundle id with: osascript -e 'id of app "Discord"'

import Foundation

enum DictationStyle: String {
    case casual, formal, prompt, plain, verbatim

    /// One line for the refine prompt. Empty for plain, so the prompt stays as it was.
    var instruction: String {
        switch self {
        case .casual: return "This goes into a casual chat: lowercase is fine where the speaker used it, no full stop at the very end, keep it short."
        case .formal: return "This goes into a work email or message: sentence case and full punctuation, no slang."
        case .prompt: return "This is a prompt to a coding assistant: clear imperative prose. Keep code identifiers, file names, paths and commands exactly as spoken."
        case .plain, .verbatim: return ""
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
        "com.tinyspeck.slackmacgap": .plain,      // mostly casual, sometimes formal: neutral (review L7)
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

    /// Writes the seed file once, so the user has something to edit. Atomic (L7).
    static func ensureFile() {
        guard !FileManager.default.fileExists(atPath: file) else { migrateSlack(); return }
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        let seed = Dictionary(uniqueKeysWithValues: builtin.map { ($0.key, $0.value.rawValue) })
        if let data = try? JSONSerialization.data(withJSONObject: seed, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: file), options: .atomic)
        }
    }

    /// v5 seeded Slack as formal; it is mostly casual. Only that untouched seed value is moved to plain, once.
    private static func migrateSlack() {
        guard !migrated else { return }
        migrated = true
        let id = "com.tinyspeck.slackmacgap"
        guard let d = FileManager.default.contents(atPath: file),
              var obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: String], obj[id] == "formal" else { return }
        obj[id] = "plain"
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: file), options: .atomic)
            jarvisLog("dictation: Slack style moved from formal to plain in dictation-styles.json")
        }
    }
    private static var migrated = false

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

    /// The mode in use: the `dictation.mode` setting if it names one, else the app's style.
    static func effective(for bundle: String?) -> DictationStyle {
        if let m = UserDefaults.standard.string(forKey: "dictation.mode"), m != "auto", let s = DictationStyle(rawValue: m) { return s }
        return style(for: bundle)
    }

    static func style(for bundle: String?) -> DictationStyle {
        guard let b = bundle, !b.isEmpty else { return .plain }
        let all = merged()
        if let s = all[b] { return s }
        // The longest parent id that matches wins ("com.jetbrains" covers "com.jetbrains.intellij").
        return all.filter { b.hasPrefix($0.key + ".") }.max { $0.key.count < $1.key.count }?.value ?? .plain
    }

    /// Dictionary terms for the exact-replace pass: vocabulary.txt plus names and terms imported from the
    /// knowledge files. Cached by file modification times (DictationDictionary).
    static func dictionaryTerms() -> [String] { DictationDictionary.shared.terms }

    /// Exact replace with the spelling from the dictionary, case-insensitive, whole words only.
    /// "acme" and "ACME" become "Acme"; "prd" inside "prdx" is left alone. One cached alternation regex.
    static func applyDictionary(_ text: String, terms: [String]) -> String {
        DictationDictionary.shared.apply(text, terms: terms)
    }

    /// Final pass before typing: dictionary spellings, then the app's register.
    static func finish(_ text: String, style: DictationStyle) -> String {
        let terms = dictionaryTerms()
        let spelled = DictationDictionary.shared.apply(text, terms: terms)
        return shape(spelled, style: style, terms: terms)
    }

    /// Register rules. Conservative on purpose: a wrong capital or a dropped word is worse than none.
    static func shape(_ text: String, style: DictationStyle, terms: [String]) -> String {
        guard style != .plain, style != .verbatim else { return text }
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
        case .prompt, .plain, .verbatim:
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
