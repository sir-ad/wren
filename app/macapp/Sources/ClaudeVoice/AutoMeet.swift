// AutoMeet — joins your Teams meetings muted with the camera off, leaves them when they're over, and answers
// "Alex, can you hear me?" in the meeting chat when you've only just stepped away.
//
// What it may do, as the user decided on 2026-11-23:
// • Join: a minute before a Teams meeting on today's calendar, the notch asks "Join <title> muted, camera off?"
//   (card button, or say "join it"). "Auto for this one" / "auto for today" / away mode skip the asking.
//   Mic and camera are switched off on the join screen and checked again once in: if Jarvis can't confirm the
//   mic is muted, it doesn't stay in the call. It never joins while you're already in a call.
// • Leave: once the calendar end has passed and the call has been quiet for a while, the notch asks "Leave?"
//   and leaves after 60 s unless you say no. Away mode leaves without asking.
// • Reply: when someone asks you by name whether you can hear them or see their screen, and you were at the
//   Mac in the last 10 minutes but not the last 45 s, Jarvis types "Yes, I can, thanks" in the meeting chat,
//   only if it's true (their voice is reaching this Mac; for "see", someone really is sharing) and Jev agrees
//   that's what was asked. At the Mac: you answer. Away longer, locked, or Jev unavailable: no reply, just a note.
// • Away mode (you confirm it before leaving): join, record, take notes, leave. It says nothing in your name.
//
// Teams is driven through Accessibility (its web UI names every button and reports toggle state), never by
// blind key presses, so a mic is never toggled without first reading whether it's on.

import AppKit
import ApplicationServices

// MARK: - Presence

enum Presence {
    /// Seconds since the last keyboard, mouse or trackpad input anywhere in this session.
    static func idleSeconds() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}

// MARK: - Teams through Accessibility

enum TeamsCall {
    static let bundleID = "com.microsoft.teams2"

    struct Node {
        let el: AXUIElement
        let role: String
        let name: String       // title + description, lower-cased
        let value: Int?        // toggles: 1 on, 0 off
    }

    private static func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
        var v: AnyObject?
        AXUIElementCopyAttributeValue(e, a as CFString, &v)
        return v
    }

    static var app: NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first }

    static func windows() -> [AXUIElement] {
        guard let app else { return [] }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        return (attr(ax, "AXWindows") as? [AXUIElement]) ?? []
    }

    /// Controls in the CALL's window only: the window that has the Leave button. Teams' main window is a separate
    /// window that may show any chat (a 49-person group chat was open during the first test, 2026-11-23 15:01), so
    /// nothing in a call is ever looked for, pressed or typed outside this window. [] = not in a call.
    static func callNodes(text: Bool = false) -> [Node] {
        for w in windows() {
            let ns = nodes(in: [w], text: text, limit: text ? 9000 : 6000)
            if find(#"^(leave|hang up)\b"#, in: ns, roles: ["AXButton", "AXMenuButton"]) != nil { return ns }
        }
        return []
    }

    /// Controls (and, with `text`, labels) in every Teams window, or in `in`. Blocking; call off the main thread.
    static func nodes(in only: [AXUIElement]? = nil, text: Bool = false, limit: Int = 6000) -> [Node] {
        let controls: Set<String> = ["AXButton", "AXCheckBox", "AXSwitch", "AXMenuButton", "AXPopUpButton", "AXRadioButton",
                                     "AXTextArea", "AXTextField", "AXMenuItem"]
        var out: [Node] = [], seen = 0
        func walk(_ e: AXUIElement, _ depth: Int) {
            seen += 1
            guard seen < limit, depth < 70 else { return }
            let role = attr(e, "AXRole") as? String ?? ""
            if controls.contains(role) || (text && (role == "AXStaticText" || role == "AXHeading")) {
                let name = [attr(e, "AXTitle") as? String, attr(e, "AXDescription") as? String,
                            role == "AXStaticText" ? attr(e, "AXValue") as? String : nil]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " | ").lowercased()
                let v = (attr(e, "AXValue") as? NSNumber)?.intValue
                out.append(Node(el: e, role: role, name: name, value: role == "AXStaticText" ? nil : v))
            }
            for c in (attr(e, "AXChildren") as? [AXUIElement]) ?? [] { walk(c, depth + 1) }
        }
        for w in only ?? windows() { walk(w, 0) }
        return out
    }

    /// A device toggle: a checkbox or switch that reports on/off, else a button whose label says what it does
    /// ("Unmute", "Turn camera on"). Never a "settings" or "options" button next to it.
    static func toggle(_ pattern: String, in ns: [Node]) -> Node? {
        let named = ns.filter { $0.name.range(of: pattern, options: .regularExpression) != nil
                                && $0.name.range(of: #"settings|options|device|more|effects|background"#, options: .regularExpression) == nil }
        return named.first { ["AXCheckBox", "AXSwitch"].contains($0.role) && $0.value != nil }
            ?? named.first { $0.role == "AXButton" && $0.name.range(of: #"\b(unmute|mute|turn (the )?(camera|video) (on|off))\b"#, options: .regularExpression) != nil }
    }

    static func find(_ pattern: String, in ns: [Node], roles: Set<String>? = nil) -> Node? {
        ns.first { n in (roles == nil || roles!.contains(n.role)) && n.name.range(of: pattern, options: .regularExpression) != nil }
    }

    @discardableResult
    static func press(_ n: Node) -> Bool { AXUIElementPerformAction(n.el, kAXPressAction as CFString) == .success }

    /// Waits until `pattern` names a control (polling every 0.5 s), or gives up.
    static func wait(for pattern: String, seconds: Double) -> Node? {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let n = find(pattern, in: nodes()) { return n }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    // Labels: Teams names toggles by device ("Camera", "Microphone", "Mic") and reports on/off as the value;
    // in-call it may instead say what pressing does ("Unmute", "Turn camera on"). Both forms are read.
    static let micPattern = #"^(mic|microphone|mute|unmute)\b|\b(mic|microphone)\b"#
    static let camPattern = #"^(camera|video)\b|\b(turn (the )?camera (on|off)|camera)\b"#

    /// true = off, false = on, nil = can't tell.
    static func isOff(_ n: Node, device: String) -> Bool? {
        if n.name.contains("unmute") || n.name.contains("turn \(device) on") || n.name.contains("\(device) off") { return true }
        if n.name.hasPrefix("mute") || n.name.contains("turn \(device) off") || n.name.contains("\(device) on") { return false }
        if let v = n.value { return v == 0 }
        return nil
    }

    enum JoinResult: Equatable { case joined, failed(String) }

    /// Opens the meeting, switches mic and camera off on the join screen, joins, and checks again inside.
    /// Blocking (up to ~60 s); call off the main thread.
    /// Opens the join screen and switches mic and camera off, reading both back. Returns the Join button, or why
    /// not. Never joins. Blocking; safe on any thread.
    static func prepareJoin(_ link: String) -> (joinNow: Node?, failure: String?) {
        guard app != nil, let url = deepLink(link) else { return (nil, "Teams isn't running or the link is odd") }
        func onMain(_ f: @escaping () -> Void) { if Thread.isMainThread { f() } else { DispatchQueue.main.sync(execute: f) } }
        onMain { _ = NSWorkspace.shared.open(url) }
        var found = wait(for: #"^join now\b"#, seconds: 20)
        // Short /meet/ links may not open from msteams:; hand Teams the https link itself (not a browser).
        if found == nil, let https = URL(string: link), let teams = app?.bundleURL {
            onMain { NSWorkspace.shared.open([https], withApplicationAt: teams, configuration: NSWorkspace.OpenConfiguration()) }
            found = wait(for: #"^join now\b"#, seconds: 20)
        }
        guard let joinNow = found else { return (nil, "the Teams join screen didn't appear") }
        var ns = nodes()
        for (pattern, device) in [(micPattern, "mic"), (camPattern, "camera")] {
            guard let t = toggle(pattern, in: ns) else { return (nil, "couldn't find the \(device) switch") }
            if isOff(t, device: device) == false { press(t); Thread.sleep(forTimeInterval: 0.6) }
        }
        ns = nodes()
        guard let mic = toggle(micPattern, in: ns), isOff(mic, device: "mic") == true,
              let cam = toggle(camPattern, in: ns), isOff(cam, device: "camera") == true else {
            return (nil, "couldn't confirm mic and camera were off, so I didn't join")
        }
        return (find(#"^join now\b"#, in: ns) ?? joinNow, nil)
    }

    /// `ClaudeVoice --automeet-probe <teams link>`: the join screen, devices off, what Jarvis can read. Never joins.
    static func probe(_ link: String) -> String {
        let r = prepareJoin(link)
        let ns = nodes()
        let lines = ns.filter { $0.name.range(of: #"mic|microphone|camera|video|join|audio|speaker"#, options: .regularExpression) != nil }
            .prefix(25).map { "  \($0.role) «\($0.name.prefix(80))»\($0.value.map { " = \($0)" } ?? "")" }
        let mic = toggle(micPattern, in: ns), cam = toggle(camPattern, in: ns)
        return (["result: " + (r.failure ?? "ready to join (not joining)"),
                 "mic: \(mic.map { "«\($0.name.prefix(50))» off=\(isOff($0, device: "mic").map(String.init) ?? "?")" } ?? "not found")",
                 "camera: \(cam.map { "«\($0.name.prefix(50))» off=\(isOff($0, device: "camera").map(String.init) ?? "?")" } ?? "not found")",
                 "controls:"] + lines).joined(separator: "\n")
    }

    /// Opens the meeting, switches mic and camera off on the join screen, joins, and checks again inside: if the mic
    /// can't be read as muted, it leaves at once. Blocking (up to ~90 s); call off the main thread.
    static func join(_ link: String) -> JoinResult {
        let prep = prepareJoin(link)
        guard let joinNow = prep.joinNow else { return .failed(prep.failure ?? "the join screen wasn't ready") }
        press(joinNow)
        guard wait(for: #"^(leave|hang up)\b"#, seconds: 30) != nil else { return .failed("Teams didn't get into the call") }
        // Inside: the mic must read as muted, or Jarvis leaves at once (never an unattended live mic).
        Thread.sleep(forTimeInterval: 1.5)
        if micMuted() != true {
            if let m = toggle(micPattern, in: callNodes()), isOff(m, device: "mic") == false { press(m) }
            Thread.sleep(forTimeInterval: 0.8)
            if micMuted() != true {
                _ = leave()
                return .failed("couldn't confirm the mic was muted inside the call, so I left")
            }
        }
        if let c = toggle(camPattern, in: callNodes()), isOff(c, device: "camera") == false { press(c) }
        return .joined
    }

    static func micMuted() -> Bool? {
        guard let m = toggle(micPattern, in: callNodes()) else { return nil }
        return isOff(m, device: "mic")
    }

    /// Presses Leave (never "End meeting"). true once the call controls are gone.
    static func leave() -> Bool {
        guard let b = find(#"^(leave|hang up)\b"#, in: callNodes(), roles: ["AXButton", "AXMenuButton"]) else { return false }
        press(b)
        Thread.sleep(forTimeInterval: 1.0)
        // Organisers may get a menu: Leave vs End meeting. Only ever Leave.
        if let l = find(#"^leave( meeting)?$"#, in: callNodes(), roles: ["AXMenuItem", "AXButton"]) { press(l); Thread.sleep(forTimeInterval: 1.0) }
        return callNodes().isEmpty
    }

    /// Teams' join screen is up (it opens the mic for a preview) and no call is: not a meeting yet.
    static var onJoinScreenOnly: Bool {
        let ns = nodes()
        return find(#"^join now\b"#, in: ns, roles: ["AXButton"]) != nil
            && find(#"^(leave|hang up)\b"#, in: ns, roles: ["AXButton", "AXMenuButton"]) == nil
    }

    static var inCall: Bool { !callNodes().isEmpty }

    /// Teams shows this on the stage while you're the only one in the call.
    static func showsAlone() -> Bool {
        find(#"waiting for others|others to join|no one else|nobody else|you'?re the only one|only one here"#,
             in: callNodes(text: true).filter { $0.role == "AXStaticText" || $0.role == "AXHeading" }) != nil
    }

    /// Every piece of text in every Teams window (messages, toasts, the meeting chat), for spotting NEW messages.
    static func texts() -> Set<String> {
        Set(nodes(text: true, limit: 12000).filter { $0.role == "AXStaticText" }
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { (6...400).contains($0.count) })
    }

    /// Someone's screen is being shown in the call (Teams offers "Request control" or names the presenter).
    static func someoneSharing() -> Bool {
        return find(#"request control|is presenting|is sharing|stop viewing|presenter view|shared content"#, in: callNodes(text: true)) != nil
    }

    /// Types `text` into the meeting chat and sends it. The compose box must hold the focus before anything is
    /// pasted; the clipboard is restored afterwards. Blocking.
    static func sendChat(_ text: String) -> Bool {
        guard let app else { return false }
        // The meeting's own chat, in the call's window: open its Chat pane if it's closed.
        var ns = callNodes()
        guard !ns.isEmpty else { return false }
        if find(#"type a (new )?message"#, in: ns, roles: ["AXTextArea", "AXTextField"]) == nil,
           let chat = find(#"^(chat|show conversation|open chat)\b"#, in: ns, roles: ["AXCheckBox", "AXButton"]) {
            press(chat); Thread.sleep(forTimeInterval: 1.5); ns = callNodes()
        }
        guard let box = find(#"type a (new )?message"#, in: ns, roles: ["AXTextArea", "AXTextField"]) else { return false }
        DispatchQueue.main.sync { _ = app.activate() }
        Thread.sleep(forTimeInterval: 0.4)
        AXUIElementSetAttributeValue(box.el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.3)
        var focused: AnyObject?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedUIElementAttribute as CFString, &focused)
        guard let f = focused, CFEqual(f, box.el) else { return false }
        let pb = NSPasteboard.general
        let saved = pb.string(forType: .string)
        pb.clearContents(); pb.setString(text, forType: .string)
        func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
                e?.flags = flags
                e?.postToPid(app.processIdentifier)
            }
        }
        key(9, .maskCommand)              // ⌘V
        Thread.sleep(forTimeInterval: 0.4)
        key(36)                           // Return sends
        Thread.sleep(forTimeInterval: 0.4)
        pb.clearContents(); if let saved { pb.setString(saved, forType: .string) }
        return true
    }

    /// msteams: opens the Teams app straight to the join screen; the https link would go to a browser first.
    static func deepLink(_ link: String) -> URL? {
        guard let u = URL(string: link), u.scheme == "https",
              let host = u.host, host.hasSuffix("teams.microsoft.com") || host.hasSuffix("teams.live.com") else { return nil }
        let rest = link.replacingOccurrences(of: "https://\(host)", with: "")
        return URL(string: "msteams:" + rest)
    }
}

// MARK: - Scheduling, asking, away replies

final class AutoMeet {
    static let shared = AutoMeet()

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "autoMeet") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoMeet") }
    }
    /// Away mode / "auto for today": join and leave without asking until then.
    var autoUntil: Date? {
        get { (UserDefaults.standard.object(forKey: "autoMeet.until") as? Date).flatMap { $0 > Date() ? $0 : nil } }
        set { UserDefaults.standard.set(newValue, forKey: "autoMeet.until") }
    }
    var awayMode: Bool { UserDefaults.standard.bool(forKey: "autoMeet.away") && autoUntil != nil }

    // Hooks set by the app.
    var meetingActive: () -> Bool = { false }
    var screenLocked: () -> Bool = { false }
    var sharing: () -> Bool = { false }
    var moment: (String, String, String?) -> Void = { _, _, _ in }   // symbol, title, line
    var userName = (NSFullUserName().split(separator: " ").first.map(String.init) ?? NSUserName())

    private struct Meeting { let id: String; let title: String; let start: Date; let end: Date; let link: String }
    private var asked = Set<String>()           // meeting ids asked about (or auto-joined) today
    private var autoFor = Set<String>()         // "auto for this one"
    private var joinedByMe: Meeting?
    private var joinedAt: Date?
    private var textsAtJoin = Set<String>()       // Teams text when Jarvis joined: only messages after that count
    private var retryAt: [String: Date] = [:]     // meeting id → ask to join again from then ("joining in 5 min")
    private var watching = false
    private var pendingJoin: (card: String, m: Meeting, until: Date)?
    private var pendingLeave: (card: String, work: DispatchWorkItem)?
    private var leaveAsked = Set<String>()
    private var timer: Timer?
    private let work = DispatchQueue(label: "jarvis.automeet", qos: .userInitiated)
    private var busy = false
    var lastCallSound = Date.distantPast          // set from MeetingIntel's call audio

    func start() {
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 4
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Calendar

    private func todays() -> [Meeting] {
        let p = NSString(string: "~/.jarvis/preflight/agenda.json").expandingTildeInPath
        guard let d = FileManager.default.contents(atPath: p),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ms = obj["meetings"] as? [[String: Any]] else { return [] }
        let f = ISO8601DateFormatter()
        func date(_ v: Any?) -> Date? {
            guard var s = v as? String else { return nil }
            s = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
            return f.date(from: s)
        }
        return ms.compactMap { m in
            guard let s = date(m["start"]), let e = date(m["end"]), let link = m["join_url"] as? String, !link.isEmpty,
                  (m["isCancelled"] as? Bool) != true,
                  ((m["responseStatus"] as? String) ?? "").lowercased() != "declined",
                  Calendar.current.isDateInToday(s) else { return nil }
            return Meeting(id: (m["id"] as? String) ?? "\(s.timeIntervalSince1970)", title: (m["title"] as? String) ?? "Meeting",
                           start: s, end: e, link: link)
        }
    }

    // MARK: Tick (main thread, every 20 s)

    private func tick() {
        guard Self.enabled, !busy else { return }
        let now = Date()
        if !Calendar.current.isDateInToday(lastDay) { asked = []; autoFor = []; leaveAsked = []; retryAt = [:]; lastDay = now }
        // A meeting Jarvis left because they were running late: ask again once the delay is up.
        for (id, at) in retryAt where now >= at { retryAt[id] = nil; asked.remove(id); retryWindow[id] = at.addingTimeInterval(600) }
        watchEmptyCall(now)
        if let p = pendingJoin, now > p.until { removeCard(p.card); pendingJoin = nil }
        // Join: a minute before the start until 5 minutes after it.
        // One question at a time: two meetings at 15:00 get asked in turn (the second while it's still on).
        if !meetingActive(), joinedByMe == nil, pendingJoin == nil,
           let m = todays().first(where: { !asked.contains($0.id) && retryAt[$0.id] == nil
                                           && ((now >= $0.start.addingTimeInterval(-60) && now <= $0.start.addingTimeInterval(300))
                                               || now <= (retryWindow[$0.id] ?? .distantPast)) }) {
            asked.insert(m.id)
            if autoUntil != nil || autoFor.contains(m.id) { join(m, why: autoUntil != nil ? "auto mode" : "auto for this one") }
            else { askJoin(m) }
        }
        // Leave: past the calendar end and quiet. Without call audio to go by, only well past the end.
        let inCall = meetingActive() || joinedByMe != nil   // Teams may let go of a muted mic
        let quiet = lastCallSound == .distantPast ? false : now.timeIntervalSince(lastCallSound) > 90
        if inCall, pendingLeave == nil, let m = currentMeeting(now), !leaveAsked.contains(m.id),
           (now > m.end.addingTimeInterval(120) && quiet) || now > m.end.addingTimeInterval(900) {
            leaveAsked.insert(m.id)
            if autoUntil != nil || autoFor.contains(m.id) { leave(m, why: "it's over") } else { askLeave(m) }
        }
        // A call Jarvis joined that you left yourself.
        if joinedByMe != nil, !meetingActive(), !busy {
            work.async { let still = TeamsCall.inCall; DispatchQueue.main.async { if !still { self.joinedByMe = nil } } }
        }
    }
    private var lastDay = Date()
    private var retryWindow: [String: Date] = [:]

    // MARK: Empty call / "running late" (calls Jarvis joined for you)

    /// Nobody else joined within 5 minutes, or a new message says they're late while nobody's here: leave.
    /// "Nobody" = Teams says it's waiting for others, or not a sound from the call since joining.
    private func watchEmptyCall(_ now: Date) {
        guard let m = joinedByMe, let at = joinedAt, !watching, !busy, pendingLeave == nil else { return }
        watching = true
        let heardSomeone = lastCallSound > at
        let since = now.timeIntervalSince(at)
        let before = textsAtJoin
        work.async {
            let aloneText = TeamsCall.showsAlone()
            let alone = aloneText || !heardSomeone
            let fresh = TeamsCall.texts().subtracting(before)
            let lateRx = #"\b(\d{1,2}|five|ten|few|couple of)\s*(-\s*)?(min|mins|minutes)\b|\b(running|be|am|is|are|'?m|'?s|'?re)\s+(a bit\s+|little\s+)?late\b|\bdelay|\brunning behind\b|\bstart(ing)? late\b|\b(join(ing)?|be there|coming)\s+(in|after|shortly|soon|late)\b|\bpostpone|\breschedul|\bcancel+ed\b|\bgive (me|us) (a )?(few|\d+|five|ten)\b"#
            let late = fresh.filter { $0.range(of: lateRx, options: [.regularExpression, .caseInsensitive]) != nil }.prefix(4)
            var delay: (text: String, mins: Double)?
            if alone, !late.isEmpty {
                let msgs = Array(late).map { String($0.prefix(300)) }
                var qs: [String: [String: Any]] = [:]
                for i in msgs.indices {
                    qs["m\(i)"] = Jev.noul("Does `messages[\(i)]` say that the meeting `meeting` (or the people expected in it) will start or join later, are running late or delayed, or that it is postponed or cancelled?")
                }
                if let a = Jev.ask(state: ["meeting": m.title, "messages": msgs], questions: qs, timeout: 3, purpose: "meeting delay"),
                   let i = msgs.indices.first(where: { (a["m\($0)"]?.noul ?? 0) >= 0.7 }) {
                    delay = (msgs[i], Self.minutes(in: msgs[i]))
                }
            }
            DispatchQueue.main.async {
                self.watching = false
                guard self.joinedByMe?.id == m.id, !self.busy else { return }
                if let d = delay, d.text.range(of: #"postpone|reschedul|cancel"#, options: [.regularExpression, .caseInsensitive]) != nil {
                    jarvisLog("auto-meet: leaving \(m.title): a message says it's off or moved")
                    self.leave(m, why: "it's postponed or cancelled", note: "\"\(d.text.prefix(80))\"")
                } else if let d = delay {
                    let back = Date().addingTimeInterval(d.mins * 60)
                    self.retryAt[m.id] = back
                    let tf = DateFormatter(); tf.dateFormat = "HH:mm"
                    jarvisLog("auto-meet: leaving \(m.title): a message says they're late (\(Int(d.mins)) min)")
                    self.leave(m, why: "they're running late", note: "\"\(d.text.prefix(80))\". I'll ask you again at \(tf.string(from: back)).")
                } else if since >= 300, alone {
                    jarvisLog("auto-meet: leaving \(m.title): nobody else joined in 5 min (\(aloneText ? "Teams says waiting for others" : "no sound from the call"))")
                    self.leave(m, why: "nobody joined in 5 minutes", note: "Nobody else joined in 5 minutes.")
                } else if !alone || since >= 300 {
                    self.joinedAt = nil       // people are here (or it's settled): stop watching this call
                }
            }
        }
    }

    /// "joining in 10 mins" → 10; "few minutes" → 5; nothing → 5.
    static func minutes(in text: String) -> Double {
        let t = text.lowercased()
        if let r = t.range(of: #"\b(\d{1,2})\s*(-\s*)?(min|mins|minutes)\b"#, options: .regularExpression),
           let n = Double(t[r].prefix { $0.isNumber }) { return min(max(n, 2), 30) }
        if let r = t.range(of: #"\bgive (me|us) (\d{1,2})\b"#, options: .regularExpression),
           let n = Double(t[r].filter(\.isNumber)) { return min(max(n, 2), 30) }
        if t.contains("ten min") { return 10 }
        return 5
    }

    private func currentMeeting(_ now: Date) -> Meeting? {
        if let j = joinedByMe { return j }
        // The calendar meeting this call most likely is: started before now, the latest such.
        return todays().filter { $0.start <= now.addingTimeInterval(300) && $0.end > now.addingTimeInterval(-3600) }
            .max { $0.start < $1.start }
    }

    /// Same id for the same meeting across launches (String.hashValue changes every launch).
    static func stable(_ s: String) -> String {
        var h: UInt64 = 5381
        for b in s.utf8 { h = (h &* 33) ^ UInt64(b) }
        return String(h % 1_000_000_007)
    }

    // MARK: Asking (notch card + voice "join it")

    private func askJoin(_ m: Meeting) {
        let id = "meet-join-\(Self.stable(m.id))"
        pendingJoin = (id, m, Date().addingTimeInterval(min(600, max(120, m.start.addingTimeInterval(300).timeIntervalSinceNow))))
        addCard(id: id, title: "Join \(m.title)?", subtitle: "Mic and camera off. Say \"join it\", or \"auto for today\".", action: "Join muted")
        moment("video.slash", "\(m.title) is starting", "Join muted with the camera off? Say \"join it\".")
        jarvisLog("auto-meet: asked to join \(m.title)")
    }

    private func askLeave(_ m: Meeting) {
        let id = "meet-leave-\(Self.stable(m.id))"
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.pendingLeave?.card == id else { return }
            self.pendingLeave = nil; self.removeCard(id)
            self.leave(m, why: "no answer in 60 s")
        }
        pendingLeave = (id, w)
        addCard(id: id, title: "\(m.title) looks over. Leave?", subtitle: "Leaving in 60 s. Skip to stay.", action: "Leave now")
        moment("phone.down", "\(m.title) looks over", "Leaving in a minute. Say \"stay\" to stay.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: w)
        jarvisLog("auto-meet: asked to leave \(m.title)")
    }

    /// A notch card button. true = it was one of ours (validated against what Jarvis itself is asking).
    func cardAction(_ verb: String, id: String) -> Bool {
        if let p = pendingJoin, p.card == id {
            pendingJoin = nil; removeCard(id)
            if verb == "approve" { join(p.m, why: "you said yes") } else { jarvisLog("auto-meet: not joining \(p.m.title)") }
            return true
        }
        if let p = pendingLeave, p.card == id {
            p.work.cancel(); pendingLeave = nil; removeCard(id)
            if verb == "approve", let m = currentMeeting(Date()) { leave(m, why: "you said yes") }
            else { jarvisLog("auto-meet: staying in the call") }
            return true
        }
        return id.hasPrefix("meet-")     // a stale or forged meet- card: swallow it, never act on it
    }

    /// Voice: "join it", "auto for this one", "auto for today", "I'm stepping away, take over", "stay",
    /// "stop auto mode". nil = not about meetings.
    func voice(_ raw: String) -> String? {
        let t = raw.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if let p = pendingJoin, has(#"^(yes|yeah|sure|ok(ay)?)?,? ?(join( it| the (call|meeting))?|yes join)( please)?$"#) {
            pendingJoin = nil; removeCard(p.card); join(p.m, why: "you said so"); return "Joining \(p.m.title), muted, camera off."
        }
        if let p = pendingLeave, has(#"^(stay|don'?t leave|no,? stay|keep me in)"#) {
            p.work.cancel(); pendingLeave = nil; removeCard(p.card); return "Staying in."
        }
        if has(#"^(auto|automatic)(ally)? (join|mode)? ?(for )?(this|the next) (one|meeting|call)$"#) {
            let next = pendingJoin?.m ?? todays().filter { $0.end > Date() }.min { $0.start < $1.start }
            guard let m = next else { return "There's no Teams meeting left today." }
            autoFor.insert(m.id)
            if let p = pendingJoin, p.m.id == m.id { pendingJoin = nil; removeCard(p.card); join(m, why: "auto for this one") }
            return "Done. I'll join \(m.title) muted and leave when it's over."
        }
        if has(#"^(auto|automatic)(ally)? (join|mode|join and leave)? ?(for )?(the rest of )?today$"#) {
            autoUntil = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86_400 - 60)
            UserDefaults.standard.set(false, forKey: "autoMeet.away")
            if let p = pendingJoin { pendingJoin = nil; removeCard(p.card); join(p.m, why: "auto for today") }
            return "Auto for today: I'll join your Teams meetings muted with the camera off and leave when they're over."
        }
        if has(#"(i'?m |i am )(stepping|heading|going) (away|out)|take over (my (meetings|calls|work)|for me)|^take over$|away mode( on)?$"#),
           !has(#"\b(stop|end|off|cancel)\b"#) {
            pendingAway = Date().addingTimeInterval(60)
            return "Away mode until the end of today: I join, record and take notes, then leave. I won't say anything for you. Say \"confirm\" to start."
        }
        if let pa = pendingAway, Date() < pa, has(#"^(confirm|yes|yes confirm|confirmed|go ahead)$"#) {
            pendingAway = nil
            autoUntil = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86_400 - 60)
            UserDefaults.standard.set(true, forKey: "autoMeet.away")
            jarvisLog("auto-meet: away mode on until end of day")
            return "Away mode is on. See you later."
        }
        if has(#"(stop|end|cancel|turn off) (the )?(auto|away)( ?mode)?|i'?m back"#), autoUntil != nil {
            autoUntil = nil; UserDefaults.standard.set(false, forKey: "autoMeet.away"); autoFor = []
            return "Auto mode off. I'll ask before joining again."
        }
        return nil
    }
    private var pendingAway: Date?

    // MARK: Acting

    private func join(_ m: Meeting, why: String) {
        guard !busy, !meetingActive(), !sharing() else {
            jarvisLog("auto-meet: not joining \(m.title) (busy, already in a call, or sharing)"); return
        }
        busy = true
        jarvisLog("auto-meet: joining \(m.title) (\(why))")
        work.async {
            let r = TeamsCall.join(m.link)
            DispatchQueue.main.async {
                self.busy = false
                switch r {
                case .joined:
                    self.joinedByMe = m
                    self.joinedAt = Date()
                    self.work.async { let t = TeamsCall.texts(); DispatchQueue.main.async { self.textsAtJoin = t } }
                    jarvisLog("auto-meet: joined \(m.title), mic muted, camera off")
                    self.moment("video.slash.fill", "Joined \(m.title)", "Muted, camera off.")
                case .failed(let why):
                    jarvisLog("auto-meet: join failed for \(m.title): \(why)")
                    self.moment("exclamationmark.triangle", "Didn't join \(m.title)", why.prefix(1).uppercased() + why.dropFirst() + ".")
                }
            }
        }
    }

    private func leave(_ m: Meeting, why: String, note: String? = nil) {
        guard !busy else { return }
        busy = true
        work.async {
            let ok = TeamsCall.leave()
            DispatchQueue.main.async {
                self.busy = false
                jarvisLog("auto-meet: \(ok ? "left" : "couldn't leave") \(m.title) (\(why))")
                self.moment(ok ? "phone.down.fill" : "exclamationmark.triangle", ok ? "Left \(m.title)" : "Couldn't leave \(m.title)",
                            ok ? note : "The Leave button wasn't where I expected.")
                if ok { self.joinedByMe = nil; self.joinedAt = nil }
            }
        }
    }

    // MARK: "Alex, can you hear me?" (fed with the call's live captions)

    private var lastReply = Date.distantPast
    private var checking = false

    /// Live caption text of the call (cumulative for one caption session). Main thread.
    func heard(_ text: String) {
        guard Self.enabled, meetingActive() || joinedByMe != nil, !checking, Date().timeIntervalSince(lastReply) > 180 else { return }
        if text.count < triggeredAt { triggeredAt = 0 }                 // a new caption session
        guard text.count - triggeredAt >= 12 else { return }            // only words said since the last check
        let tail = String(text.suffix(min(220, text.count - triggeredAt))).lowercased()
        let name = NSRegularExpression.escapedPattern(for: userName.lowercased())
        guard tail.range(of: "\\b\(name)\\b", options: .regularExpression) != nil,
              tail.range(of: #"\b(can|could|are|r|do|did)\s+(you|u)\b[^.?!]{0,30}\b(hear|see|listen|audible|visible)\b|\b(audible|visible)\b\s*\?"#,
                         options: .regularExpression) != nil else { return }
        triggeredAt = text.count
        let aboutScreen = tail.range(of: #"\b(see|screen|visible|share|sharing)\b"#, options: .regularExpression) != nil
        checking = true
        let idle = Presence.idleSeconds(), locked = screenLocked(), sharingNow = sharing()
        work.async { self.consider(tail, aboutScreen: aboutScreen, idle: idle, locked: locked, sharingNow: sharingNow) }
    }
    private var triggeredAt = 0

    private func consider(_ said: String, aboutScreen: Bool, idle: Double, locked: Bool, sharingNow: Bool) {
        defer { DispatchQueue.main.async { self.checking = false } }
        func note(_ why: String) {
            jarvisLog("auto-meet: heard a check for you, didn't reply (\(why))")
            DispatchQueue.main.async { self.moment("ear", "Someone asked if you can \(aboutScreen ? "see their screen" : "hear them")", nil) }
        }
        // You: at the Mac (you'll answer), or away too long / locked (no reply in your name), or presenting yourself.
        guard idle >= 45 else { return jarvisLog("auto-meet: heard a check for you; you're at the Mac") }
        guard idle <= 600, !locked else { return note(locked ? "screen locked" : "away over 10 min") }
        guard !sharingNow, !awayMode else { return note(sharingNow ? "you're sharing" : "away mode says nothing for you") }
        // True? Their voice reached this Mac, so "hear" is; "see" needs a share actually on screen.
        if aboutScreen, !TeamsCall.someoneSharing() { return note("no shared screen visible here") }
        // Meant for you? Jev, or nothing (no regex-only replies in your name).
        guard let a = Jev.ask(state: ["speech": String(said.suffix(200)), "name": userName],
                              questions: ["ask": Jev.noul("Is someone in `speech` asking the person called `name` whether they can hear them or see a shared screen?")],
                              timeout: 2.5, purpose: "meeting check"),
              let p = a["ask"]?.noul else { return note("Jev unavailable") }
        guard p >= 0.7 else { return jarvisLog(String(format: "auto-meet: not a check for you (%.2f)", p)) }
        let ok = TeamsCall.sendChat("Yes, I can, thanks")
        DispatchQueue.main.async {
            if ok { self.lastReply = Date() }
            jarvisLog("auto-meet: \(ok ? "replied" : "couldn't reply") \"Yes, I can, thanks\" (away \(Int(idle)) s)")
            self.moment(ok ? "text.bubble.fill" : "exclamationmark.triangle",
                        ok ? "Told them you can \(aboutScreen ? "see the screen" : "hear them")" : "Couldn't type in the meeting chat",
                        ok ? "You'd been away \(Int(idle / 60)) min. Typed \"Yes, I can, thanks\" in the chat." : nil)
        }
    }

    // MARK: Cards

    private func addCard(id: String, title: String, subtitle: String, action: String) {
        let tool = NSString(string: "~/.local/bin/jarvis-card").expandingTildeInPath
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = ["add", title, "--id", id, "--kind", "meeting", "--subtitle", subtitle, "--draft", id,
                           "--action", action, "--ttl", "10m"]
            p.environment = ProcessInfo.processInfo.environment.merging(["JARVIS_CARD_TRUSTED": "1"]) { $1 }
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
    }

    private func removeCard(_ id: String) {
        let tool = NSString(string: "~/.local/bin/jarvis-card").expandingTildeInPath
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = ["rm", id]
            p.environment = ProcessInfo.processInfo.environment.merging(["JARVIS_CARD_TRUSTED": "1"]) { $1 }
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
    }
}
