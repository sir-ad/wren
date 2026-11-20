// Nuggets — small things worth knowing, delivered on a budget.
//
// • World: neutral one-line news from `jarvis-news` (clustered across outlets, source + time,
//   refreshed every ~45 min in the background, niced, never during calls).
// • Wisdom: Stoics quoted verbatim with book/chapter, robust psychology findings with citations,
//   and Jarvis-original wordplay (labelled as such). Data: ~/.jarvis/wisdom.json.
// • Delivery: a morning digest card on the first unlock of the day; afterwards at most one nugget
//   every 90 min, only at a natural breakpoint (switching apps), and never in a call, a screen
//   share, while dictating or while you're writing. Every ambient surface also shares one budget:
//   at most one unprompted card per 25 focused minutes.

import AppKit

// MARK: - Shared ambient budget

/// One budget for everything Jarvis shows unprompted (hints, nuggets, writing pills).
enum AmbientBudget {
    private static var last = Date.distantPast
    static func allows(minutes: Double = 25) -> Bool { Date().timeIntervalSince(last) > minutes * 60 }
    static func spend() { last = Date() }
}

// MARK: - Data

struct NewsNugget: Equatable {
    var line: String
    var sources: [String]
    var url: String
    var time: Date

    var meta: String {
        let h = Int(Date().timeIntervalSince(time) / 3600)
        let age = h < 1 ? "just now" : "\(h)h ago"
        return sources.prefix(3).joined(separator: ", ") + (sources.count > 3 ? " +\(sources.count - 3)" : "") + " · " + age
    }
}

struct WisdomNugget: Equatable {
    enum Kind: String { case stoic, psych, wordplay }
    var kind: Kind
    var text: String
    var cite: String          // "Meditations IV.49 (tr. George Long)", "Gollwitzer & Sheeran, 2006", "Jarvis original"
    var title: String?        // psychology: the finding's name
    var use: String?          // psychology: how to apply it today

    var symbol: String {
        switch kind { case .stoic: return "building.columns"; case .psych: return "brain"; case .wordplay: return "face.smiling" }
    }
    var label: String {
        switch kind { case .stoic: return "Stoic"; case .psych: return title ?? "Psychology"; case .wordplay: return "Wordplay" }
    }
}

enum NuggetStore {
    static let newsPath = NSString(string: "~/.jarvis/state/news.json").expandingTildeInPath
    static let wisdomPath = NSString(string: "~/.jarvis/wisdom.json").expandingTildeInPath

    static func news() -> [NewsNugget] {
        guard let d = FileManager.default.contents(atPath: newsPath),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let items = j["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { i in
            guard let line = i["line"] as? String, let url = i["url"] as? String else { return nil }
            let t = (i["time"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
            guard Date().timeIntervalSince(t) < 30 * 3600 else { return nil }
            return NewsNugget(line: line, sources: i["sources"] as? [String] ?? [], url: url, time: t)
        }
    }

    static var newsAge: TimeInterval {
        let a = try? FileManager.default.attributesOfItem(atPath: newsPath)
        return Date().timeIntervalSince((a?[.modificationDate] as? Date) ?? .distantPast)
    }

    private static var cachedWisdom: [WisdomNugget]?
    static func wisdom() -> [WisdomNugget] {
        if let c = cachedWisdom { return c }
        guard let d = FileManager.default.contents(atPath: wisdomPath),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        var out: [WisdomNugget] = []
        for s in j["stoic"] as? [[String: Any]] ?? [] {
            guard let t = s["text"] as? String else { continue }
            let tr = (s["translator"] as? String).map { " (tr. \($0))" } ?? ""
            out.append(WisdomNugget(kind: .stoic, text: t, cite: "\(s["author"] as? String ?? ""), \(s["cite"] as? String ?? "")\(tr)"))
        }
        for p in j["psych"] as? [[String: Any]] ?? [] {
            guard let t = p["text"] as? String else { continue }
            out.append(WisdomNugget(kind: .psych, text: t, cite: p["cite"] as? String ?? "",
                                    title: p["name"] as? String, use: p["use"] as? String))
        }
        for w in j["wordplay"] as? [[String: Any]] ?? [] {
            guard let t = w["text"] as? String else { continue }
            out.append(WisdomNugget(kind: .wordplay, text: t, cite: "Jarvis original"))
        }
        cachedWisdom = out
        return out
    }

    /// The same nugget all day, a different kind each day (Stoic → psychology → wordplay).
    static func ofTheDay(offset: Int = 0) -> WisdomNugget? {
        let all = wisdom()
        guard !all.isEmpty else { return nil }
        let day = (Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0) + offset
        let kinds: [WisdomNugget.Kind] = [.stoic, .psych, .stoic, .wordplay]
        let pool = all.filter { $0.kind == kinds[day % kinds.count] }
        guard !pool.isEmpty else { return all[day % all.count] }
        return pool[(day / kinds.count) % pool.count]
    }

    /// Refresh the news in the background (niced). Skipped when fresh or when told not to.
    static func refreshNews(force: Bool = false, done: (() -> Void)? = nil) {
        guard force || newsAge > 45 * 60 else { done?(); return }
        let bin = NSString(string: "~/.local/bin/jarvis-news").expandingTildeInPath
        guard FileManager.default.isExecutableFile(atPath: bin) else { done?(); return }
        DispatchQueue.global(qos: .background).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
            p.arguments = ["-n", "15", bin, "fetch"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            // Bounded: the digest waits at most 90 s for fresh news.
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: killer)
            p.waitUntilExit()
            killer.cancel()
            jarvisLog("news: refreshed (\(p.terminationStatus))")
            done?()
        }
    }
}

// MARK: - Delivery

final class NuggetEngine {
    /// Idle, not in a call/share/dictation, not writing.
    var allowed: () -> Bool = { true }
    var inCall: () -> Bool = { false }
    var showHint: (NotchHint) -> Void = { _ in }
    var spawnCard: (_ title: String, _ widgets: [JarvisWidget]) -> Void = { _, _ in }

    private var refreshTimer: Timer?
    private var lastNugget = Date()            // nothing in the first 90 min after launch
    private var count = 0
    private var refreshingForDigest = false
    private let seenKey = "nuggets.seen"

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            if self?.inCall() == false { NuggetStore.refreshNews() }
        }
        let t = Timer(timeInterval: 45 * 60, repeats: true) { [weak self] _ in
            if self?.inCall() == false { NuggetStore.refreshNews() }
        }
        t.tolerance = 300
        RunLoop.main.add(t, forMode: .common)
        refreshTimer = t
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self?.breakpoint() }
        }
    }

    // Seen news (so the same story isn't offered twice).
    private var seen: [String] {
        get { UserDefaults.standard.stringArray(forKey: seenKey) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(200)), forKey: seenKey) }
    }

    /// App switch = a natural pause. Offer one nugget if the budgets allow.
    private func breakpoint() {
        guard Date().timeIntervalSince(lastNugget) > 90 * 60, AmbientBudget.allows(), allowed() else { return }
        let h = Calendar.current.component(.hour, from: Date())
        guard (8...21).contains(h) else { return }
        count += 1
        let wantWisdom = count % 3 == 0
        if !wantWisdom, let n = NuggetStore.news().first(where: { !seen.contains($0.url) }) {
            seen.append(n.url)
            deliver(NotchHint(key: "news:" + n.url, symbol: "globe.asia.australia.fill",
                              text: "\(n.line)  ·  \(n.sources.first ?? "")",
                              ask: Self.newsAsk(n)))
        } else if let w = NuggetStore.ofTheDay(offset: count) {
            deliver(NotchHint(key: "wisdom:" + w.text.prefix(24), symbol: w.symbol,
                              text: w.kind == .psych ? "\(w.label): \(w.use ?? w.text)" : w.text,
                              ask: Self.wisdomAsk(w)))
        }
    }

    private func deliver(_ h: NotchHint) {
        lastNugget = Date()
        AmbientBudget.spend()
        jarvisLog("nugget: \(h.key.prefix(60))")
        showHint(h)
    }

    static func newsAsk(_ n: NewsNugget) -> String {
        "Brief me on this world news story in two or three neutral sentences: what happened, why it matters, and what to watch. "
            + "Say which outlets you used. Story: \"\(n.line)\" (\(n.sources.joined(separator: ", ")); \(n.url))"
    }

    static func wisdomAsk(_ w: WisdomNugget) -> String {
        switch w.kind {
        case .stoic: return "Here's a Stoic line: \"\(w.text)\" (\(w.cite)). In two sentences, what does it mean and how could I use it at work today?"
        case .psych: return "Explain the \(w.label) finding (\(w.cite)) in two sentences and give one concrete way I can use it today."
        case .wordplay: return "That one's yours, Jarvis: \"\(w.text)\". Give me one more in the same spirit."
        }
    }

    // MARK: Morning digest

    /// The first unlock of the day (after 6 am): three world stories and one line of wisdom, as a card.
    func morningDigest() {
        let h = Calendar.current.component(.hour, from: Date())
        guard h >= 6, !inCall() else { return }
        // Stale news: fetch first and build the card when it lands (bounded), rather than show yesterday.
        if NuggetStore.newsAge > 3 * 3600, !refreshingForDigest {
            refreshingForDigest = true
            NuggetStore.refreshNews(force: true) { [weak self] in
                DispatchQueue.main.async { self?.morningDigest(); self?.refreshingForDigest = false }
            }
            return
        }
        var widgets: [JarvisWidget] = []
        let news = Array(NuggetStore.news().prefix(3))
        if !news.isEmpty {
            seen.append(contentsOf: news.map(\.url))
            widgets.append(JarvisWidget(type: "list", title: "The world this morning", items: news.map { n in
                WidgetItem(title: n.line, subtitle: n.meta, url: n.url, icon: "globe", ask: Self.newsAsk(n))
            }))
        }
        // Competitor moves and customer signals from the radar (newest two).
        let radar = RadarStore.shared.items.filter { $0.lane == "market" || $0.lane == "customers" }.prefix(2)
        if !radar.isEmpty {
            widgets.append(JarvisWidget(type: "list", title: "On your radar", items: radar.map { it in
                WidgetItem(title: it.title, subtitle: it.meta, url: it.url.isEmpty ? nil : it.url, icon: it.symbol, ask: it.deepDive)
            }))
        }
        if let w = NuggetStore.ofTheDay() {
            widgets.append(JarvisWidget(type: "quote", title: w.label,
                                        body: "\(w.text)\n— \(w.cite)" + (w.use.map { "\n\nToday: \($0)" } ?? "")))
        }
        guard !widgets.isEmpty else { return }
        AmbientBudget.spend()
        lastNugget = Date()
        spawnCard("Morning brief", widgets)
    }

    /// For the spoken morning briefing: the top story, said plainly.
    static func topStoryForSpeech() -> String? {
        guard NuggetStore.newsAge < 6 * 3600, let n = NuggetStore.news().first else { return nil }   // never yesterday's news as today's
        let src = n.sources.first ?? ""
        return "In the world: \(n.line.trimmingCharacters(in: CharacterSet(charactersIn: ". ")))\(src.isEmpty ? "" : ", per \(src)")."
    }
}
