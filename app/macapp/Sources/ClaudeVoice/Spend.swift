// Spend — what Jarvis's model calls cost today (Claude per turn, Jev per request), so token savings
// are measured, not assumed. Shown in the Command Center; reset daily.

import Foundation

enum Spend {
    private static let d = UserDefaults.standard
    private static func key(_ k: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return "spend.\(f.string(from: Date())).\(k)"
    }
    static func add(claude usd: Double) { d.set(d.double(forKey: key("claude")) + usd, forKey: key("claude")); bump("claudeTurns") }
    static func add(jev usd: Double) { d.set(d.double(forKey: key("jev")) + usd, forKey: key("jev")); bump("jevCalls") }
    /// A request answered without Claude (fast actions, Jev web lane, shortcuts, instant answers).
    static func skippedClaude() { bump("skipped") }
    private static func bump(_ k: String) { d.set(d.integer(forKey: key(k)) + 1, forKey: key(k)) }

    static var today: (claude: Double, claudeTurns: Int, jev: Double, jevCalls: Int, skipped: Int) {
        (d.double(forKey: key("claude")), d.integer(forKey: key("claudeTurns")),
         d.double(forKey: key("jev")), d.integer(forKey: key("jevCalls")), d.integer(forKey: key("skipped")))
    }
}
