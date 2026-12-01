import Foundation

/// WorkProfile — the few facts about *your* work that some features need: your company or product name, your
/// Jira/Confluence site and project keys, and the hosts you trust for links. All of them are optional settings
/// (Settings → Intelligence → Your work, or `wren-config set work.company "…"`). With nothing set, Wren stays generic:
/// prompts say "the user's company", Jira shortcuts are off, and only well-known work hosts are trusted.
enum WorkProfile {
    private static var d: UserDefaults { .standard }

    private static func text(_ key: String) -> String {
        (d.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Acme", or "" when unset.
    static var company: String { text("work.company") }

    /// For prompts: the company name, or a neutral phrase when unset.
    static var companyOrGeneric: String { company.isEmpty ? "the user's company" : company }

    /// One line on what the company or product does ("HR and payroll software"), or "".
    static var about: String { text("work.about") }

    /// "Acme (HR and payroll software)", "Acme", or "the user's company".
    static var described: String { about.isEmpty ? companyOrGeneric : "\(companyOrGeneric) (\(about))" }

    /// The Atlassian site host, e.g. "yourteam.atlassian.net", without scheme or path. "" when unset.
    static var atlassianSite: String {
        var s = text("work.atlassianSite").lowercased()
        for p in ["https://", "http://"] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        s = String(s.split(separator: "/").first ?? "")
        // A host name only: letters, digits, dots and hyphens.
        guard s.range(of: #"^[a-z0-9.-]{3,253}$"#, options: .regularExpression) != nil, s.contains(".") else { return "" }
        return s
    }

    /// Your Jira project keys, upper-cased ("ENG, OPS" → ["ENG", "OPS"]).
    static var jiraProjects: Set<String> {
        Set(text("work.jiraProjects").uppercased()
            .split(whereSeparator: { ", ;".contains($0) })
            .map(String.init)
            .filter { $0.range(of: #"^[A-Z][A-Z0-9]{1,9}$"#, options: .regularExpression) != nil })
    }

    /// The browse URL for a Jira key, or nil when no site is set or the key isn't valid.
    static func jiraURL(_ key: String) -> String? {
        let site = atlassianSite
        guard !site.isEmpty, key.range(of: #"^[A-Z][A-Z0-9]{1,9}-\d{1,6}$"#, options: .regularExpression) != nil else { return nil }
        return "https://\(site)/browse/\(key)"
    }
}
