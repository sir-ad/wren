// WebLane — "find the latest Node release", "YouTube pe lofi chalao", "Darwinbox ki pricing dekho":
// web tasks go straight from your voice to the Jev browser, without Claude driving it.
//
// Before: Claude → ToolSearch → Bash(jarvis-web) → Claude again: 13–16 s and a full model turn.
// Now: one Jev fan-out (~0.4 s, a fraction of a cent) decides it's a web task, which site, and whether
// you want to SEE it (open / play / go to) or just get an answer. The Jev browser does it in a few
// seconds; "show" tasks end there ("It's on screen."), "answer" tasks hand the page text to Claude for
// a one-line answer with no tools. Plain questions that name no site, anything multi-part, and
// anything about your own work data → Claude (its web search is more reliable than a headless engine).

import Foundation

enum WebLane {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "webLane") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "webLane") }
    }

    struct Plan { let goal: String; let start: String?; let show: Bool; let site: String }
    struct Link { let title: String; let url: String; let site: String; let snippet: String }
    struct Result { let ok: Bool; let status: String; let url: String; let title: String; let content: String; let ms: Int
                    var links: [Link] = [] }

    /// Each site's own search URL ({q} = the query). Starting there skips 1–3 browser steps (2–4 s each);
    /// Wikipedia's "go" search lands straight on the article when the title matches.
    private static let searchURL: [String: String] = [
        "youtube": "https://www.youtube.com/results?search_query={q}",
        "wikipedia": "https://en.wikipedia.org/wiki/Special:Search?search={q}&go=Go",
        "amazon": "https://www.amazon.in/s?k={q}",
        "flipkart": "https://www.flipkart.com/search?q={q}",
        "github": "https://github.com/search?q={q}",
        "reddit": "https://www.reddit.com/search/?q={q}",
        "maps": "https://www.google.com/maps/search/{q}",
        // Google News and a bare google.com answered the Jarvis browser with a bot check (2026-11-22/23): Bing News
        // serves a real page; "Google …" goes to the results URL, and a check page is reported as blocked below.
        "news": "https://www.bing.com/news/search?q={q}",
        "google": "https://www.google.com/search?q={q}",
    ]
    /// Tasks that still need Jev to choose something on the results page (which video to play, which item).
    static func needsChoosing(_ plan: Plan) -> Bool {
        plan.show && ["youtube", "amazon", "flipkart", "github", "reddit"].contains(plan.site)
            && plan.goal.lowercased().range(of: #"\b(play|watch|chalao|bajao|open the|first|top|best|cheapest|buy|release|readme)\b|चलाओ"#,
                                            options: .regularExpression) != nil
    }

    private static let sites: [String: (desc: String, url: String)] = [
        "youtube": ("YouTube (videos, music, songs to play)", "https://www.youtube.com"),
        "wikipedia": ("Wikipedia (an encyclopedia article about a topic, person or place)", "https://en.wikipedia.org"),
        "google": ("Google search", "https://www.google.com"),
        "amazon": ("Amazon India (shopping, product prices)", "https://www.amazon.in"),
        "flipkart": ("Flipkart (shopping in India)", "https://www.flipkart.com"),
        "github": ("GitHub (code, repositories, releases)", "https://github.com"),
        "reddit": ("Reddit (discussions)", "https://www.reddit.com"),
        "maps": ("Google Maps (places, directions, distances)", "https://www.google.com/maps"),
        "news": ("A news site (latest news headlines)", "https://www.bing.com/news"),
        "none": ("No specific site named; search the web", ""),
    ]

    /// Cheap pre-check (no network): does it sound like the web at all? English and Hinglish cues.
    static func cue(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.range(of: #"\b(look up|lookup|search|google|website|web site|site|online|on the web|internet|price|prices|pricing|latest|news|headlines|youtube|wikipedia|amazon|flipkart|github|reddit|play .+ on|watch|video|song|movie|trailer|weather|score|stock|share price|review|reviews|release|go to|open .+\.(com|in|org|io)|dhundo|khojo|search karo|dekho|dikhao|chalao|bajao|batao .+ (online|net pe)|net pe|google karo|youtube pe)\b"#,
                      options: .regularExpression) != nil
            || text.range(of: #"(खोजो|ढूंढो|चलाओ|दिखाओ|यूट्यूब|गूगल|खबर|ख़बर)"#, options: .regularExpression) != nil
    }

    /// One Jev fan-out. nil → not clearly a web task (Claude handles it).
    static func decide(_ text: String) -> Plan? {
        guard enabled, Jev.isAvailable, cue(text) else { return nil }
        if LocalBrain.shared.isAvailable { LocalBrain.shared.warmUp() }   // writes the search query, if it's up in time
        let qs: [String: [String: Any]] = [
            "kind": Jev.choice("The user said `utterance` (English, Hindi or Hinglish) to a voice assistant. What does it need?", [
                "web": "Something on the public web: find, look up or check information online, search a site, watch or play a video or song, open a website and do something there, prices, news, scores, weather",
                "work": "The user's own work data: their calendar, meetings, mail, Teams, Jira, Confluence, documents, colleagues or the company knowledge base",
                "mac": "Control the Mac itself: apps, sound, settings, timers, reminders, notes",
                "think": "Explanation, analysis, writing or advice that needs no browsing",
                "chat": "Small talk or a reaction"]),
            "show": Jev.noul("Does `utterance` ask to open, show, play, watch or go to something on screen, rather than just get an answer back?"),
            "multi": Jev.noul("Does `utterance` also ask for something that is not on the web, like sending a message, adding to a calendar, or editing a document?"),
            "site": Jev.choice("Which website does `utterance` name or clearly need? Answer none if it doesn't name one.",
                               sites.mapValues { $0.desc }),
        ]
        guard let a = Jev.ask(state: ["utterance": text], questions: qs, timeout: 2.5, purpose: "web lane") else { return nil }
        func p(_ q: String) -> Double { a[q].flatMap { x in x.choice.map { x.probabilities[$0] ?? 0 } } ?? 0 }
        let kind = a["kind"]?.choice ?? "", site = a["site"]?.choice ?? "none"
        let show = (a["show"]?.noul ?? 0) >= 0.6, multi = a["multi"]?.noul ?? 1
        let summary = String(format: "%@ %.2f · site %@ %.2f · show %.2f · multi %.2f", kind, p("kind"), site, p("site"),
                             a["show"]?.noul ?? -1, multi)
        guard kind == "web", p("kind") >= 0.8, multi < 0.4 else { jarvisLog("web lane: no (\(summary))"); return nil }
        jarvisLog("web lane: yes (\(summary))")
        // Plain questions with no site ("latest Python version") stay with Claude's web search: headless
        // search engines either challenge the browser (Google, Brave, DuckDuckGo) or return news homepages
        // for "latest …" queries (Bing). Measured 2026-11-21; Jev's answer check caught every bad page.
        if !show, site == "none" || p("site") < 0.6 {
            jarvisLog("web lane: plain web question → Claude's web search"); return nil
        }
        var start = p("site") >= 0.6 ? sites[site]?.url : nil
        let q = smartQuery(text)
        jarvisLog("web lane: query \"\(q)\"")
        if let tpl = searchURL[site], let enc = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            start = tpl.replacingOccurrences(of: "{q}", with: enc)
        }
        if start?.isEmpty ?? true {
            // No site named: start from search results for a clean query. Bing serves a real results page
            // to the browser; Google, Brave and DuckDuckGo answer it with "are you a bot?" checks (2026-11-21),
            // which Jarvis never tries to get past.
            start = "https://www.bing.com/search?q=" + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)
        }
        // The exact query in quotes: Jev Browser's typing uses it verbatim for search boxes.
        return Plan(goal: "\(text) (If you need a search box, search for \"\(q)\".)", start: start, show: show, site: site)
    }

    /// A good search query, written by the on-device Qwen (thinking off, ~0.5 s, English or Hinglish in,
    /// English out). Falls back to the rule-based clean-up below.
    static func smartQuery(_ text: String) -> String {
        guard let url = URL(string: "http://127.0.0.1:8791/v1/chat/completions") else { return query(from: text) }
        let body: [String: Any] = [
            "model": "local", "max_tokens": 24, "temperature": 0,
            "chat_template_kwargs": ["enable_thinking": false],
            "messages": [["role": "system", "content": "Turn the user's request (English, Hindi or Hinglish) into the best short English web search query, 2 to 7 words. Reply with the query only."],
                         ["role": "user", "content": text]],
        ]
        var req = URLRequest(url: url); req.httpMethod = "POST"; req.timeoutInterval = 3
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let sem = DispatchSemaphore(value: 0); var out: String?
        URLSession.shared.dataTask(with: req) { d, _, _ in
            if let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let c = (j["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any], let t = c["content"] as? String {
                out = t.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'`."))
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 3.2)
        if var q = out, (2...80).contains(q.count), !q.contains("\n") {
            q = q.replacingOccurrences(of: #"(?i)\b(on |in )?(wikipedia|youtube|github|amazon|flipkart|reddit|google maps|google news)\b|\b(page|article)\b"#,
                                       with: " ", options: .regularExpression)
            q = q.split(separator: " ").joined(separator: " ")
            if !q.isEmpty { return q }
        }
        return query(from: text)
    }

    /// "find the latest Node.js release on their website" → "latest Node.js release";
    /// "Darwinbox ki pricing kya hai, unki website pe dekho" → "Darwinbox pricing".
    static func query(from text: String) -> String {
        var t = " " + text.lowercased() + " "
        let drop = [
            #"\b(hey |ok |okay )?jarvis\b[,.!]?"#, #"\b(please|can you|could you|would you|for me|quickly|right now)\b"#,
            #"\b(find( out)?|look up|lookup|search( for)?|check|tell me|show me|get me|google|open|go to|pull up)\b"#,
            #"\b(what'?s|what is|whats|which is|who is|how much( is| does)?|how many|do you know|is there|are there)\b"#,
            #"\b(the|a|an|of|for|about|is|are|to|in)\b"#,
            #"\b(on|from|at) (their|the|its|his|her) (official )?(website|site|page|web site)\b"#, #"\b(on|from) the (web|internet)\b"#,
            #"\b(kya hai|kya h|dekho|dikhao|batao|bataao|dhundo|dhoondo|khojo|karo|kar do|zara|unki|uski|unka|uska|website|site|net)\b"#,
            #"\b(pe|par|mein|me|ki|ka|ke|hai|ko|kholo|kaun|the|thi|tha|kya|likha|baare)\b"#,
            #"\b(on |in |from )?(wikipedia|youtube|github|amazon|flipkart|reddit|google maps|maps|google news)\b"#,
            #"\b(page|article|video|videos|results|website)\b"#, #"[?!,]|\.(?=\s|$)"#,
        ]
        for d in drop { t = t.replacingOccurrences(of: d, with: " ", options: .regularExpression) }
        var words = t.split(whereSeparator: \.isWhitespace).map(String.init)
        // Bing reads "latest/new/recent …" as a news search; "<thing> current version" finds the thing.
        let wantsVersion = words.contains { ["version", "release", "latest", "newest"].contains($0) }
        words.removeAll { ["latest", "newest", "recent", "new", "current", "version", "release", "today", "todays"].contains($0) }
        if wantsVersion && !words.isEmpty { words += ["current", "version"] }
        let q = words.joined(separator: " ")
        return q.isEmpty ? text : q
    }

    /// Does this page answer the question? One Jev question (~0.3 s). nil = no verdict.
    static func answers(_ question: String, page: String) -> Double? {
        Jev.ask(state: ["question": question, "search_results": String(page.prefix(5000))],
                questions: ["ok": Jev.noul("Do `search_results` contain the actual answer to `question` (not just related pages)?")],
                timeout: 2.5, purpose: "web answer check")?["ok"]?.noul
    }

    /// The snippets weren't enough: Jev picks the result most likely to hold the answer (~0.3 s) and Jarvis
    /// reads that one page (~2 s). Returns the page, or nil.
    static func deepen(_ question: String, from results: Result) -> Result? {
        let links = results.links.prefix(6)
        guard !links.isEmpty else { return nil }
        var crit: [String: String] = [:]
        for (i, l) in links.enumerated() { crit["r\(i)"] = "\(l.title) — \(l.site) — \(l.snippet)" }
        guard let a = Jev.ask(state: ["question": question], questions: ["pick": Jev.choice(
                "Which search result's page most likely states the actual answer to `question`? Prefer official or primary sources.", crit)],
                              timeout: 2.5, purpose: "web pick"),
              let c = a["pick"]?.choice, let i = Int(c.dropFirst()), i < links.count else { return nil }
        let link = links[links.startIndex + i]
        jarvisLog("web lane: reading \(link.site.isEmpty ? link.url : link.site) (\(link.title))")
        return run(Plan(goal: question, start: link.url, show: false, site: "page"))
    }

    /// A second try for a plain question: Bing reads "latest/new/recent" as a news search.
    static func retryPlan(_ plan: Plan, utterance: String) -> Plan? {
        guard let s = plan.start, s.contains("bing.com/search"),
              let comps = URLComponents(string: s), let q = comps.queryItems?.first(where: { $0.name == "q" })?.value else { return nil }
        var q2 = q.replacingOccurrences(of: #"\b(latest|newest|recent|new|current|today'?s?)\b"#, with: " ", options: [.regularExpression, .caseInsensitive])
        q2 = q2.split(separator: " ").joined(separator: " ")
        if q2 == q { q2 = q + " official" } else if q2.range(of: #"\b(release|version)\b"#, options: .regularExpression) != nil { q2 += " current version" }
        guard let enc = q2.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return Plan(goal: plan.goal, start: "https://www.bing.com/search?q=" + enc, show: false, site: plan.site)
    }

    /// Runs the Jev browser (blocking). Visible Jarvis Chrome window for "show" tasks.
    static func run(_ plan: Plan) -> Result? {
        let tool = NSString(string: "~/.local/bin/jarvis-web").expandingTildeInPath
        guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
        var args: [String]
        if plan.show, !needsChoosing(plan), let s = plan.start, plan.site != "none" {
            // "Open the Wikipedia page for X": the site's own search URL is the destination. One page open.
            args = ["open", s, "--json"]
        } else if !plan.show, let s = plan.start, plan.site != "none", plan.site != "browse" {
            // A question about a named site: read the page it lands on (Jev checks it answers; else it browses).
            args = ["read", s, "--json"]
        } else {
            args = [plan.goal]
            if let s = plan.start { args.append(s) }
            args += ["--json", "--max-steps", "10", "--max-seconds", "45"]
            if plan.show { args.append("--show") }
        }
        let t0 = Date()
        let r = runProcess(tool, args, timeout: 60)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        guard let line = r.out.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
              let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            jarvisLog("web lane: browser gave no result (\(ms) ms)")
            return nil
        }
        let links = ((j["links"] as? [[String: Any]]) ?? []).compactMap { l -> Link? in
            guard let u = l["url"] as? String, !u.isEmpty else { return nil }
            return Link(title: l["title"] as? String ?? "", url: u, site: l["site"] as? String ?? "", snippet: l["snippet"] as? String ?? "")
        }
        let url = j["final_url"] as? String ?? j["url"] as? String ?? ""
        let title = j["title"] as? String ?? ""
        // A bot check is not the page you asked for: never say "It's on screen" over one.
        let botCheck = url.range(of: #"/sorry/|google_abuse|captcha|challenge"#, options: [.regularExpression, .caseInsensitive]) != nil
            || title.range(of: #"unusual traffic|are you a robot|verify you are human|just a moment"#, options: [.regularExpression, .caseInsensitive]) != nil
        let res = Result(ok: botCheck ? false : (j["ok"] as? Bool ?? false),
                         status: botCheck ? "blocked" : (j["status"] as? String ?? (args.first == "open" ? "opened" : "?")),
                         url: url, title: title, content: j["content"] as? String ?? "", ms: ms, links: links)
        let err = (j["error"] as? String).map { " (\($0.prefix(160)))" } ?? ""
        jarvisLog("web lane: \(res.status) in \(ms) ms → \(res.url)\(err)")
        return res
    }
}
