// AppHands — operate any Mac app locally, in one call, with no model round trip.
//
// "new note in Notes", "export as PDF", "switch to the Inbox tab", "type hello into the search field",
// "open Bluetooth settings", "press cmd+shift+n", "open report.pdf in Preview".
//
//  • Menus: the app's menu bar is walked once through Accessibility and cached per app version
//    (~/.jarvis/cache/menus, keyed on version + executable date, so an update invalidates it).
//    A request is matched against item titles (and parent menu names) and the item is pressed by path.
//  • Controls: one breadth-first pass over the front window (one batched AX call per node) finds buttons,
//    tabs, fields and sidebar rows by label; rows are selected, fields focused, the rest pressed.
//  • Deep links: System Settings panes by URL, files and folders by `open`, Mail drafts and Music by
//    AppleScript. Typing goes in as Unicode key events; shortcuts as key events.
//
// Used in-process by FastActions/ScreenPointer (voice) and by `jarvis-act` (Claude, jarvis-run), which
// compiles this same file. Nothing runs at rest: no polling, no observers; work happens only on a request.
//
// Safety (CLAUDE.md "Stop before anything irreversible"): menu items and controls that send, delete, pay,
// post, share, quit, discard… are never pressed: the pointer goes there and the user clicks. No typing
// into password fields, while secure input is on, or of anything that looks like a secret; Return only
// into search-like fields; nothing in password managers; System Settings switches are pointed at, not
// flipped. `jarvis-act` refuses during a screen share (the app writes ~/.jarvis/state/sharing) unless
// the user asked (--allow-share).

import AppKit
import ApplicationServices
import Carbon

enum AppHands {

    // MARK: - Types

    struct Outcome {
        var ok: Bool
        var line: String            // short and speakable
        var route: String           // menu | control | type | keys | window | settings | open | script | none | refused
        var did: String = ""        // exactly what was done, for Claude and the log
        var candidates: [String] = []
        var ms: Int = 0
        var point: CGRect? = nil    // a risky target's frame (global, top-left): point at it, don't press it

        var json: String {
            let o: [String: Any] = ["ok": ok, "line": line, "route": route, "did": did, "candidates": candidates, "ms": ms]
            guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return "{}" }
            return String(decoding: d, as: UTF8.self)
        }
    }

    struct Options {
        var app: String? = nil
        var fromVoice = false       // the user asked by voice just now (share guard doesn't apply)
        var allowShare = false
        var role: String? = nil     // button | tab | field | row | link | checkbox
        var submit = false
    }

    struct MenuItem: Codable { var path: [String]; var key: String }

    // MARK: - Entry points

    /// Natural request → action. One call; returns what was done.
    static func perform(_ request: String, _ o: Options = Options()) -> Outcome {
        let t0 = Date()
        var out = resolve(request, o)
        out.ms = Int(Date().timeIntervalSince(t0) * 1000)
        log("\(out.route) \(out.ok ? "ok" : "no"): \(out.did.isEmpty ? out.line : out.did) (\(out.ms) ms)")
        return out
    }

    private static func resolve(_ raw: String, _ o: Options) -> Outcome {
        if screenLocked() { return Outcome(ok: false, line: "Your Mac is locked.", route: "refused") }
        if !o.fromVoice, !o.allowShare, sharingActive() {
            return Outcome(ok: false, line: "You're sharing your screen, so I'm not touching anything. Say so if you want me to.", route: "refused")
        }
        var req = clean(raw)
        guard !req.isEmpty else { return Outcome(ok: false, line: "What should I do?", route: "none") }
        var appName = o.app
        if appName == nil, let (rest, app) = splitApp(req) { req = rest; appName = app }
        let lower = req.lowercased()

        // System Settings panes: a deep link, no clicking.
        if let pane = settingsPane(in: lower) { return openSettings(pane) }

        // Mail drafts (never sent) and Music.
        if let g = groups(#"^(?:new|write|draft|compose|start) (?:an? )?(?:new )?(?:e-?mail|mail|message) to (\S+@\S+?)(?: (?:about|subject|re|titled) (.+))?$"#, req),
           appName == nil || appName!.lowercased() == "mail" {
            return mailDraft(to: g[1], subject: g[2], body: "")
        }
        if let a = appName, a.lowercased() == "music", let g = groups(#"^play (?:the )?(?:playlist |album |song )?(.+?)(?: playlist)?$"#, req) {
            return playMusic(g[1])
        }

        // Files and folders: "open the Q3 report.pdf in Preview", "open Downloads".
        if let g = groups(#"^(?:open|show|reveal)(?: up)? (?:the |my )?(?:file |folder |document )?(.+)$"#, req), let url = resolveFile(g[1]) {
            return openFile(url, app: appName, reveal: lower.hasPrefix("reveal"))
        }
        if appName == nil, let g = groups(#"^(?:open|launch|start) (?:the )?(.+?)(?: app)?$"#, req), let ref = findApp(g[1]) {
            return launchOnly(ref)
        }

        // Which app: the named one (launched/brought forward), else the frontmost.
        let target: NSRunningApplication
        if let n = appName {
            guard let ref = findApp(n) else { return Outcome(ok: false, line: "I couldn't find an app called \(n).", route: "none") }
            guard let r = bringForward(ref) else { return Outcome(ok: false, line: "\(ref.name) didn't open.", route: "none") }
            target = r
        } else {
            guard let r = frontApp() else { return Outcome(ok: false, line: "I can't tell which app is in front.", route: "none") }
            target = r
        }
        let name = target.localizedName ?? "that app"
        if let b = target.bundleIdentifier, sensitiveBundles.contains(where: { b.hasPrefix($0) }) || IsSecureEventInputEnabled() {
            return Outcome(ok: false, line: "That's a password window. I won't touch it.", route: "refused")
        }
        if target.processIdentifier == ProcessInfo.processInfo.processIdentifier || target.bundleIdentifier == "dev.bernardo.claudevoice" {
            return Outcome(ok: false, line: "Switch to the app first, then ask me.", route: "none")
        }

        if let g = groups(#"^(?:switch|go|jump|move|change) to (?:the )?(.+?) (tab|window)$"#, req) {
            return g[2].lowercased() == "window" ? switchWindow(g[1], app: target) : pressControl(g[1], app: target, role: "tab")
        }
        if let g = groups(#"^(?:type|write|enter|put|fill in) (.+?) (?:in|into|in to) (?:the )?(.+?)(?: field| box)?$"#, req) {
            return typeText(unquote(g[1]), into: g[2], app: target, submit: o.submit)
        }
        if let g = groups(#"^(?:type|write|enter) (.+)$"#, req) {
            return typeText(unquote(g[1]), into: nil, app: target, submit: o.submit)
        }
        if let g = groups(#"^search(?: for)? (.+)$"#, req) {
            return typeText(unquote(g[1]), into: "search", app: target, submit: true)
        }
        if let g = groups(#"^(?:press|hit|use|do) (?:the )?((?:(?:cmd|command|ctrl|control|opt|option|alt|shift|fn)[ +-])+\S+|return|enter|escape|esc|tab|space|delete|backspace|up|down|left|right|page ?up|page ?down|home|end|f\d{1,2})(?: key| shortcut)?$"#, req) {
            return pressKeys(g[1], app: target)
        }
        if let g = groups(#"^(?:click|press|tap|hit|choose|select|pick|open)(?: on)? (?:the )?(.+)$"#, req) {
            let what = g[1]
            let c = pressControl(what, app: target, role: o.role, quietMiss: true)
            if c.ok || c.route == "refused" || !c.candidates.isEmpty && c.route == "control" { return c }
            let m = runMenu(what, app: target, voice: false)
            if m.ok || m.route == "refused" || !m.candidates.isEmpty || !m.did.isEmpty { return m }
            return Outcome(ok: false, line: "I can't find \(what) in \(name).", route: "none", candidates: c.candidates)
        }
        // Default: a menu command, then a control with that name.
        let m = runMenu(req, app: target, voice: false)
        if m.ok || m.route == "refused" || !m.did.isEmpty { return m }   // matched an item: its own reason beats a generic miss
        let c = pressControl(req, app: target, role: o.role, quietMiss: true)
        if c.ok || c.route == "refused" { return c }
        return Outcome(ok: false, line: "I couldn't find \(req) in \(name)'s menus or window.", route: "none",
                       candidates: Array((m.candidates + c.candidates).prefix(8)))
    }

    // MARK: - Voice (FastActions): strict, decided before anything runs

    /// Args for FastActions ["hands", …] when a spoken phrase is plainly an in-app command; nil otherwise.
    /// Cheap after the first look at an app (menus come from the cache).
    static func voiceAction(_ text: String) -> [String]? {
        let req = clean(text)
        let lower = req.lowercased()
        guard req.count >= 3, req.count <= 80,
              lower.range(of: #"^(what|what's|whats|how|why|when|where|who|which|is|are|was|were|can|could|should|would|do|does|did|tell|explain|summari[sz]e|remind|remember|forget|google|search the web)\b"#,
                          options: .regularExpression) == nil else { return nil }
        if let pane = settingsPane(in: lower), lower.range(of: #"^(open|show|go to|take me to|bring up)\b|settings$|preferences$"#, options: .regularExpression) != nil {
            return ["settings", pane]
        }
        if groups(#"^(?:switch|go|jump) to (?:the )?(.{2,40}) (tab|window)$"#, lower) != nil { return ["do", req] }
        if let g = groups(#"^open (?:the |my )?(.+\.[a-z0-9]{1,5}) in (.+?)(?: app)?$"#, lower), findApp(g[2]) != nil { return ["do", req] }
        // "<menu command> in <App>": only when the menu match is confident.
        if let (rest, appN) = splitApp(req), let ref = findApp(appN), let app = ref.running ?? runningApp(ref) {
            // The user named the app, so the ordinary bar applies (still unambiguous, never Help or risky items).
            var items = menuItems(app).items
            var best = bestMenu(rest, items, voice: false)
            if best == nil, !recentlyWalked(app) { items = menuItems(app, fresh: true).items; best = bestMenu(rest, items, voice: false) }
            if let best, !voiceSkipMenus.contains(best.path[0]), !isRisky(best.path.joined(separator: " ")) {
                return ["menu", app.bundleIdentifier ?? ref.name, best.path.joined(separator: "\u{1F}")]
            }
            if let already = alreadyState(rest, items) { return ["say", already] }
            return nil
        }
        // The front app's own menu command, said exactly ("export as PDF", "new private window").
        guard lower.split(separator: " ").count >= 2, lower.split(separator: " ").count <= 6,
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let b = app.bundleIdentifier, !sensitiveBundles.contains(where: { b.hasPrefix($0) }) else { return nil }
        let items = menuItems(app).items
        let want = full(stripVerb(req))
        guard let hit = items.first(where: { full($0.path.last ?? "") == want && !voiceSkipMenus.contains($0.path[0]) }),
              !isRisky(hit.path.joined(separator: " ")) else { return nil }
        return ["menu", b, hit.path.joined(separator: "\u{1F}")]
    }

    /// Runs what voiceAction decided. (ok, line to say)
    static func runVoice(_ args: [String]) -> (ok: Bool, line: String) {
        let t0 = Date()
        var out: Outcome
        switch args.first ?? "" {
        case "settings": out = openSettings(args.count > 1 ? args[1] : "")
        case "say": out = Outcome(ok: true, line: args.count > 1 ? args[1] : "Done.", route: "menu", did: "nothing to do")
        case "menu" where args.count >= 3:
            let path = args[2].components(separatedBy: "\u{1F}")
            if let ref = findApp(args[1]) ?? findAppByBundle(args[1]), let app = bringForward(ref) {
                out = pressMenu(path, app: app)
            } else { out = Outcome(ok: false, line: "That app isn't open.", route: "none") }
        default:
            return { let o = perform(args.dropFirst().joined(separator: " "), Options(fromVoice: true)); return (o.ok, o.line) }()
        }
        out.ms = Int(Date().timeIntervalSince(t0) * 1000)
        log("voice \(out.route) \(out.ok ? "ok" : "no"): \(out.did.isEmpty ? out.line : out.did) (\(out.ms) ms)")
        return (out.ok, out.line)
    }

    // MARK: - Menus

    private static let voiceSkipMenus: Set<String> = ["Help", "History", "Bookmarks", "Window"]
    private static let skipSubmenus: Set<String> = ["Services", "Open Recent", "Share", "Recently Closed", "Recently Visited"]
    private static var memMenus: [String: (version: String, items: [MenuItem])] = [:]
    private static var lastFreshWalk: [String: Date] = [:]
    private static let lock = NSLock()

    static func menuItems(_ app: NSRunningApplication, fresh: Bool = false) -> (items: [MenuItem], walked: Bool) {
        let key = app.bundleIdentifier ?? app.localizedName ?? "pid\(app.processIdentifier)"
        let version = versionKey(app)
        if !fresh {
            lock.lock(); let m = memMenus[key]; lock.unlock()
            if let m, m.version == version { return (m.items, false) }
            if let d = try? Data(contentsOf: URL(fileURLWithPath: cacheDir + "/" + safe(key) + ".json")),
               let f = try? JSONDecoder().decode(MenuFile.self, from: d), f.version == version, !f.items.isEmpty {
                lock.lock(); memMenus[key] = (version, f.items); lock.unlock()
                return (f.items, false)
            }
        }
        let items = walkMenus(pid: app.processIdentifier)
        guard !items.isEmpty else { return ([], true) }
        lock.lock(); memMenus[key] = (version, items); lastFreshWalk[key] = Date(); lock.unlock()
        try? FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let d = try? JSONEncoder().encode(MenuFile(version: version, items: items)) {
            try? d.write(to: URL(fileURLWithPath: cacheDir + "/" + safe(key) + ".json"), options: .atomic)
        }
        return (items, true)
    }

    private struct MenuFile: Codable { var version: String; var items: [MenuItem] }

    private static func versionKey(_ app: NSRunningApplication) -> String {
        guard let url = app.bundleURL else { return "pid\(app.processIdentifier)" }
        let plist = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        let v = "\(plist?["CFBundleShortVersionString"] ?? "")/\(plist?["CFBundleVersion"] ?? "")"
        let exe = app.executableURL?.path ?? url.path
        let m = ((try? FileManager.default.attributesOfItem(atPath: exe))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(v)/\(Int(m))"
    }

    static func walkMenus(pid: pid_t) -> [MenuItem] {
        let a = axApp(pid, timeout: 0.6)
        guard let bar: AXUIElement = get(a, kAXMenuBarAttribute), let tops: [AXUIElement] = get(bar, kAXChildrenAttribute) else { return [] }
        var out: [MenuItem] = []
        let deadline = Date().addingTimeInterval(2)   // a hung app can't hold up a voice turn for long
        for top in tops.dropFirst() {           // the Apple menu is the system's
            guard let t: String = get(top, kAXTitleAttribute), !t.isEmpty,
                  let kids: [AXUIElement] = get(top, kAXChildrenAttribute), let menu = kids.first else { continue }
            walk(menu, path: [t], depth: 1, into: &out, deadline: deadline)
        }
        return out
    }

    private static func walk(_ menu: AXUIElement, path: [String], depth: Int, into out: inout [MenuItem], deadline: Date) {
        guard let kids: [AXUIElement] = get(menu, kAXChildrenAttribute) else { return }
        for k in kids.prefix(150) {
            if Date() > deadline || out.count > 3000 { return }
            let v = batch(k, [kAXTitleAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute,
                              kAXMenuItemCmdVirtualKeyAttribute, kAXChildrenAttribute])
            guard let title = v[0] as? String, !title.isEmpty else { continue }
            if let sub = (v[4] as? [AXUIElement])?.first {
                if depth < 3, !skipSubmenus.contains(title) { walk(sub, path: path + [title], depth: depth + 1, into: &out, deadline: deadline) }
                continue
            }
            out.append(MenuItem(path: path + [title], key: shortcut(v[1] as? String, (v[2] as? NSNumber)?.intValue ?? 0, (v[3] as? NSNumber)?.intValue)))
        }
    }

    private static func shortcut(_ ch: String?, _ mods: Int, _ vk: Int?) -> String {
        let named: [Int: String] = [36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        let printable = ch.flatMap { c in c.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 && $0.value < 0xF700 }) && !c.isEmpty ? c : nil }
        guard let key = printable ?? vk.flatMap({ named[$0] }) else { return "" }
        var s = mods & 16 != 0 ? "fn " : ""
        if mods & 4 != 0 { s += "⌃" }
        if mods & 2 != 0 { s += "⌥" }
        if mods & 1 != 0 { s += "⇧" }
        if mods & 8 == 0 { s += "⌘" }
        return s + key
    }

    /// Scores every item; the best unambiguous one above the bar, or nil.
    static func bestMenu(_ request: String, _ items: [MenuItem], voice: Bool) -> MenuItem? {
        let ranked = rankMenu(request, items)
        guard let top = ranked.first else { return nil }
        let bar = voice ? 0.95 : 0.84
        guard top.score >= bar else { return nil }
        if voice, voiceSkipMenus.contains(top.item.path[0]) { return nil }
        if let second = ranked.dropFirst().first(where: { $0.item.path.last != top.item.path.last }), top.score < 1.1, second.score > top.score - 0.06 {
            return nil   // ambiguous
        }
        return top.item
    }

    static func rankMenu(_ request: String, _ items: [MenuItem]) -> [(item: MenuItem, score: Double)] {
        // "File > Export as PDF": a path.
        let segs = request.components(separatedBy: CharacterSet(charactersIn: ">▸→")).map { full($0) }.filter { !$0.isEmpty }
        if segs.count > 1 {
            return items.filter { it in
                let p = it.path.map(full)
                return p.count >= segs.count && zip(p.suffix(segs.count), segs).allSatisfy { $0 == $1 || $0.hasPrefix($1) }
            }.map { ($0, 1.2) }
        }
        let want = full(stripVerb(request))
        let r = content(stripVerb(request))
        guard !r.isEmpty else { return [] }
        var out: [(MenuItem, Double)] = []
        for it in items {
            let title = it.path.last ?? ""
            if full(title) == want { out.append((it, 1.1 - 0.005 * Double(it.path.count))); continue }
            let t = content(title)
            guard !t.isEmpty else { continue }
            let parents = Set(it.path.dropLast().flatMap { content($0) })
            let core = r.filter { !(parents.contains($0) && !t.contains($0)) }
            guard !core.isEmpty else { continue }
            let inter = Set(core).intersection(t).count
            guard inter > 0 else { continue }
            var s = 2 * Double(inter) / Double(core.count + t.count)
            // "reload" ⊂ "Reload Page", "full screen" ⊂ "Enter Full Screen": short requests name the shortest title.
            if Set(core).isSubset(of: Set(t)) { s = max(s, 0.95 - 0.08 * Double(t.count - Set(core).count)) }
            if core.count < r.count { s += 0.02 }
            out.append((it, s - 0.005 * Double(it.path.count)))
        }
        return out.sorted { $0.1 > $1.1 }
    }

    static func runMenu(_ request: String, app: NSRunningApplication, voice: Bool) -> Outcome {
        let name = app.localizedName ?? "that app"
        var (items, walked) = menuItems(app)
        var best = bestMenu(request, items, voice: voice)
        if best == nil, !walked, recentlyWalked(app) == false {
            (items, _) = menuItems(app, fresh: true)     // the menus may have changed since they were cached
            best = bestMenu(request, items, voice: voice)
        }
        guard let item = best else {
            if let already = alreadyState(request, items) {
                return Outcome(ok: true, line: already, route: "menu", did: "nothing to do: \(already)")
            }
            return Outcome(ok: false, line: "There's no \(request) in \(name)'s menus.", route: "menu",
                           candidates: rankMenu(request, items).prefix(5).map { pretty($0.item) })
        }
        return pressMenu(item.path, app: app)
    }

    static func pressMenu(_ path: [String], app: NSRunningApplication) -> Outcome {
        let label = path.joined(separator: " ▸ ")
        if isRisky(path.joined(separator: " ")) {
            return Outcome(ok: false, line: "That one's yours to choose: \(label).", route: "refused", did: "not pressed (risky): \(label)")
        }
        guard let el = liveMenuItem(pid: app.processIdentifier, path: path) else {
            _ = menuItems(app, fresh: true)
            return Outcome(ok: false, line: "\(path.last ?? "That") isn't in the menu right now.", route: "menu", did: "not in the live menu: \(label)")
        }
        if let enabled: Bool = get(el, kAXEnabledAttribute), !enabled {
            return Outcome(ok: false, line: "\(path.last ?? "That") is greyed out right now.", route: "menu", did: "disabled: \(label)")
        }
        AXUIElementSetMessagingTimeout(el, 1.0)
        let e = AXUIElementPerformAction(el, kAXPressAction as CFString)
        guard e == .success || e == .cannotComplete else {   // cannotComplete: a modal opened and held the reply
            return Outcome(ok: false, line: "\(path.last ?? "That") didn't respond.", route: "menu", did: "AX error \(e.rawValue): \(label)")
        }
        return Outcome(ok: true, line: "Done.", route: "menu", did: label)
    }

    private static func liveMenuItem(pid: pid_t, path: [String]) -> AXUIElement? {
        let a = axApp(pid, timeout: 0.6)
        guard let bar: AXUIElement = get(a, kAXMenuBarAttribute), var level: [AXUIElement] = get(bar, kAXChildrenAttribute) else { return nil }
        for (i, name) in path.enumerated() {
            guard let hit = level.first(where: { (get($0, kAXTitleAttribute) as String?) == name }) else { return nil }
            if i == path.count - 1 { return hit }
            guard let sub: [AXUIElement] = get(hit, kAXChildrenAttribute), let menu = sub.first,
                  let kids: [AXUIElement] = get(menu, kAXChildrenAttribute) else { return nil }
            level = kids
        }
        return nil
    }

    private static func recentlyWalked(_ app: NSRunningApplication) -> Bool {
        let key = app.bundleIdentifier ?? app.localizedName ?? ""
        lock.lock(); defer { lock.unlock() }
        return lastFreshWalk[key].map { Date().timeIntervalSince($0) < 60 } ?? false
    }

    /// "show the sidebar" when the menu says "Hide Sidebar": it's already showing.
    private static func alreadyState(_ request: String, _ items: [MenuItem]) -> String? {
        let w = content(stripVerb(request))
        guard let first = w.first, w.count >= 2 else { return nil }
        let flip = ["show": "hide", "hide": "show", "enter": "exit", "exit": "enter"]
        guard let other = flip[first] else { return nil }
        let opposite = [other] + w.dropFirst()
        guard items.contains(where: { content($0.path.last ?? "") == opposite }) else { return nil }
        return first == "show" ? "It's already showing." : first == "hide" ? "It's already hidden." : "Already done."
    }

    static func pretty(_ it: MenuItem) -> String { it.path.joined(separator: " ▸ ") + (it.key.isEmpty ? "" : "  \(it.key)") }

    // MARK: - Controls in the front window

    struct Control { var el: AXUIElement; var role: String; var subrole: String; var label: String; var score: Double }

    private static let pressRoles: Set<String> = ["AXButton", "AXLink", "AXRadioButton", "AXTab", "AXCheckBox", "AXPopUpButton",
                                                  "AXMenuButton", "AXTextField", "AXTextArea", "AXComboBox", "AXRow", "AXCell",
                                                  "AXDisclosureTriangle", "AXSlider", "AXMenuItem", "AXSegmentedControl"]
    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    private static let roleHints: [String: Set<String>] = [
        "button": ["AXButton", "AXMenuButton", "AXPopUpButton"], "tab": ["AXRadioButton", "AXTab"],
        "field": ["AXTextField", "AXTextArea", "AXComboBox"], "box": ["AXTextField", "AXTextArea", "AXComboBox", "AXCheckBox"],
        "link": ["AXLink"], "row": ["AXRow", "AXCell"], "checkbox": ["AXCheckBox"], "icon": ["AXButton", "AXImage"],
    ]

    /// Best matches for `target` in the app's focused window (sheets and popovers included), best first.
    static func findControls(_ target: String, pid: pid_t, role: String? = nil, limit: Int = 6) -> [Control] {
        var words = full(target).split(separator: " ").map(String.init)
        var hint = role
        if let last = words.last, roleHints[last] != nil, words.count > 1 { hint = hint ?? last; words.removeLast() }
        let want = words.joined(separator: " ")
        guard !want.isEmpty else { return [] }
        let allowed = hint.flatMap { roleHints[$0] }
        let a = axApp(pid, timeout: 0.5)
        var roots: [AXUIElement] = []
        if let w: AXUIElement = get(a, kAXFocusedWindowAttribute) { roots.append(w) }
        if let w: AXUIElement = get(a, kAXMainWindowAttribute), !roots.contains(where: { CFEqual($0, w) }) { roots.append(w) }
        guard !roots.isEmpty else { return [] }
        // Breadth-first, one batched AX call per node; labels from static text count for their nearest pressable ancestor.
        var queue: [(el: AXUIElement, depth: Int, owner: Int)] = roots.map { ($0, 0, -1) }   // owner: index into nodes
        var nodes: [(el: AXUIElement, role: String, subrole: String)] = []
        var hits: [Int: (label: String, score: Double)] = [:]
        var head = 0
        let deadline = Date().addingTimeInterval(1.0)
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute,
                     "AXPlaceholderValue", kAXChildrenAttribute] as [String]
        while head < queue.count, head < 6000, Date() < deadline {
            let (el, depth, owner) = queue[head]; head += 1
            let v = batch(el, names)
            let role = v[0] as? String ?? "", sub = v[1] as? String ?? ""
            var labels = [v[2], v[3], v[5]].compactMap { $0 as? String }
            if let h = v[4] as? String { labels.append(h) }
            if ["AXStaticText", "AXButton", "AXRadioButton", "AXTab", "AXCell", "AXMenuButton", "AXPopUpButton"].contains(role),
               let val: String = get(el, kAXValueAttribute), val.count <= 80 { labels.append(val) }
            if textRoles.contains(role), let t: AXUIElement = get(el, kAXTitleUIElementAttribute), let tv: String = get(t, kAXValueAttribute) { labels.append(tv) }
            if role == "AXMenuBar" || role == "AXMenu" { continue }   // menus are handled by the menu engine
            let pressable = pressRoles.contains(role) || sub == "AXSearchField"
            let me = nodes.count
            nodes.append((el, role, sub))
            let holder = pressable ? me : owner
            for l in labels {
                let s = labelScore(l, want)
                guard s > 0 else { continue }
                let idx = holder >= 0 ? holder : me
                let r = nodes[idx].role
                var score = s + (pressRoles.contains(r) || nodes[idx].subrole == "AXSearchField" ? 0.02 : -0.1)
                if let allowed { score += allowed.contains(r) || (hint == "field" && nodes[idx].subrole == "AXSearchField") ? 0.15 : -0.3 }
                if hits[idx].map({ $0.score < score }) ?? true { hits[idx] = (l, score) }
                if s >= 1.0, pressable, allowed?.contains(role) ?? true { head = queue.count }   // exact and pressable: done
            }
            if depth < 40, let kids = v[6] as? [AXUIElement] {
                for k in kids.prefix(250) { queue.append((k, depth + 1, holder)) }
            }
        }
        return hits.sorted { $0.value.score > $1.value.score }.prefix(limit).map { i, h in
            Control(el: nodes[i].el, role: nodes[i].role, subrole: nodes[i].subrole, label: h.label, score: h.score)
        }
    }

    private static func labelScore(_ label: String, _ want: String) -> Double {
        let l = full(label)
        guard !l.isEmpty, l.count <= max(60, want.count * 3) else { return 0 }
        if l == want { return 1.0 }
        let padded = " \(l) "
        if padded.contains(" \(want) ") { return 0.8 }
        let lw = Set(l.split(separator: " ").map(String.init))
        let ww = want.split(separator: " ").map(String.init)
        if ww.count > 1, ww.allSatisfy(lw.contains) { return 0.65 }
        return 0
    }

    static func pressControl(_ target: String, app: NSRunningApplication, role: String?, quietMiss: Bool = false) -> Outcome {
        let name = app.localizedName ?? "that window"
        var found = findControls(target, pid: app.processIdentifier, role: role)
        // System Settings filters its sidebar by whatever is in the search box: clear it and look again.
        if found.first.map({ $0.score < 0.65 }) ?? true, app.bundleIdentifier == "com.apple.systempreferences",
           clearSearch(pid: app.processIdentifier) {
            for _ in 0..<5 where found.first.map({ $0.score < 0.65 }) ?? true {   // the sidebar refills in ~0.1–0.5 s
                usleep(150_000)
                found = findControls(target, pid: app.processIdentifier, role: role)
            }
        }
        guard let best = found.first, best.score >= 0.65 else {
            return Outcome(ok: false, line: "I can't find \(target) in \(name).", route: quietMiss ? "none" : "control",
                           candidates: found.map { "\($0.role.dropFirst(2).lowercased()): \($0.label)" })
        }
        // Two equally good, different-looking matches: say which, don't guess.
        if let second = found.dropFirst().first, second.score >= best.score, full(second.label) != full(best.label) {
            return Outcome(ok: false, line: "There's more than one \(target). Which one?", route: "control",
                           candidates: found.prefix(4).map { "\($0.role.dropFirst(2).lowercased()): \($0.label)" })
        }
        let rect = frame(best.el)
        let settingsToggle = app.bundleIdentifier == "com.apple.systempreferences"
            && (["AXCheckBox", "AXSlider", "AXPopUpButton"].contains(best.role) || best.subrole == "AXSwitch")
        if isRisky(best.label) || isRisky(target) || settingsToggle {
            if let r = rect { pointAt(r) }
            return Outcome(ok: false, line: "\(best.label) is under your pointer. That one's yours to click.", route: "refused",
                           did: "pointed, not pressed: \(best.label)", point: rect)
        }
        let how = activate(best, pid: app.processIdentifier, rect: rect)
        guard let how else { return Outcome(ok: false, line: "\(best.label) didn't respond.", route: "control") }
        return Outcome(ok: true, line: "Done.", route: "control", did: "\(how) \(best.role.dropFirst(2).lowercased()) '\(best.label)'")
    }

    private static func clearSearch(pid: pid_t) -> Bool {
        // Its clear button ("cancel") empties the box the way a user would; setting the value is the fallback.
        if let x = findControls("cancel", pid: pid, role: "button").first(where: { $0.score >= 1 }),
           AXUIElementPerformAction(x.el, kAXPressAction as CFString) == .success { return true }
        for c in findControls("search", pid: pid, role: "field") where c.subrole == "AXSearchField" || textRoles.contains(c.role) {
            if AXUIElementSetAttributeValue(c.el, kAXValueAttribute as CFString, "" as CFString) == .success { return true }
        }
        return false
    }

    /// Press, select or focus; a real click at its centre only as the last resort.
    private static func activate(_ c: Control, pid: pid_t, rect: CGRect?) -> String? {
        AXUIElementSetMessagingTimeout(c.el, 1.0)
        if textRoles.contains(c.role) || c.subrole == "AXSearchField" {
            if AXUIElementSetAttributeValue(c.el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success { return "focused" }
        } else if c.role == "AXRow" || c.role == "AXCell" {
            let p = AXUIElementPerformAction(c.el, kAXPressAction as CFString)
            if p == .success { return "pressed" }
            var row = c.el
            if c.role == "AXCell", let parent: AXUIElement = get(c.el, kAXParentAttribute) { row = parent }
            if AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success { return "selected" }
        } else {
            let p = AXUIElementPerformAction(c.el, kAXPressAction as CFString)
            if p == .success || p == .cannotComplete { return "pressed" }
        }
        guard let r = rect, r.width > 1 else { return nil }
        click(CGPoint(x: r.midX, y: r.midY))
        return "clicked"
    }

    // MARK: - Typing and keys

    private static let messagingBundles = ["com.tinyspeck.slackmacgap", "com.microsoft.teams", "com.apple.MobileSMS", "net.whatsapp",
                                           "com.hnc.Discord", "ru.keepcoder.Telegram", "org.whispersystems", "com.apple.mail",
                                           "com.microsoft.Outlook", "com.facebook.archon", "us.zoom.xos", "com.google.Chrome",
                                           "com.apple.Safari", "company.thebrowser", "org.mozilla.firefox", "com.microsoft.edgemac",
                                           "com.brave.Browser", "com.anthropic.claudefordesktop", "com.openai.chat"]

    static func typeText(_ text: String, into: String?, app: NSRunningApplication, submit: Bool) -> Outcome {
        guard !text.isEmpty else { return Outcome(ok: false, line: "What should I type?", route: "type") }
        if IsSecureEventInputEnabled() { return Outcome(ok: false, line: "A password field has focus. I won't type there.", route: "refused") }
        if looksSecret(text) { return Outcome(ok: false, line: "That looks like a password or a number I shouldn't type. It's yours to enter.", route: "refused") }
        let pid = app.processIdentifier
        var field: AXUIElement?
        var label = into ?? "the focused field"
        if let into {
            let hits = findControls(into, pid: pid, role: "field").filter { textRoles.contains($0.role) || $0.subrole == "AXSearchField" }
            guard let f = hits.first, f.score >= 0.5 else {
                return Outcome(ok: false, line: "I can't find a \(into) field in \(app.localizedName ?? "that window").", route: "type")
            }
            field = f.el; label = f.label
        } else {
            field = get(axApp(pid), kAXFocusedUIElementAttribute)
        }
        guard let el = field else { return Outcome(ok: false, line: "Click into a field first, or tell me which one.", route: "type") }
        let role: String = get(el, kAXRoleAttribute) ?? "", sub: String = get(el, kAXSubroleAttribute) ?? ""
        let labels = [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue"].compactMap { (get(el, $0) as String?) }.joined(separator: " ") + " " + label
        if sub == (kAXSecureTextFieldSubrole as String) || labels.range(of: #"(?i)pass(word|code)|\bpin\b|\botp\b|one.time|verification code|security code|cvv|cvc|card number"#, options: .regularExpression) != nil {
            return Outcome(ok: false, line: "That's a password or code field. It's yours to fill in.", route: "refused")
        }
        let searchLike = sub == "AXSearchField" || labels.range(of: #"(?i)search|find|filter|address|url|go to|jump to|quick open"#, options: .regularExpression) != nil
        let lines = text.components(separatedBy: .newlines)
        let chatty = messagingBundles.contains { (app.bundleIdentifier ?? "").hasPrefix($0) }
        if (lines.count > 1 && (chatty || role != "AXTextArea")) || (submit && !searchLike) {
            return Outcome(ok: false, line: "Pressing Return there could send it. I'll type it without that, or you press Return.", route: "refused")
        }
        ensureFrontmost(app)
        if into != nil { AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue); usleep(40_000) }
        for (i, l) in lines.enumerated() {
            if i > 0 { key(36, flags: [], pid: pid) }
            typeUnicode(l, pid: pid)
        }
        if submit { usleep(30_000); key(36, flags: [], pid: pid) }
        return Outcome(ok: true, line: "Done.", route: "type", did: "typed \(text.count) characters into \(label)\(submit ? " and pressed Return" : "")")
    }

    private static func typeUnicode(_ s: String, pid: pid_t) {
        let units = Array(s.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            for down in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                ev.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                post(ev, pid: pid)
            }
            usleep(4_000)
            i += 16
        }
    }

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "comma": 43, "period": 47, "slash": 44, "minus": 27, "plus": 24, "equals": 24,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "forwarddelete": 117, "end": 119, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    static func pressKeys(_ combo: String, app: NSRunningApplication) -> Outcome {
        var parts = combo.lowercased().replacingOccurrences(of: "page ", with: "page")
            .components(separatedBy: CharacterSet(charactersIn: "+- ")).filter { !$0.isEmpty }
        guard let keyName = parts.popLast(), let code = keyCodes[keyName] else {
            return Outcome(ok: false, line: "I don't know the key \(combo).", route: "keys")
        }
        var flags: CGEventFlags = []
        var mods: [String] = []
        for p in parts {
            switch p {
            case "cmd", "command": flags.insert(.maskCommand); mods.append("cmd")
            case "ctrl", "control": flags.insert(.maskControl); mods.append("ctrl")
            case "opt", "option", "alt": flags.insert(.maskAlternate); mods.append("opt")
            case "shift": flags.insert(.maskShift); mods.append("shift")
            case "fn": flags.insert(.maskSecondaryFn)
            default: return Outcome(ok: false, line: "I don't know the key \(p).", route: "keys")
            }
        }
        let norm = (mods.sorted() + [keyName == "backspace" ? "delete" : keyName == "enter" ? "return" : keyName]).joined(separator: "+")
        let pid = app.processIdentifier
        let risky: Set<String> = ["cmd+delete", "cmd+shift+delete", "cmd+opt+shift+delete", "cmd+opt+delete", "cmd+return",
                                  "ctrl+return", "cmd+shift+return", "cmd+q", "cmd+opt+q", "cmd+opt+escape", "cmd+opt+shift+escape",
                                  "cmd+shift+d", "cmd+shift+q", "cmd+opt+shift+q", "cmd+shift+s" /* save-as dialog is fine, but Mail: send */]
        if risky.contains(norm) && !(norm == "cmd+shift+s" && !(app.bundleIdentifier ?? "").hasPrefix("com.apple.mail")) {
            return Outcome(ok: false, line: "\(combo) could send, delete or quit something. That one's yours.", route: "refused")
        }
        if keyName == "return" || keyName == "enter" {
            let f: AXUIElement? = get(axApp(pid), kAXFocusedUIElementAttribute)
            let sub: String = f.flatMap { get($0, kAXSubroleAttribute) } ?? ""
            let lab = f.map { e in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue"].compactMap { (get(e, $0) as String?) }.joined(separator: " ") } ?? ""
            guard sub == "AXSearchField" || lab.range(of: #"(?i)search|find|filter|address|url"#, options: .regularExpression) != nil else {
                return Outcome(ok: false, line: "Return could send or submit something there. That one's yours.", route: "refused")
            }
        }
        ensureFrontmost(app)
        key(code, flags: flags, pid: pid)
        return Outcome(ok: true, line: "Done.", route: "keys", did: "pressed \(norm) in \(app.localizedName ?? "the front app")")
    }

    private static func key(_ code: CGKeyCode, flags: CGEventFlags, pid: pid_t) {
        for down in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            ev.flags = flags
            post(ev, pid: pid)
        }
    }

    /// To the app itself when it's in front (the HID tap is the most reliable path); otherwise straight to its process.
    private static func post(_ ev: CGEvent, pid: pid_t) {
        if focusedPid() == pid { ev.post(tap: .cghidEventTap) } else { ev.postToPid(pid) }
    }

    private static func looksSecret(_ s: String) -> Bool {
        s.range(of: #"(?i)\b(password|passcode|passphrase|otp|cvv|api[ -]?key|secret|token)\b\s*(is|was|:|=)|\b(?:\d[ -]?){13,19}\b|\bsk-[A-Za-z0-9]{16,}|\bAKIA[0-9A-Z]{16}\b"#,
                options: .regularExpression) != nil
    }

    // MARK: - Windows

    static func switchWindow(_ title: String, app: NSRunningApplication?) -> Outcome {
        let want = full(title)
        var apps = app.map { [$0] } ?? NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if app == nil, let f = frontApp() { apps.sort { a, _ in a.processIdentifier == f.processIdentifier } }
        var best: (AXUIElement, NSRunningApplication, String, Double)?
        for a in apps {
            guard let wins: [AXUIElement] = get(axApp(a.processIdentifier, timeout: 0.3), kAXWindowsAttribute) else { continue }
            for w in wins {
                guard let t: String = get(w, kAXTitleAttribute), !t.isEmpty else { continue }
                let s = labelScore(t, want) > 0 ? labelScore(t, want) : (full(t).contains(want) ? 0.6 : 0)
                if s > (best?.3 ?? 0) { best = (w, a, t, s) }
            }
        }
        guard let (w, a, t, _) = best else { return Outcome(ok: false, line: "I can't see a \(title) window.", route: "window") }
        AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
        ensureFrontmost(a)
        return Outcome(ok: true, line: "Done.", route: "window", did: "raised \(a.localizedName ?? "") window '\(t)'")
    }

    // MARK: - Deep links: Settings, files, apps, scripts

    private static let panes: [(names: [String], id: String)] = [
        (["wi fi", "wifi", "wireless"], "com.apple.wifi-settings-extension"), (["bluetooth"], "com.apple.BluetoothSettings"),
        (["network"], "com.apple.Network-Settings.extension"), (["vpn"], "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension"),
        (["notifications", "notification"], "com.apple.Notifications-Settings.extension"), (["sound", "audio"], "com.apple.Sound-Settings.extension"),
        (["focus", "do not disturb"], "com.apple.Focus-Settings.extension"), (["screen time"], "com.apple.Screen-Time-Settings.extension"),
        (["general"], "com.apple.systempreferences.GeneralSettings"), (["about", "about this mac"], "com.apple.SystemProfiler.AboutExtension"),
        (["software update", "updates", "update"], "com.apple.Software-Update-Settings.extension"), (["storage"], "com.apple.settings.Storage"),
        (["appearance", "dark mode"], "com.apple.Appearance-Settings.extension"), (["accessibility"], "com.apple.Accessibility-Settings.extension"),
        (["control center", "control centre", "menu bar"], "com.apple.ControlCenter-Settings.extension"),
        (["siri", "apple intelligence"], "com.apple.Siri-Settings.extension"), (["spotlight"], "com.apple.Spotlight-Settings.extension"),
        (["privacy", "privacy and security", "security"], "com.apple.settings.PrivacySecurity.extension"),
        (["desktop and dock", "dock", "desktop", "mission control", "stage manager"], "com.apple.Desktop-Settings.extension"),
        (["displays", "display", "monitor", "night shift", "brightness"], "com.apple.Displays-Settings.extension"),
        (["wallpaper", "background"], "com.apple.Wallpaper-Settings.extension"), (["screen saver", "screensaver"], "com.apple.ScreenSaver-Settings.extension"),
        (["battery", "energy", "power"], "com.apple.Battery-Settings.extension"), (["lock screen"], "com.apple.Lock-Screen-Settings.extension"),
        (["touch id", "login password"], "com.apple.Touch-ID-Settings.extension"), (["users and groups", "users"], "com.apple.Users-Groups-Settings.extension"),
        (["internet accounts", "accounts"], "com.apple.Internet-Accounts-Settings.extension"), (["keyboard"], "com.apple.Keyboard-Settings.extension"),
        (["trackpad"], "com.apple.Trackpad-Settings.extension"), (["mouse"], "com.apple.Mouse-Settings.extension"),
        (["printers", "printers and scanners", "printer"], "com.apple.Print-Scan-Settings.extension"),
        (["date and time", "time", "clock"], "com.apple.Date-Time-Settings.extension"), (["sharing", "airdrop"], "com.apple.Sharing-Settings.extension"),
        (["login items", "startup items"], "com.apple.LoginItems-Settings.extension"), (["language and region", "language", "region"], "com.apple.Localization-Settings.extension"),
        (["time machine", "backup"], "com.apple.Time-Machine-Settings.extension"), (["game center"], "com.apple.Game-Center-Settings.extension"),
        (["microphone"], "com.apple.settings.PrivacySecurity.extension?Privacy_Microphone"),
        (["camera"], "com.apple.settings.PrivacySecurity.extension?Privacy_Camera"),
        (["screen recording"], "com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture"),
        (["full disk access"], "com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"),
        (["accessibility permissions", "accessibility access"], "com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"),
    ]

    /// "bluetooth settings", "open the sound preferences", "settings for displays" → the pane's name.
    static func settingsPane(in lower: String) -> String? {
        let s = full(lower)
        guard let g = groups(#"^(?:(?:open|show|go to|take me to|bring up) )?(?:the |my )?(?:(?:system )?(?:settings|preferences|prefs) (?:for|to|on) (?:the )?(.+?)|(.+?) (?:settings|preferences|prefs|pane|panel))$"#, s) else { return nil }
        let name = (g[1].isEmpty ? g[2] : g[1]).replacingOccurrences(of: " & ", with: " and ")
        return panes.first(where: { $0.names.contains(name) }).map { $0.names[0] }
    }

    static func openSettings(_ pane: String) -> Outcome {
        guard let p = panes.first(where: { $0.names.contains(pane) }), let url = URL(string: "x-apple.systempreferences:" + p.id) else {
            return Outcome(ok: false, line: "I don't know a \(pane) settings pane.", route: "settings")
        }
        guard NSWorkspace.shared.open(url) else { return Outcome(ok: false, line: "Settings didn't open.", route: "settings") }
        return Outcome(ok: true, line: "Opening \(pane.capitalized) settings.", route: "settings", did: "opened \(url.absoluteString)")
    }

    static func resolveFile(_ raw: String) -> URL? {
        let s = unquote(raw.trimmingCharacters(in: .whitespaces))
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let folders = ["downloads": "Downloads", "desktop": "Desktop", "documents": "Documents", "home": "", "home folder": "",
                       "applications": "/Applications", "pictures": "Pictures", "movies": "Movies", "music folder": "Music"]
        if let f = folders[s.lowercased().replacingOccurrences(of: " folder", with: "")] ?? folders[s.lowercased()] {
            return URL(fileURLWithPath: f.hasPrefix("/") ? f : home + "/" + f)
        }
        let expanded = NSString(string: s).expandingTildeInPath
        if expanded.hasPrefix("/"), fm.fileExists(atPath: expanded) { return URL(fileURLWithPath: expanded) }
        // A file name with an extension: look in the usual places (two levels deep), newest first.
        guard s.range(of: #"\.[A-Za-z0-9]{1,5}$"#, options: .regularExpression) != nil, !s.contains("://"), s.count <= 120 else { return nil }
        let want = s.lowercased()
        var found: [(URL, Date)] = []
        for dir in ["Desktop", "Documents", "Downloads"].map({ home + "/" + $0 }) {
            guard let e = fm.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.contentModificationDateKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            var seen = 0
            for case let u as URL in e {
                seen += 1
                if e.level > 2 { e.skipDescendants() }
                if seen > 5000 { break }
                if u.lastPathComponent.lowercased() == want {
                    found.append((u, (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast))
                }
            }
        }
        return found.max { $0.1 < $1.1 }?.0
    }

    static func openFile(_ url: URL, app: String?, reveal: Bool) -> Outcome {
        if reveal {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return Outcome(ok: true, line: "It's in Finder.", route: "open", did: "revealed \(url.path)")
        }
        var args = [url.path]
        var appLabel = ""
        if let a = app {
            guard let ref = findApp(a), let u = ref.url else { return Outcome(ok: false, line: "I couldn't find an app called \(a).", route: "open") }
            args = ["-a", u.path, url.path]; appLabel = " in \(ref.name)"
        }
        let r = shell("/usr/bin/open", args, timeout: 10)
        guard r.code == 0 else { return Outcome(ok: false, line: "That didn't open.", route: "open", did: r.out) }
        return Outcome(ok: true, line: "Opening \(url.lastPathComponent)\(appLabel).", route: "open", did: "opened \(url.path)\(appLabel)")
    }

    private static func launchOnly(_ ref: AppRef) -> Outcome {
        guard bringForward(ref) != nil else { return Outcome(ok: false, line: "\(ref.name) didn't open.", route: "open") }
        return Outcome(ok: true, line: "\(ref.name)'s up.", route: "open", did: "opened \(ref.name)")
    }

    static func mailDraft(to: String, subject: String, body: String) -> Outcome {
        let s = """
        tell application "Mail"
            set m to make new outgoing message with properties {visible:true, subject:\(asq(subject)), content:\(asq(body))}
            tell m to make new to recipient at end of to recipients with properties {address:\(asq(to))}
            activate
        end tell
        """
        let r = shell("/usr/bin/osascript", ["-e", s], timeout: 15)
        guard r.code == 0 else { return Outcome(ok: false, line: "Mail didn't make the draft.", route: "script", did: r.out) }
        return Outcome(ok: true, line: "The draft to \(to) is open in Mail. It's yours to send.", route: "script", did: "Mail draft to \(to) (not sent)")
    }

    static func playMusic(_ what: String) -> Outcome {
        let s = """
        tell application "Music"
            try
                play playlist \(asq(what))
                return "playlist"
            end try
            set hits to (every track of library playlist 1 whose name contains \(asq(what)))
            if hits is {} then return "none"
            play item 1 of hits
            return "track"
        end tell
        """
        let r = shell("/usr/bin/osascript", ["-e", s], timeout: 15)
        guard r.code == 0, r.out != "none" else { return Outcome(ok: false, line: "I couldn't find \(what) in Music.", route: "script") }
        return Outcome(ok: true, line: "Playing \(what).", route: "script", did: "Music: \(r.out) \(what)")
    }

    // MARK: - What's on screen, as text (instead of a screenshot)

    /// Front window controls plus the menu commands: a cheap "see" for Claude.
    static func describe(app: NSRunningApplication, menus: Bool = true, grep: String? = nil) -> String {
        if let b = app.bundleIdentifier, sensitiveBundles.contains(where: { b.hasPrefix($0) }) { return "That's a password app. I won't read it." }
        if screenLocked() { return "Your Mac is locked." }
        var out: [String] = []
        let pid = app.processIdentifier
        let a = axApp(pid, timeout: 0.5)
        let win: AXUIElement? = get(a, kAXFocusedWindowAttribute)
        out.append("\(app.localizedName ?? "?") — window: \(win.flatMap { get($0, kAXTitleAttribute) as String? } ?? "none")")
        if let win {
            var queue: [(AXUIElement, Int)] = [(win, 0)]
            var head = 0
            var lines: [String] = []
            var seen = Set<String>()
            let deadline = Date().addingTimeInterval(0.8)
            let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue",
                         kAXChildrenAttribute, kAXEnabledAttribute, kAXFocusedAttribute] as [String]
            while head < queue.count, head < 4000, Date() < deadline, lines.count < 150 {
                let (el, depth) = queue[head]; head += 1
                let v = batch(el, names)
                let role = v[0] as? String ?? "", sub = v[1] as? String ?? ""
                if role == "AXMenuBar" || role == "AXMenu" { continue }
                if pressRoles.contains(role) || sub == "AXSearchField" || role == "AXStaticText" && depth < 12 {
                    var label = [v[2], v[3], v[4]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
                    if label.isEmpty, ["AXStaticText", "AXRadioButton", "AXCell"].contains(role), let val: String = get(el, kAXValueAttribute) { label = val }
                    label = String(label.replacingOccurrences(of: "\n", with: " ").prefix(70))
                    let kind = sub == "AXSearchField" ? "search" : sub == "AXSecureTextField" ? "password" : String(role.dropFirst(2)).lowercased()
                    let flags = ((v[6] as? Bool) == false ? " (disabled)" : "") + ((v[7] as? Bool) == true ? " (focused)" : "")
                    let line = "\(kind): \(label)\(flags)"
                    if !label.isEmpty || textRoles.contains(role), seen.insert(line).inserted,
                       grep.map({ line.lowercased().contains($0.lowercased()) }) ?? true, !(role == "AXStaticText" && label.count < 2) {
                        lines.append(line)
                    }
                }
                if depth < 40, let kids = v[5] as? [AXUIElement] { for k in kids.prefix(250) { queue.append((k, depth + 1)) } }
            }
            out.append("Controls (\(lines.count)):")
            out += lines.map { "  " + $0 }
        }
        if menus {
            let items = menuItems(app).items.filter { !voiceSkipMenus.contains($0.path[0]) || $0.path[0] == "Window" && $0.path.count == 2 && !$0.key.isEmpty }
            let shown = items.filter { it in grep.map { g in pretty(it).lowercased().contains(g.lowercased()) } ?? true }
            out.append("Menu commands (\(shown.count)):")
            out += shown.prefix(220).map { "  " + pretty($0) }
        }
        return out.joined(separator: "\n")
    }

    // MARK: - Apps

    struct AppRef { var name: String; var url: URL?; var running: NSRunningApplication? }

    private static let aliases: [String: String] = [
        "settings": "System Settings", "system preferences": "System Settings", "preferences": "System Settings",
        "teams": "Microsoft Teams", "outlook": "Microsoft Outlook", "word": "Microsoft Word", "excel": "Microsoft Excel",
        "powerpoint": "Microsoft PowerPoint", "chrome": "Google Chrome", "vs code": "Visual Studio Code", "vscode": "Visual Studio Code",
    ]

    static let installed: [String: URL] = {
        var d: [String: URL] = ["finder": URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                    NSHomeDirectory() + "/Applications"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") {
                d[String(f.dropLast(4)).lowercased()] = URL(fileURLWithPath: dir + "/" + f)
            }
        }
        return d
    }()

    static func findApp(_ raw: String) -> AppRef? {
        var n = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        n = n.replacingOccurrences(of: #"^(the|my) |( app)$"#, with: "", options: .regularExpression)
        guard n.count >= 2, n.split(separator: " ").count <= 4 else { return nil }
        n = aliases[n]?.lowercased() ?? n
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let r = running.first(where: { ($0.localizedName ?? "").lowercased() == n }) {
            return AppRef(name: r.localizedName ?? raw, url: r.bundleURL, running: r)
        }
        if let u = installed[n] { return AppRef(name: u.deletingPathExtension().lastPathComponent, url: u, running: nil) }
        guard n.count >= 3 else { return nil }
        let prefix = installed.filter { $0.key.hasPrefix(n + " ") || $0.key.hasPrefix(n) && n.count >= 4 }.min { $0.key.count < $1.key.count }
        let word = installed.filter { $0.key.split(separator: " ").contains(Substring(n)) }.min { $0.key.count < $1.key.count }
        if let (_, u) = prefix ?? word { return AppRef(name: u.deletingPathExtension().lastPathComponent, url: u, running: nil) }
        if let r = running.first(where: { ($0.localizedName ?? "").lowercased().hasPrefix(n) }) {
            return AppRef(name: r.localizedName ?? raw, url: r.bundleURL, running: r)
        }
        return nil
    }

    static func findAppByBundle(_ id: String) -> AppRef? {
        if let r = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            return AppRef(name: r.localizedName ?? id, url: r.bundleURL, running: r)
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { AppRef(name: $0.deletingPathExtension().lastPathComponent, url: $0, running: nil) }
    }

    static func runningApp(_ ref: AppRef) -> NSRunningApplication? {
        if let r = ref.running, !r.isTerminated { return r }
        guard let id = ref.url.flatMap({ Bundle(url: $0)?.bundleIdentifier }) else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first
    }

    /// Running and in front; launched if needed (bounded by the app's own start-up, ≤ 10 s).
    static func bringForward(_ ref: AppRef) -> NSRunningApplication? {
        if let r = runningApp(ref) { ensureFrontmost(r); return r }
        guard let url = ref.url, let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        _ = shell("/usr/bin/open", ["-a", url.path], timeout: 10)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let r = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                let a = axApp(r.processIdentifier, timeout: 0.3)
                if let bar: AXUIElement = get(a, kAXMenuBarAttribute), let k: [AXUIElement] = get(bar, kAXChildrenAttribute), k.count > 1 {
                    ensureFrontmost(r)
                    return r
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first
    }

    static func ensureFrontmost(_ app: NSRunningApplication) {
        guard focusedPid() != app.processIdentifier, !screenLocked() else { return }
        // AX "frontmost" is instant for most apps; some (Notes) ignore it, so LaunchServices is the fallback.
        AXUIElementSetAttributeValue(axApp(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if waitFront(app.processIdentifier, 0.3) { return }
        if let id = app.bundleIdentifier { _ = shell("/usr/bin/open", ["-b", id], timeout: 5) } else { app.activate() }
        _ = waitFront(app.processIdentifier, 0.6)
    }

    private static func waitFront(_ pid: pid_t, _ seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if focusedPid() == pid { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))   // lets NSWorkspace see the switch in a CLI
        } while Date() < deadline
        return focusedPid() == pid
    }

    static func frontApp() -> NSRunningApplication? {
        if let pid = focusedPid(), let r = NSRunningApplication(processIdentifier: pid) { return r }
        return NSWorkspace.shared.frontmostApplication
    }

    static func focusedPid() -> pid_t? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.3)
        if let a: AXUIElement = get(sys, kAXFocusedApplicationAttribute) {
            var pid: pid_t = 0
            if AXUIElementGetPid(a, &pid) == .success { return pid }
        }
        // Some processes get nothing from the system-wide element; NSWorkspace knows (kept current by a run loop).
        return NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    // MARK: - Safety

    static let sensitiveBundles = ["com.1password", "com.agilebits", "com.apple.keychainaccess", "com.apple.Passwords",
                                   "com.bitwarden", "com.lastpass", "com.dashlane", "org.keepassxc"]

    /// Never pressed by Jarvis: only pointed at (shared with ScreenPointer).
    static func isRisky(_ s: String) -> Bool {
        s.lowercased().range(of: #"\b(send|delete|remove|trash|submit|post|pay|buy|purchase|order|checkout|leave|end call|end meeting|hang ?up|accept|decline|share|publish|merge|approve|reject|sign ?out|log ?out|discard|don'?t save|revert|archive|unsubscribe|transfer|confirm|ok|yes|allow|install|restart|shut ?down|erase|empty|bin|clear history|reply all|forward|invite|deploy|release|reset|revoke|cancel subscription|quit|force quit|uninstall|format|wipe|block|report|lock screen)\b"#,
                                  options: .regularExpression) != nil
    }

    /// Written by the app when a screen share starts or stops (jarvis-act refuses while one is on).
    static func noteSharing(_ on: Bool) {
        let path = stateDir + "/sharing"
        if on {
            try? FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
            try? "1 \(ProcessInfo.processInfo.processIdentifier)".write(toFile: path, atomically: true, encoding: .utf8)
        } else { try? FileManager.default.removeItem(atPath: path) }
    }

    static func sharingActive() -> Bool {
        guard let s = try? String(contentsOfFile: stateDir + "/sharing", encoding: .utf8) else { return false }
        let parts = s.split(separator: " ")
        guard parts.first == "1", parts.count > 1, let pid = pid_t(parts[1]) else { return false }
        return kill(pid, 0) == 0     // a crashed app's stale flag doesn't block forever
    }

    static func screenLocked() -> Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private static func pointAt(_ r: CGRect) {
        CGWarpMouseCursorPosition(CGPoint(x: r.midX, y: r.midY))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    private static func click(_ p: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(30_000)
        }
    }

    // MARK: - Text helpers

    static func clean(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: #"(?i)^(hey |ok |okay )?jarvis[,!.]?\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)^(please |can you |could you |would you |go ahead and |just )+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\s+(please|for me|now|thanks)$"#, with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// "export as PDF in Safari" → ("export as PDF", "Safari") when the tail names an installed app.
    static func splitApp(_ req: String) -> (String, String)? {
        if let g = groups(#"^in (.{2,30}?),\s*(.+)$"#, req), findApp(g[1]) != nil { return (g[2], g[1]) }
        // The shortest tail after a preposition that names an app: "zoom in in Safari", "new note in the Notes app".
        let w = req.split(separator: " ").map(String.init)
        let preps: Set<String> = ["in", "on", "using", "inside", "within"]
        for n in 1...4 where w.count > n + 1 {
            guard preps.contains(w[w.count - n - 1].lowercased()) else { continue }
            let app = w.suffix(n).joined(separator: " ")
            if findApp(app) != nil { return (w.prefix(w.count - n - 1).joined(separator: " "), app) }
        }
        return nil
    }

    private static func stripVerb(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?i)^(use|choose|select|click( on)?|hit|press|run|do|pick|tap)\s+(the\s+)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+(menu item|menu command|command|option|item)$"#, with: "", options: .regularExpression)
    }

    /// Lower-case words only ("Export as PDF…" → "export as pdf").
    static func full(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static let stop: Set<String> = ["the", "a", "an", "as", "to", "of", "for", "in", "on", "with", "and", "or", "my", "this",
                                            "that", "it", "please", "menu", "item", "option", "command", "from", "current", "selected"]
    private static let canon: [String: String] = ["preferences": "settings", "prefs": "settings", "incognito": "private",
                                                  "fullscreen": "fullscreen", "e": "", "mail": "email",
                                                  "bin": "trash", "wastebasket": "trash", "favourites": "favorites"]

    /// Content words, with a few synonyms folded ("side bar" = "sidebar", "preferences" = "settings").
    static func content(_ s: String) -> [String] {
        let f = " " + full(s) + " "
        let joined = f.replacingOccurrences(of: " side bar ", with: " sidebar ").replacingOccurrences(of: " full screen ", with: " fullscreen ")
            .replacingOccurrences(of: " tool bar ", with: " toolbar ").replacingOccurrences(of: " status bar ", with: " statusbar ")
            .replacingOccurrences(of: " tab bar ", with: " tabbar ")
        return joined.split(separator: " ").map { canon[String($0)] ?? String($0) }.filter { !$0.isEmpty && !stop.contains($0) }
    }

    static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        for (o, c) in [("\"", "\""), ("“", "”"), ("'", "'"), ("‘", "’")] where t.count >= 2 && t.hasPrefix(o) && t.hasSuffix(c) {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    static func groups(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }

    private static func asq(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
    private static func safe(_ s: String) -> String { s.replacingOccurrences(of: #"[^A-Za-z0-9._-]"#, with: "_", options: .regularExpression) }

    // MARK: - AX and process helpers

    static var stateDir: String { NSHomeDirectory() + "/.jarvis/state" }
    static var cacheDir: String { NSHomeDirectory() + "/.jarvis/cache/menus" }

    static func axApp(_ pid: pid_t, timeout: Float = 0.5) -> AXUIElement {
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, timeout)
        return a
    }

    static func get<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v else { return nil }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            return (v as! AXUIElement) as? T
        }
        return v as? T
    }

    /// Several attributes in one round trip; nil where the element doesn't have one.
    static func batch(_ el: AXUIElement, _ names: [String]) -> [AnyObject?] {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out) == .success,
              let arr = out as? [AnyObject], arr.count == names.count else { return names.map { _ in nil } }
        return arr.map { v in
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
            return v
        }
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let pv: AXValue = get(el, kAXPositionAttribute), let sv: AXValue = get(el, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(pv, .cgPoint, &p), AXValueGetValue(sv, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func shell(_ path: String, _ args: [String], timeout: TimeInterval) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (127, "\(error)") }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning, Date() < deadline { usleep(10_000) }
        if p.isRunning { p.terminate(); return (124, "timed out") }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// One line per action in ~/.jarvis/actions.log (never what was typed).
    static func log(_ line: String) {
        let path = NSHomeDirectory() + "/.jarvis/actions.log"
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let s = "\(f.string(from: Date()))  hands: \(line)\n"
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close()
        }
    }
}
