// ContextActions: the few things worth one tap right now, from the app in front and what's going on.
//
// One engine, two surfaces: the Touch Bar (TouchBarStrip.swift) and the notch's chips under "Ask Wren anything…"
// (ContextChips.swift). `ContextActions.actions(for:)` is pure: it takes a snapshot (ActionScene) and returns
// ranked actions, so it's testable, and it reads no files, AX or clock on its own. `ContextFeed` takes the
// snapshot when something changes (the front app, the turn, agents, the situation) and hands it to each surface.
//
// Safety: every action opens, asks or drafts. Nothing sends, posts, deletes or approves; agent permission
// prompts stay in the approval UI (AgentAsk.swift). While presenting, nothing private (agent names, meeting
// titles) is offered.

import AppKit

struct ContextAction: Equatable, Identifiable {
    enum Kind: Equatable {
        case talk                 // hold to talk
        case ask(String)          // a typed question to Wren, answered on screen
        case agent(String)        // jump to the terminal of this agent session
        case join(URL)            // open the meeting's https join link
        case teleprompter         // show or hide the teleprompter
        case stop                 // stop the answer in progress
        case ticker               // not a button: what Wren hears, writes down or answers, one line (Touch Bar)
    }
    enum Tone: Equatable { case plain, accent, attention }

    let id: String
    let title: String
    let symbol: String            // SF Symbol
    let kind: Kind
    var tone: Tone = .plain
    /// What VoiceOver says (the title is often clipped to fit a key).
    var label: String { title }
}

/// Everything the engine needs, captured by the caller.
struct ActionScene: Equatable {
    enum Turn: Equatable { case idle, listening, thinking, speaking, dictating }

    var bundle: String?
    var appName: String?
    var presenting = false
    var call: String?                         // the call app while a call is on
    var inMeeting = false                     // a calendar meeting in the room (no call app)
    var drafts = 0                            // debrief drafts waiting for your approval
    var agents: [AgentSession] = []
    var next: (title: String, start: Date, link: URL?)? = nil
    var turn: Turn = .idle
    var now = Date()

    static func == (a: ActionScene, b: ActionScene) -> Bool {
        func meetingWindow(_ s: ActionScene) -> Int {
            guard let n = s.next else { return 0 }
            let dt = n.start.timeIntervalSince(s.now)
            if dt > 10 * 60 { return 1 }   // more than 10 min away
            if dt > -5 * 60 { return 2 }   // join/prep window
            return 3                       // past start + 5 min
        }
        return a.bundle == b.bundle && a.appName == b.appName && a.presenting == b.presenting && a.call == b.call
            && a.inMeeting == b.inMeeting && a.drafts == b.drafts && a.agents == b.agents
            && a.next?.title == b.next?.title && a.next?.start == b.next?.start && a.next?.link == b.next?.link
            && a.turn == b.turn && meetingWindow(a) == meetingWindow(b)
    }
}

enum ContextActions {
    /// The most keys one surface shows (the Touch Bar fits about six beside the close box).
    static let maxKeys = 6

    enum Place: Equatable { case call, presenting, mail, browser, writing, code, calendar, other }

    static func place(_ s: ActionScene) -> Place {
        if s.presenting { return .presenting }
        if s.call != nil || s.inMeeting { return .call }
        guard let b = s.bundle else { return .other }
        if mail.contains(b) { return .mail }
        if MeetingMonitor.browsers.contains(b) { return .browser }
        if code.contains(b) { return .code }
        if calendar.contains(b) { return .calendar }
        if writing.contains(b) { return .writing }
        return .other
    }

    static func actions(for s: ActionScene) -> [ContextAction] {
        // A turn in progress owns the surface: a line of what's being heard or said, and how to stop it.
        // While presenting, no line (nothing private on a bar).
        let line = s.presenting ? [] : [ContextAction(id: "ticker", title: "", symbol: "", kind: .ticker)]
        switch s.turn {
        case .thinking, .speaking:
            return line + [ContextAction(id: "stop", title: "Stop", symbol: "stop.fill", kind: .stop, tone: .accent)]
        case .listening:
            return [ContextAction(id: "talk", title: "Listening", symbol: "waveform", kind: .talk, tone: .accent)] + line
        case .dictating:
            return line
        case .idle: break
        }

        let place = place(s)
        var out = [ContextAction(id: "talk", title: "Hold to talk", symbol: "mic.fill", kind: .talk, tone: .accent)]

        if place == .presenting {
            // Nothing private on a bar while you present.
            out.append(ContextAction(id: "prompter", title: "Teleprompter", symbol: "text.alignleft", kind: .teleprompter))
            return out
        }

        // An agent waiting on you beats everything else (one key; the rest are in the notch).
        if let waiting = s.agents.filter(\.needsYou).sorted(by: { $0.ts < $1.ts }).first {
            out.append(ContextAction(id: "agent-" + waiting.id, title: short(waiting.project, 16) + " needs you",
                                     symbol: "exclamationmark.bubble.fill", kind: .agent(waiting.id), tone: .attention))
        }

        // A meeting about to start: join it.
        if let n = s.next, n.start.timeIntervalSince(s.now) <= 10 * 60, n.start.timeIntervalSince(s.now) > -5 * 60,
           place != .call {
            if let link = n.link {
                out.append(ContextAction(id: "join", title: "Join " + short(n.title, 14), symbol: "video.fill",
                                         kind: .join(link), tone: .accent))
            }
            out.append(ContextAction(id: "prep", title: "Prep me", symbol: "doc.text.magnifyingglass",
                                     kind: .ask("Prep me for my next meeting, \(n.title): who's in it, what's open with them, what I should raise.")))
        }

        switch place {
        case .call:
            out += [ask("missed", "What did I miss?", "clock.arrow.circlepath",
                        "What did I miss in this meeting so far? Short, on screen."),
                    ask("actions", "Action items", "checklist",
                        "List the action items from this meeting so far, with owners if they were said."),
                    ask("raise", "What to raise", "hand.raised",
                        "Given this meeting and my current priorities, what should I raise?")]
        case .mail:
            out += [ask("thread", "Summarise", "text.redaction",
                        "Summarise the email thread on screen: what's being asked of me, and by when."),
                    ask("reply", "Draft a reply", "arrowshape.turn.up.left",
                        "Draft a reply to the email on screen. Draft only: don't send it."),
                    ask("waiting", "Waiting on me", "tray.full",
                        "What's waiting on me in my inbox? The few that matter.")]
        case .browser:
            out += [ask("page", "Summarise page", "doc.plaintext",
                        "Summarise this page in a few lines."),
                    ask("points", "Key points", "list.bullet",
                        "What are the key points on this page, and what should I do with them?")]
        case .writing:
            out += [ask("rewrite", "Rewrite", "wand.and.stars",
                        "Rewrite the selected text to read clearly. Keep my voice."),
                    ask("shorten", "Shorten", "arrow.down.right.and.arrow.up.left",
                        "Shorten the selected text by about half without losing anything that matters."),
                    ask("tone", "Warmer", "face.smiling",
                        "Rewrite the selected text in a warmer, still professional tone.")]
        case .code:
            let working = s.agents.filter { $0.state == .working }.count
            if working > 0 {
                out.append(ContextAction(id: "agents", title: "\(working) agent\(working == 1 ? "" : "s") working",
                                         symbol: "gearshape.2", kind: .ask("What are my agents doing right now?")))
            }
            out += [ask("explain", "Explain this", "questionmark.circle",
                        "Explain the selected code or error: what it means and the likely fix.")]
        case .calendar, .other:
            if s.drafts > 0 {
                out.append(ask("drafts", s.drafts == 1 ? "1 draft" : "\(s.drafts) drafts", "tray.and.arrow.up",
                               "Summarise the debrief drafts waiting for my approval."))
            }
            out += [ask("next", "What's next?", "calendar", "What's next today?"),
                    ask("waiting", "Waiting on me", "tray.full", "What's waiting on me?")]
        case .presenting:
            break
        }
        return Array(out.prefix(maxKeys))
    }

    // MARK: helpers

    private static func ask(_ id: String, _ title: String, _ symbol: String, _ q: String) -> ContextAction {
        ContextAction(id: id, title: title, symbol: symbol, kind: .ask(q))
    }

    static func short(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count <= n ? t : String(t.prefix(n - 1)) + "…"
    }

    /// Join links: https only, so a planted agenda entry can't open a file or an app scheme.
    static func joinURL(_ s: String?) -> URL? {
        guard let s, let u = URL(string: s), u.scheme?.lowercased() == "https", u.host != nil else { return nil }
        return u
    }

    static let mail: Set<String> = [
        "com.microsoft.Outlook", "com.apple.mail", "com.readdle.smartemail-Mac", "com.superhuman.electron",
        "com.mimestream.Mimestream", "it.bloop.airmail2", "com.google.Gmail",
    ]
    static let code: Set<String> = [
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed",
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "com.github.wez.wezterm", "net.kovidgoyal.kitty", "org.alacritty", "co.zeit.hyper",
        "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.jetbrains.WebStorm", "com.sublimetext.4",
    ]
    static let calendar: Set<String> = ["com.apple.iCal", "com.flexibits.fantastical2.mac", "com.busymac.busycal3"]
    static let writing: Set<String> = [
        "com.apple.Notes", "com.apple.iWork.Pages", "com.microsoft.Word", "com.apple.TextEdit", "md.obsidian",
        "notion.id", "com.microsoft.onenote.mac", "com.ulyssesapp.mac", "net.shinyfrog.bear", "com.craft.craft",
        "com.microsoft.Powerpoint", "com.apple.iWork.Keynote",
    ]
}

// MARK: - The feed

/// Takes the scene when something changes and hands it to each surface. Main wires `scene`, calls refresh() on
/// the turn, agents and the situation; the front app is watched here. Nothing polls.
final class ContextFeed {
    static let shared = ContextFeed()

    var scene: () -> ActionScene = { ActionScene() }
    private(set) var current = ActionScene()
    private var subscribers: [(ActionScene) -> Void] = []
    private var observer: NSObjectProtocol?
    private var boundaryTimer: Timer?
    private var started = false

    func subscribe(_ f: @escaping (ActionScene) -> Void) { subscribers.append(f) }

    func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    func refresh() {
        if !Thread.isMainThread { DispatchQueue.main.async { self.refresh() }; return }
        let s = scene()
        scheduleBoundary(for: s)
        guard !started || s != current else { return }
        started = true
        current = s
        for f in subscribers { f(s) }
    }

    /// Fires once at start-10 min (Join/Prep appear) or start+5 min (they expire), with zero polling.
    private func scheduleBoundary(for s: ActionScene) {
        boundaryTimer?.invalidate()
        boundaryTimer = nil
        guard let start = s.next?.start else { return }
        let targets = [start.addingTimeInterval(-10 * 60), start.addingTimeInterval(5 * 60)]
        guard let fireAt = targets.filter({ $0 > s.now }).min() else { return }
        let delay = max(1, fireAt.timeIntervalSince(s.now) + 1)
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.refresh() }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        boundaryTimer = t
    }
}
