// DictationContext: the text before the caret in the field you are dictating into, so the first phrase continues
// it (capital after a full stop, lowercase after a comma, a space after a word) and the refiner sees what you were
// writing. Read through Accessibility (already granted), last 300 characters, held in memory for one dictation,
// never written to the log. Secure (password) fields, password managers and system settings are never read.
// Setting: dictation.readField (on by default; turning it on needs you: it widens what Wren reads).

import AppKit
import ApplicationServices
import Carbon

enum DictationContext {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "dictation.readField") as? Bool ?? true }

    /// Off the main thread: AX calls to a slow app can take their full timeout.
    static func readBefore(app: NSRunningApplication?, completion: @escaping (String?) -> Void) {
        guard enabled, !IsSecureEventInputEnabled(), let app, app.bundleIdentifier != Bundle.main.bundleIdentifier else { completion(nil); return }
        if let b = app.bundleIdentifier, ContextReader.sensitive.contains(where: { b.hasPrefix($0) }) { completion(nil); return }
        DispatchQueue.global(qos: .userInitiated).async { completion(read(pid: app.processIdentifier)) }
    }

    private static func read(pid: pid_t) -> String? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        guard let el: AXUIElement = ContextReader.copy(axApp, kAXFocusedUIElementAttribute) else { return nil }
        let subrole: String? = ContextReader.copy(el, kAXSubroleAttribute)
        let role: String? = ContextReader.copy(el, kAXRoleAttribute)
        if subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField" { return nil }
        guard let value: String = ContextReader.copy(el, kAXValueAttribute), !value.isEmpty else { return nil }
        var caret = (value as NSString).length
        var rv: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rv) == .success, let rv,
           CFGetTypeID(rv) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(rv as! AXValue, .cfRange, &r) { caret = min(max(0, r.location), caret) }
        }
        let ns = value as NSString
        let before = ns.substring(with: NSRange(location: max(0, caret - 300), length: min(300, caret)))
        return before.isEmpty ? nil : before
    }

    /// Words that start a continuation of a sentence ("and", "but", "so"…). Only these are ever lowercased:
    /// a capitalised name or product must never be.
    static let continuers: Set<String> = ["a", "an", "and", "but", "or", "so", "the", "to", "of", "in", "on", "for", "with", "that",
        "which", "who", "because", "if", "is", "are", "was", "were", "it", "we", "they", "you", "my", "your", "this", "these", "those",
        "then", "also", "as", "at", "by", "from", "not", "can", "will", "would", "should", "could", "just", "maybe", "when", "while",
        "what", "how", "why", "where", "there", "he", "she", "its", "our", "their", "i'm", "i'll", "i've", "i'd", "yeah", "yes", "no"]

    /// Fit the start of the text to what is already in the field. Conservative: no field text, no change.
    static func fitStart(_ text: String, before: String?, capitalise: Bool = true) -> String {
        guard let before, !before.isEmpty, let first = text.first else { return text }
        let endsSpace = before.last?.isWhitespace ?? false
        let trimmed = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return text }
        let sentenceEnd = ".!?".contains(last) || before.hasSuffix("\n")
        var out = text
        let firstWord = String(text.prefix { !$0.isWhitespace && !",.!?;:".contains($0) }).lowercased()
        if sentenceEnd {
            if capitalise { out = first.uppercased() + text.dropFirst() }
        } else if first.isUppercase, continuers.contains(firstWord), firstWord != "i" {
            out = first.lowercased() + text.dropFirst()
        }
        // A space between what is there and what is typed, unless there already is one (or a line break).
        if !endsSpace, !before.hasSuffix("\n"), !"([{\"'“‘/-".contains(last) { out = " " + out }
        return out
    }
}
