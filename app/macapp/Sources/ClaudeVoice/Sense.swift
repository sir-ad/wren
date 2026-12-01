// Sense — notices what's on screen and offers help only when it's concrete.
// Reads just the frontmost window's TITLE (one Accessibility call) when you switch apps or
// every 20 s while idle. Never the window contents. A hint is a one-line strip in the notch
// for 7 s; one click asks Jarvis. Each hint at most once per 12 h, none in calls/shares.

import AppKit

struct NotchHint: Equatable {
    var key: String
    var symbol: String
    var text: String
    var ask: String
}

final class Sense {
    var show: (NotchHint) -> Void = { _ in }
    var allowed: () -> Bool = { true }
    private var timer: Timer?
    /// Persisted, so a relaunch doesn't re-offer the same hint.
    private var shown: [String: Date] {
        get { (UserDefaults.standard.dictionary(forKey: "sense.shown") as? [String: Date]) ?? [:] }
        set { UserDefaults.standard.set(newValue.filter { Date().timeIntervalSince($0.value) < 24 * 3600 }, forKey: "sense.shown") }
    }
    private var lastShown = Date.distantPast
    private var lastTitle = ""

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.check() }   // let the window settle
        }
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.check() }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func check() {
        guard allowed(), Date().timeIntervalSince(lastShown) > 240,
              let app = NSWorkspace.shared.frontmostApplication,
              let bundle = app.bundleIdentifier,
              !bundle.hasPrefix("dev.bernardo"), !bundle.contains("claude") else { return }
        DispatchQueue.global(qos: .utility).async {
            let title = ContextReader.focusedWindowTitle(pid: app.processIdentifier) ?? ""
            DispatchQueue.main.async {
                guard !title.isEmpty, title != self.lastTitle else { return }
                self.lastTitle = title
                guard let h = Self.detect(title: title, bundle: bundle, appName: app.localizedName ?? "")
                        ?? RadarStore.shared.contextHint(for: title),
                      Date().timeIntervalSince(self.shown[h.key] ?? .distantPast) > 12 * 3600 else { return }
                self.shown[h.key] = Date()
                self.lastShown = Date()
                jarvisLog("sense: \(h.key)")
                self.show(h)
            }
        }
    }

    /// Concrete matches only. Everything else stays quiet.
    static func detect(title: String, bundle: String, appName: String) -> NotchHint? {
        func first(_ pattern: String, in s: String) -> String? {
            guard let r = s.range(of: pattern, options: .regularExpression) else { return nil }
            return String(s[r])
        }
        // Jira ticket in any window title (browser or app).
        let projects: Set<String> = ["ABC", "XYZ"]
        if let key = first(#"\b[A-Z][A-Z0-9]{1,9}-\d{1,6}\b"#, in: title),
           title.localizedCaseInsensitiveContains("jira") || bundle.contains("atlassian")
            || projects.contains(String(key.split(separator: "-")[0])) {
            return NotchHint(key: "jira:\(key)", symbol: "checklist", text: "\(key) · status & blockers?",
                             ask: "What's the status of \(key), who owns it, what's blocking it, and is anything waiting on me? Keep it short.")
        }
        let clean = { (s: String) in s.trimmingCharacters(in: .whitespaces) }
        // Confluence page.
        if title.contains(" - Confluence") || title.contains(" – Confluence") {
            let page = clean(title.components(separatedBy: " - ").first ?? title)
            return NotchHint(key: "conf:\(page)", symbol: "doc.text", text: "Summarise “\(page.prefix(38))”?",
                             ask: "Summarise the Confluence page \"\(page)\" in three points, and tell me what matters for my priorities.")
        }
        // Google Docs / Sheets / Slides.
        for kind in ["Google Docs", "Google Sheets", "Google Slides"] where title.contains(" - \(kind)") {
            let doc = clean(title.components(separatedBy: " - \(kind)").first ?? title)
            return NotchHint(key: "gdoc:\(doc)", symbol: "doc.richtext", text: "Summarise “\(doc.prefix(38))”?",
                             ask: "Find the \(kind) file \"\(doc)\" and summarise it in three points.")
        }
        // Teams 1:1 chat ("Chat | Leo Kim | Microsoft Teams").
        if bundle.hasPrefix("com.microsoft.teams") {
            let parts = title.components(separatedBy: " | ").map(clean)
            if parts.count >= 3, parts[0] == "Chat", parts[1].split(separator: " ").count <= 4,
               parts[1].range(of: #"^[A-Z][a-z]+( [A-Z][a-z]+)+$"#, options: .regularExpression) != nil {
                let first = parts[1].split(separator: " ").first.map(String.init) ?? parts[1]
                return NotchHint(key: "teams:\(parts[1])", symbol: "person.2", text: "What's open with \(first)?",
                                 ask: "What's open between me and \(parts[1]): Jira items, mail threads, and anything I owe them?")
            }
        }
        // Outlook: a message window (title = subject).
        if bundle == "com.microsoft.Outlook" {
            let t = clean(title)
            let generic = ["Inbox", "Calendar", "Outlook", "Microsoft Outlook", "Sent Items", "Drafts", "People", "To Do",
                           "Reminder", "Search", "Archive", "Junk", "Deleted Items", "Settings", "Preferences"]
            // "3 Reminders" is Outlook's reminder popup, not a message.
            if !generic.contains(where: { t.hasPrefix($0) }), t.count > 6, !t.contains("•"),
               t.range(of: #"^\d+ Reminders?$"#, options: .regularExpression) == nil {
                let subject = t.replacingOccurrences(of: #"^(RE|Re|FW|Fw|Fwd): *"#, with: "", options: .regularExpression)
                return NotchHint(key: "mail:\(subject)", symbol: "envelope", text: "Reply ideas for “\(subject.prefix(32))”?",
                                 ask: "Find the email \"\(subject)\" in my mail, summarise it in two lines, and suggest a short reply.")
            }
        }
        return nil
    }
}
