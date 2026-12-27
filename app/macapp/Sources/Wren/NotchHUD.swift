// NotchHUD — Wren's ambient surface. A black "island" anchored to the top
// centre of the screen that blends into the notch (or the menu bar on Macs
// without one). It rests as a small glowing orb, widens while you talk,
// drops open while Claude works and speaks, and shows cards pushed by
// `wren-card` (meeting pre-flight, details Claude wants you to see).
//
// Drop-in replacement for WrenHUD: show(mode) / hide() / setLevel(_:) keep
// working, plus heard/reply/activity/attention hooks used by AppDelegate.

import AppKit
import Combine
import SwiftUI

// MARK: - Model

enum NotchPhase: Equatable {
    case rest, listening, transcribing, thinking, speaking, done
    case attention(String)
    // dictation (Fn): compact, never opens the panel
    case dictating, dictProcessing, dictDone(String), dictFailed(String)

    var isDictation: Bool {
        switch self {
        case .dictating, .dictProcessing, .dictDone, .dictFailed: return true
        default: return false
        }
    }
}

struct NotchActivity: Equatable {
    var symbol: String
    var text: String
}

struct NotchCard: Identifiable, Codable, Equatable {
    var id: String
    var kind: String?
    var title: String
    var subtitle: String?
    var body: String?
    var url: String?
    var expires: Date?
    var draft: String?   // debrief draft id → Approve / Skip buttons
    var action: String?  // approve button label
    var state: String?   // "working" | "failed"
}

/// Mic/voice level lives in its own tiny object so 30 Hz updates redraw only the
/// orb and bars, not the whole panel (reply markdown, widgets, cards).
/// Whether the notch window is actually on screen. Every animation clock pauses when it
/// isn't, whatever state the views think they're in (nothing ticks while hidden).
final class NotchLive: ObservableObject {
    static let shared = NotchLive()
    @Published var on = false
}

final class LevelMeter: ObservableObject {
    static let shared = LevelMeter()
    @Published var level: CGFloat = 0
}

/// A short, earned moment: a greeting on unlock, a wrap after a call, a nudge.
struct NotchMoment: Equatable {
    var symbol: String
    var title: String
    var line: String?
    var quote: Quote?
}

/// Where the pointer is relative to the orb (−1…1), in its own object so following
/// the pointer redraws only the eyes.
final class Gaze: ObservableObject {
    static let shared = Gaze()
    @Published var x: CGFloat = 0
    @Published var y: CGFloat = 0
    @Published var boop: Date = .distantPast
}

final class NotchModel: ObservableObject {
    @Published var phase: NotchPhase = .rest
    @Published var level: CGFloat = 0
    @Published var heard = ""
    @Published var reply = ""
    @Published var activity: NotchActivity?
    @Published var trace: [NotchActivity] = []   // every step this turn, for the live trace
    @Published var cards: [NotchCard] = []
    @Published var hovering = false
    @Published var peeking = false
    @Published var openCard: String?
    @Published var copied = false
    @Published var cueLinger = false        // keeps the rest island up for a cue
    @Published var shelfHover = false       // a drag is over the notch (Drop shelf): widen a little
    @Published var cue: LightCue?           // light language: edge glow (see LightCue.swift)
    @Published var busyDrafts = Set<String>()
    @Published var sharing = false          // screen share detected → never drawn
    @Published var contextApp: String?      // app Wren was asked from
    @Published var dictApp: String?         // app dictation will type into
    @Published var dictLocked = false
    @Published var polish = false
    @Published var turnStart: Date?
    @Published var widgets: [WrenWidget] = []
    @Published var askText = ""
    @Published var meeting = MeetingState()
    @Published var answeredOnDevice = false
    @Published var followUp = false               // listening for a follow-up without the key
    @Published var attending = false              // attention mode: your voice counts without "Hey Jarvis"
    @Published var liveItems: [LiveItem] = []     // Wren timers and reminders
    @Published var music: NowPlaying?
    @Published var musicPeek = false
    @Published var agents = AgentSnapshot()          // AgentWatch.swift
    @Published var contextActions: [ContextAction] = []   // ContextActions.swift: the chips for the app you were in
    var onContextAction: (ContextAction) -> Void = { _ in }
    @Published var hint: NotchHint?
    @Published var insights: [MeetingInsight] = []      // this call's live intelligence
    @Published var meetingSpan: (start: Date, end: Date)?
    @Published var momentPromoted: MomentKind?      // a bubble the user tapped (Moment.swift, Bubbles.swift)
    @Published var page: IslandPage = .home         // Home / Agents / Shelf (Pages.swift)
    var pageDelta = 1                               // +1 when the last page change went right

    // The island's one state (Moment.swift): ranked slots, tint, bubbles and wing widths, recomputed when an
    // input changes and never from a view body or the pointer poll. The gallery sets it directly (`autoIsland` off).
    @Published private(set) var island = IslandState()
    var autoIsland = true
    var galleryShelf: [ShelfEntry]?   // the gallery shows fixtures on the Shelf page
    /// v7r: eyes in the closed notch's left wing for a mood moment (Avatar.swift `peekEyes`); nil = the bare notch.
    @Published var eyesPeek: VisorMood?
    let eyes = EyesPeekState()
    private var islandBag = Set<AnyCancellable>()

    init() {
        // Every input of the ranking. `@Published` fires before the value lands, so wait one beat.
        let inputs: [AnyPublisher<Void, Never>] = [
            $agents.map { _ in }.eraseToAnyPublisher(), $meeting.map { _ in }.eraseToAnyPublisher(),
            $music.map { _ in }.eraseToAnyPublisher(), $musicPeek.map { _ in }.eraseToAnyPublisher(),
            $momentPromoted.map { _ in }.eraseToAnyPublisher(), $sharing.map { _ in }.eraseToAnyPublisher(),
            $fullscreenBelow.map { _ in }.eraseToAnyPublisher(), $liveItems.map { _ in }.eraseToAnyPublisher(),
            $hint.map { _ in }.eraseToAnyPublisher(), $cards.map { _ in }.eraseToAnyPublisher(),
            $phase.map { _ in }.eraseToAnyPublisher(), $noNotch.map { _ in }.eraseToAnyPublisher(),
            RadarStore.shared.$items.map { _ in }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(inputs)
            .debounce(for: .milliseconds(30), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.refreshIsland() }
            .store(in: &islandBag)
        // The clock is an input too: a meeting enters the ten-minute window, a wait turns a day old.
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.refreshIsland() }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        DispatchQueue.main.async { [weak self] in self?.refreshIsland() }
        watchEyes()
    }

    /// Recompute `island` from the inputs. Cheap, and a no-op when nothing changed.
    func refreshIsland(at now: Date = Date()) {
        guard autoIsland else { return }
        let next = Moment.state(self, at: now)
        if let p = momentPromoted, !next.slots.contains(where: { $0.kind == p }) {
            momentPromoted = nil   // the promoted thing is over; the publisher brings us back here
            return
        }
        guard next != island else { return }
        // Wings grow out of the notch, shrink back without overshoot; a swap between two slots is interactive.
        let anim = island.slots.isEmpty ? Motion.open : (next.slots.isEmpty ? Motion.close : Motion.interactive)
        withAnimation(anim) { island = next }
        Moment.log(next.slots)
    }

    /// The gallery and tests: show exactly this island.
    func setIsland(_ state: IslandState) { autoIsland = false; island = state }

    /// The one card line worth a wing: a meeting about to start, an alert, or "Off the record" (not on a Mac without a notch).
    var cardLabel: String? {
        guard phase == .rest, !noNotch else { return nil }
        if let c = imminentCard { return c.title }
        if let c = cards.first(where: { $0.kind == "meeting" || $0.kind == "alert" }) { return c.title }
        return Memory.offRecord ? "Off the record" : nil
    }

    /// The one live thing worth carrying in the closed notch, most urgent first.
    var liveStrip: LiveStrip.Content? {
        let now = Date()
        if let h = hint, meeting.active { return .hint(h) }
        if let t = liveItems.filter({ $0.end > now && ($0.kind == .timer || $0.kind == .awake || $0.end.timeIntervalSince(now) < 600) })
            .min(by: { $0.end < $1.end }) { return .countdown(t) }
        if meeting.active {
            // Not on the calendar (an ad-hoc call): no end to count down to, so show elapsed time.
            let span = meetingSpan ?? (meeting.since ?? now, meeting.since ?? now)
            var name = meeting.title ?? meeting.app ?? "In a call"
            if let sp = meetingSpan, now > sp.end,
               let next = AgendaNow.meetings(now: now).filter({ $0.start >= sp.end.addingTimeInterval(-60) && $0.start <= now }).first {
                name += " · \(next.title) started"     // you're overrunning into the next one
            }
            let n = insights.count
            return .meeting(title: n > 0 ? "\(name) · \(n) insight\(n == 1 ? "" : "s")" : name, start: span.start, end: span.end)
        }
        if let h = hint { return .hint(h) }
        if let a = agents.strip(private: sharing) { return .agents(a) }
        if musicPeek, let m = music { return .music(m) }
        return nil
    }
    @Published var actionDone: Bool?            // set when the turn was a system action
    @Published var speakSilently = false   // typed question / in a call: answered on screen
    @Published var moment: NotchMoment?
    @Published var tourOn = false        // FirstRun.swift: the first-run tour is up
    @Published var dayPhase: DayPhase = .day
    @Published var daySummary = ""      // "Thu 19 Nov · 3 meetings left", refreshed when shown

    var pttName = "Right ⌥"
    var notchWidth: CGFloat = 0 // 0 = no physical notch
    /// No hardware notch to hide behind (e.g. a scaled 16:10 mode or an external display): rest as a small
    /// always-there pill instead of nothing, so Wren can be seen and reached.
    @Published var noNotch = false
    @Published var nextUp: String?     // "18:30 Standup", for the resting pill
    var barHeight: CGFloat = 32
    /// The screen's visible height, for the answer budget (AnswerView.swift).
    @Published var screenHeight: CGFloat = 900
    /// Home's "Last" → Open: the last answer back in the island (wired by the HUD).
    var onOpenAnswer: () -> Void = {}

    @Published var pinned = false           // clicked open: stays until clicked again / Esc

    var isOpen: Bool {
        switch phase {
        case .thinking, .speaking, .done, .attention: return true
        case .rest: return hovering || peeking || pinned || moment != nil || tourOn
        default: return false
        }
    }
    var isWide: Bool { phase == .listening || phase == .transcribing || phase.isDictation }

    /// A meeting card that is about to start counts as "something active".
    var imminentCard: NotchCard? {
        cards.first { $0.kind == "meeting" && ($0.title.hasPrefix("Now") || $0.title.hasPrefix("In 1 min") || $0.title.hasPrefix("In 2 min")) }
    }

    // Rest footprint -------------------------------------------------------------------
    // Every point wider than the hardware notch hides a menu-bar status icon (macOS doesn't
    // reflow them), so the closed island at rest grows by at most one `ear` per side, and only
    // while it carries something live. Screens under 1500 pt (a 13" Air) get the left ear only.

        var narrowScreen = false
    /// The frontmost app is full screen on the notch's display: rest draws nothing there.
    @Published var fullscreenBelow = false

    /// In a call with nothing to say right now: a slim progress bar, out of Teams' way.
    var slimMeeting: Bool {
        guard phase == .rest, !isOpen, hint == nil, meeting.active, case .meeting = liveStrip else { return false }
        // Something more urgent than the call (an agent asking, a timer) takes the wings; the call becomes a bubble.
        return (island.slots.first?.kind ?? .liveCall) == .liveCall
    }

    /// Compact label: the most time-sensitive card (meeting/alert), else the newest.
    var restLabel: String? {
        guard phase == .rest, !isOpen else { return nil }
        if let c = imminentCard { return c.title }
        let urgent = cards.first { $0.kind == "meeting" || $0.kind == "alert" }
        if urgent == nil, Memory.offRecord { return "Off the record" }   // you should always see it while it's on
        return (urgent ?? cards.first)?.title ?? (noNotch ? nextUp : nil)
    }

    /// Closed at rest with something to carry: the ear layout beside the notch.
    /// A Mac without a notch, resting with nothing live: the time and the next meeting (RestLine).
    var restLine: Bool { noNotch && phase == .rest && !isOpen && !slimMeeting && island.slots.isEmpty }

    /// Closed at rest with something live: the wings (slot #1) beside the notch.
    var compactRest: Bool {
        phase == .rest && !isOpen && !slimMeeting && (!island.slots.isEmpty || (eyesPeek != nil && !noNotch))
    }

    /// "In 2 min · Standup" → "2m", "Now · Standup" → "Now", "18:30 Standup" → "18:30"; nil without a time.
    static func timeLead(_ s: String) -> String? {
        let head = s.components(separatedBy: " · ").first ?? s
        if head.hasPrefix("In ") { return String(head.dropFirst(3)).replacingOccurrences(of: " min", with: "m") }
        if head.hasPrefix("Now") { return "Now" }
        if let t = head.split(separator: " ").first, t.count <= 5, t.contains(":"),
           t.allSatisfy({ $0.isNumber || $0 == ":" }) { return String(t) }
        return nil
    }

    /// Two wings, or the left one alone (narrow screens). Notchless screens keep both: there is no notch to
    /// straddle, the pair sits side by side.
    var restRightEar: Bool { !island.slots.isEmpty && (!narrowScreen || noNotch) }
    /// The island at rest: the notch plus a snug wing each side (IslandState.widths).
    var restWidth: CGFloat { let w = island.widths(single: !restRightEar); return notchWidth + w.left + w.right }
    /// Unequal wings move the island so the gap between them still sits on the hardware notch.
    var restShift: CGFloat {
        guard compactRest, !noNotch else { return 0 }
        let w = island.widths(single: !restRightEar)
        return (w.right - w.left) / 2
    }

    /// Ambient: nothing is drawn unless something is happening.
    var visible: Bool {
        if sharing { return false }
        // Over a full-screen app (video, slides, a game) rest stays out of the way entirely;
        // only a turn you started (or a notch you pinned open) shows.
        if fullscreenBelow, phase == .rest, !pinned { return false }
        // In a call, nothing is drawn unless you reach for it: on macOS 15.4+ screen capture
        // can't be reliably blocked, so the only safe notch during a call is no window at all.
        return phase != .rest || hovering || peeking || pinned || moment != nil || tourOn
            || (imminentCard != nil && !meeting.active) || liveStrip != nil || island.slots.contains { $0.kind != .card }
            || cueLinger || shelfHover || (eyesPeek != nil && !noNotch)
    }
}

// MARK: - Controller (same surface as the old WrenHUD)

final class WrenHUD {
    enum Mode { case recording, transcribing, thinking, speaking }

    let model = NotchModel()
    var onDismissCard: ((String) -> Void)?
    /// Typed question from the notch's ask field.
    var onAsk: ((String) -> Void)?
    /// Escape pressed while Wren is listening, transcribing, thinking, or speaking.
    var onStop: (() -> Void)?

    private var panel: NSPanel?
    private var islandRect: CGRect = .zero // window coords, top-left origin
    private var pollTimer: Timer?
    private var hoverSince: Date?
    private var hoverOutSince: Date?       // v6 D5: when the pointer left the open sheet (0.10 s exit delay)
    private var collapseWork: DispatchWorkItem?
    private var shelfCloseWork: DispatchWorkItem?
    private let cards = CardFeed()
    let floating = FloatingCards()

    private let windowSize = CGSize(width: 700, height: 720)

    init() {
        // `--island-gallery`: the gallery window instead of the real notch panel (IslandGallery.swift).
        if IslandGallery.requested { DispatchQueue.main.async { IslandGallery.show() }; return }
        DispatchQueue.main.async { self.setUp() }
        model.onOpenAnswer = { [weak self] in
            guard let self, !self.model.reply.isEmpty else { return }
            self.setPhase(.done)
            self.scheduleCollapse(after: 25)
        }
    }

    /// No sounds while sharing or in a call (they'd be heard by everyone).
    private func chime(_ name: String) {
        guard !model.sharing, !model.meeting.active else { return }
        let map: [String: Earcon] = ["Tink": .listen, "Pop": .pop, "Glass": .done, "Basso": .error]
        if let e = map[name] { e.play() } else { NSSound(named: name)?.play() }
    }

    // Old API ---------------------------------------------------------------

    func show(_ mode: Mode) {
        DispatchQueue.main.async {
            self.collapseWork?.cancel()
            let next: NotchPhase
            switch mode {
            case .recording:
                next = .listening
                if self.model.phase != .listening {
                    self.model.heard = ""
                    self.model.reply = ""
                    self.model.widgets = []
                    self.model.activity = nil
                    self.chime("Tink")
                }
            case .transcribing: next = .transcribing
            case .thinking:
                next = .thinking
                if self.model.phase != .thinking { self.model.turnStart = Date() }
                if self.model.activity == nil {
                    self.model.activity = NotchActivity(symbol: "sparkles", text: "Thinking")
                }
            case .speaking: next = .speaking
            }
            self.setPhase(next)
        }
    }

    /// Turn finished (or nothing to show). Keeps the answer readable for a
    /// few seconds, then folds back to the orb.
    func hide() {
        DispatchQueue.main.async {
            switch self.model.phase {
            case .speaking, .thinking:
                if self.model.reply.isEmpty { self.setPhase(.rest) } else {
                    self.setPhase(.done)
                    self.scheduleCollapse(after: self.model.widgets.isEmpty ? 9 : 25)
                }
            case .listening, .transcribing:
                self.setPhase(.rest) // nothing heard
            default: break
            }
        }
    }

    func setLevel(_ level: CGFloat) {
        DispatchQueue.main.async { LevelMeter.shared.level = max(0, min(1, level)) }
    }

    // New hooks ---------------------------------------------------------------

    func setHeard(_ text: String) {
        DispatchQueue.main.async { self.model.heard = text }
    }

    func appendReply(_ delta: String) {
        DispatchQueue.main.async {
            self.model.reply += delta
            if self.model.phase == .thinking { self.model.activity = nil }
        }
    }

    func addWidgets(_ ws: [WrenWidget]) {
        DispatchQueue.main.async {
            withAnimation(Motion.content) {
                self.model.widgets = Array((self.model.widgets + ws).suffix(3))
            }
        }
    }

    /// New turn (spoken or typed): clear the previous answer and widgets.
    func beginTurn(heard: String) {
        DispatchQueue.main.async {
            self.collapseWork?.cancel()
            self.model.heard = heard
            self.model.reply = ""
            self.model.widgets = []
            self.model.activity = nil
            self.model.trace = []
        }
    }

    func setReply(_ text: String) {
        DispatchQueue.main.async { self.model.reply = text }
    }

    func setActivity(_ activity: NotchActivity?) {
        DispatchQueue.main.async {
            withAnimation(Motion.state) {
                self.model.activity = activity
                if let a = activity, self.model.trace.last?.text != a.text {
                    self.model.trace = Array((self.model.trace + [a]).suffix(5))
                }
            }
        }
    }

    func attention(_ message: String) {
        DispatchQueue.main.async {
            self.setPhase(.attention(message))
            self.scheduleCollapse(after: 8)
        }
    }

    /// The floor is open after a spoken answer: a quiet pulse in the ear, no panel change.
    func followUp(_ on: Bool) {
        DispatchQueue.main.async {
            withAnimation(Motion.state) { self.model.followUp = on }
            if on { self.ensureOnScreen() }
        }
    }

    func setPTTName(_ name: String) {
        DispatchQueue.main.async { self.model.pttName = name }
    }

    func setContextApp(_ app: String?) {
        DispatchQueue.main.async { self.model.contextApp = app }
    }

    // Dictation -------------------------------------------------------------------

    enum Dict { case listening(app: String?, locked: Bool), processing, done(String), failed(String) }

    func dictation(_ d: Dict) {
        DispatchQueue.main.async {
            self.collapseWork?.cancel()
            switch d {
            case .listening(let app, let locked):
                self.model.dictApp = app
                self.model.dictLocked = locked
                if !self.model.phase.isDictation { self.chime("Tink") }
                self.setPhase(.dictating)
            case .processing:
                self.setPhase(.dictProcessing)
            case .done(let summary):
                self.setPhase(.dictDone(summary))
                self.scheduleCollapse(after: 1.3)
            case .failed(let why):
                self.setPhase(.dictFailed(why))
                self.scheduleCollapse(after: 2.5)
            }
        }
    }

    /// Give the keyboard back to the app underneath (the notch's ask field may hold it).
    func releaseKeyboard() {
        DispatchQueue.main.async {
            if self.panel?.isKeyWindow == true { self.panel?.resignKey() }
        }
    }

    func dictationCancelled() {
        DispatchQueue.main.async {
            if self.model.phase.isDictation { self.setPhase(.rest) }
        }
    }

    // Screen sharing ---------------------------------------------------------------

    func setSharing(_ on: Bool) {
        DispatchQueue.main.async {
            guard let panel = self.panel else { return }
            self.model.sharing = on
            self.floating.setHidden(on)
            if on {
                self.showCatcher()
                self.disarm()
                panel.orderOut(nil)          // gone from the window list, not just transparent
                NotchLive.shared.on = false
                self.model.hovering = false
                self.model.peeking = false
            } else {
                self.showCatcher()
                if self.model.visible { self.ensureOnScreen() }
            }
        }
    }

    func setMeeting(_ st: MeetingState) {
        DispatchQueue.main.async {
            let started = st.active && !self.model.meeting.active
            withAnimation(Motion.state) { self.model.meeting = st }
            self.refreshMeetingSpan()
            self.meetingTimer?.invalidate()
            if st.active {
                // Back-to-back meetings on one call: follow the calendar every minute.
                let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.refreshMeetingSpan() }
                t.tolerance = 10
                RunLoop.main.add(t, forMode: .common)
                self.meetingTimer = t
            }
            if st.active || self.model.visible, !self.model.sharing { self.ensureOnScreen() }
            // No automatic peek: during a call Wren only appears when you reach for it.
            if started { self.model.peeking = false }
        }
    }

    // Window lifetime ------------------------------------------------------------
    // At rest nothing is drawn, so the window leaves the screen entirely: no
    // compositing, no SwiftUI updates. It comes back the moment something shows.

    private var hiddenSince: Date?

    private func ensureOnScreen() {
        hiddenSince = nil
        retireWork?.cancel()
        refreshDaylight()
        guard let panel, !model.sharing else { return }
        // Something is showing or about to: watch the pointer. If it turns out to be a resting
        // strip with the pointer elsewhere, the first tick disarms again.
        if pollTimer == nil { setPollRate(fast: true) }
        guard !panel.isVisible else { return }
        panel.orderFrontRegardless()
        NotchLive.shared.on = true
    }

    // Event-driven rest ---------------------------------------------------------------
    // At rest nothing runs on a clock. The catcher's tracking area (over the hardware notch and
    // the closed island) arms the pointer watch; it disarms itself once the pointer leaves the
    // top edge with nothing open. Retiring the window is a one-shot after the model settles.

    private var retireWork: DispatchWorkItem?
    private var modelWatch: Any?

    private func arm() {
        guard !model.sharing, !model.fullscreenBelow || model.phase != .rest else { return }
        if pollTimer == nil {   // seed the trail with where the pointer came in, so a flick reads on the next tick
            trail = [(ProcessInfo.processInfo.systemUptime, NSEvent.mouseLocation)]
        }
        setPollRate(fast: true)
    }

    private func disarm() {
        stopPolling()
        trail.removeAll()
        hoverSince = nil
        if let panel, !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
        if !model.visible { scheduleRetire() }
    }

    private func scheduleRetire() {
        retireWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible, !self.model.visible, !panel.isKeyWindow else { return }
            panel.orderOut(nil)
            NotchLive.shared.on = false
            self.hiddenSince = nil
        }
        retireWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w) // after the collapse animation
    }

    /// The model changed (debounced): follow the island with the catcher, retire the window if
    /// nothing is drawn and nothing is polling to notice.
    private func modelSettled() {
        placeCatcher()
        guard let panel else { return }
        if !model.visible, panel.isVisible, pollTimer == nil { scheduleRetire() }
        else if model.visible, !panel.isVisible { ensureOnScreen() }   // a slot appeared (a meeting window opened, someone is waiting)
    }

    /// The catcher stays out of full-screen spaces (the menu bar slides down there) and shares.
    private func showCatcher() {
        guard let c = catcher else { return }
        let want = !model.sharing && !model.fullscreenBelow
        if want != c.isVisible { if want { c.orderFrontRegardless() } else { c.orderOut(nil) } }
    }

    /// A space or the frontmost app changed: maybe a new focused display, maybe a full-screen app.
    private func spaceChanged() {
        let next = NotchDisplay.preferred().flatMap(NotchDisplay.displayID)
        if next != screen.flatMap(NotchDisplay.displayID) { place(); placeCatcher() }
        checkFullscreen()
        // Entering full screen animates; ask once more after it lands.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.checkFullscreen() }
    }

    /// Settings → Notch & Visuals. Off by default: in full screen the notch is often the only way to see Wren.
    static var hideInFullscreen: Bool { UserDefaults.standard.bool(forKey: "notch.hideInFullscreen") }

    /// Re-read the full-screen rule (the setting changed).
    func refreshFullscreen() { checkFullscreen() }

    private func checkFullscreen() {
        let fs = Self.hideInFullscreen && (screen.map(NotchDisplay.isFullscreen) ?? false)
        guard fs != model.fullscreenBelow else { return }
        withAnimation(Motion.close) {
            model.fullscreenBelow = fs
            if fs { model.hovering = false; model.peeking = false }
        }
        showCatcher()
        if fs, model.phase == .rest, !model.pinned { disarm() } else if model.visible { ensureOnScreen() }
    }

    private func retireIfIdle() {
        guard let panel, panel.isVisible, !model.visible, !panel.isKeyWindow else { hiddenSince = nil; return }
        if hiddenSince == nil { hiddenSince = Date(); return }
        if Date().timeIntervalSince(hiddenSince!) > 0.8 { // after the collapse animation
            panel.orderOut(nil)
            NotchLive.shared.on = false
            hiddenSince = nil
        }
    }

    /// The hardware notch plus 40 pt either side (a 200 pt minimum on notchless screens), the full bar height.
    private func wakeZone(_ f: CGRect) -> CGRect {
        let w = max(200, model.notchWidth + 80)
        return CGRect(x: f.midX - w / 2, y: f.maxY - max(model.barHeight, 24), width: w, height: max(model.barHeight, 24))
    }

    /// The hardware notch itself (where nothing else lives).
    private func notchCore(_ f: CGRect) -> CGRect {
        let w = max(200, model.notchWidth)
        return CGRect(x: f.midX - w / 2, y: f.maxY - max(model.barHeight, 24), width: w, height: max(model.barHeight, 24))
    }

    // Hover intent ---------------------------------------------------------------
    // A fixed dwell felt wrong both ways: a quick flick up to the notch waited, a slow pass along
    // the menu bar opened it. The pointer's recent motion now decides how long to wait.

    enum Sensitivity: String, CaseIterable { case calm, normal, eager
        var label: String { rawValue.capitalized }
        /// (dwell before an invisible notch appears, dwell once it's visible)
        var dwell: (hidden: TimeInterval, shown: TimeInterval) {
            switch self { case .calm: return (0.32, 0.12); case .normal: return (0.18, 0.08); case .eager: return (0.09, 0.05) }
        }
    }
    static var sensitivity: Sensitivity {
        get { Sensitivity(rawValue: UserDefaults.standard.string(forKey: "notchSensitivity") ?? "") ?? .normal }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "notchSensitivity") }
    }
    private var trail: [(t: TimeInterval, p: CGPoint)] = []

    /// Pointer velocity (pt/s) over the last ~250 ms (spans one slow-poll sample, so a fling is caught).
    private func velocity() -> CGVector {
        guard let last = trail.last, let first = trail.first(where: { last.t - $0.t <= 0.25 }), last.t - first.t > 0.02 else { return .zero }
        let dt = last.t - first.t
        return CGVector(dx: (last.p.x - first.p.x) / dt, dy: (last.p.y - first.p.y) / dt)
    }

    /// How long to wait before opening, from the motion that brought the pointer here. nil = don't open
    /// (skimming sideways along the menu bar).
    /// The 40 pt margins beside the notch are menu-extra territory: there only a fling opens Wren.
    private func intentDwell(at m: CGPoint, frame f: CGRect) -> TimeInterval? {
        let d = Self.sensitivity.dwell
        let base = model.visible ? d.shown : d.hidden
        let v = velocity()
        if abs(v.dx) > 900 && abs(v.dx) > 2 * abs(v.dy) { return nil }       // passing by
        if v.dy > 600 { return min(base, 0.04) }                              // flung up into the notch: open now
        if !model.visible, !notchCore(f).contains(m) { return nil }           // resting beside it, on a menu extra
        if hypot(v.dx, v.dy) < 60 { return base * 0.8 }                       // arrived and settled
        return base
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // The catcher: a near-invisible window over the wake zone. It catches clicks there (so
    // they don't fall through to whatever app is underneath) and reports hover by events,
    // so nothing polls while Wren rests.
    private var catcher: NSPanel?

    private func setUpCatcher() {
        let c = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        c.isOpaque = false
        c.backgroundColor = .clear
        c.hasShadow = false
        c.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2) // just under the notch panel
        c.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        c.sharingType = .none
        c.hidesOnDeactivate = false
        let v = CatcherView()
        v.onEnter = { [weak self] in self?.arm() }
        v.onRightClick = { [weak self] in self?.onContextMenu?(NSEvent.mouseLocation) }
        v.onClick = { [weak self] in
            guard let self else { return }
            self.hoverSince = Date.distantPast // count as dwelled
            if self.model.phase == .rest { self.togglePinned() } else { self.ensureOnScreen() }
        }
        c.contentView = v
        catcher = c
        placeCatcher()
        showCatcher()
    }

    private func placeCatcher() {
        guard let c = catcher, let panel else { return }
        let f = panel.frame
        var r = notchCore(f)   // only the dead hardware notch: menu extras stay clickable
        // A closed island showing something beside the notch already covers those menu extras:
        // catch hover and clicks over all of it, so they open Wren instead of the hidden icon below.
        if model.visible, model.compactRest || model.restLine {
            let w = model.restLine ? RestLine.width(model) : model.restWidth
            r = r.union(CGRect(x: f.midX - w / 2 + model.restShift, y: r.minY, width: w, height: r.height))
        }
        if c.frame != r { c.setFrame(r, display: false) }
    }

    /// Right-click on the notch or the strip beside it: the "stop listening / kill switch" menu (built by the app).
    var onContextMenu: ((NSPoint) -> Void)?
    private var rightGlobal: Any?
    private var rightLocal: Any?

    private func inNotchZone(_ p: NSPoint) -> Bool {
        NSScreen.screens.contains { $0.frame.contains(p) && wakeZone($0.frame).contains(p) }
    }

    private func watchRightClicks() {
        // Other apps' windows (the strip beside the notch is click-through while Wren rests).
        rightGlobal = NSEvent.addGlobalMonitorForEvents(matching: .rightMouseDown) { [weak self] _ in
            guard let self else { return }
            let p = NSEvent.mouseLocation
            if self.inNotchZone(p) { DispatchQueue.main.async { self.onContextMenu?(p) } }
        }
        // Wren's own windows (the open notch, the catcher over the hardware notch).
        rightLocal = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] e in
            guard let self else { return e }
            let p = NSEvent.mouseLocation
            if e.window === self.panel || e.window === self.catcher || self.inNotchZone(p) {
                self.onContextMenu?(p)
                return nil
            }
            return e
        }
    }

    /// Clicking anywhere else closes a pinned notch or a moment (like other notch apps).
    private var outsideMonitor: Any?
    private func watchOutsideClicks() {
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.model.pinned || self.model.moment != nil else { return }
            DispatchQueue.main.async {
                self.momentWork?.cancel()
                withAnimation(Motion.close) { self.model.pinned = false; self.model.moment = nil }
                self.panel?.resignKey()
            }
        }
    }

    private var fastPoll = true
    private func setPollRate(fast: Bool) {
        guard fast != fastPoll || pollTimer == nil else { return }
        fastPoll = fast
        pollTimer?.invalidate()
        let interval = fast ? 0.025 : 0.2   // 40 Hz near the notch: enough samples to read intent
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.pollPointer() }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    // Setup -------------------------------------------------------------------

    private func setUp() {
        let p = KeyablePanel(contentRect: NSRect(origin: .zero, size: windowSize),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.ignoresMouseEvents = true
        p.isMovable = false
        p.hidesOnDeactivate = false
        // Excluded from screen capture where macOS honours it; ScreenShareGuard covers the rest.
        // WREN_ALLOW_CAPTURE=1 is only for taking screenshots of the UI during development.
        p.sharingType = ProcessInfo.processInfo.environment["WREN_ALLOW_CAPTURE"] == "1" ? .readOnly : .none

        let root = NotchRoot(
            model: model,
            onRect: { [weak self] r in
                self?.islandRect = r
                if WrenHUD.debugPointer { wrenLog("island rect: \(r)") }
            },
            onCopy: { [weak self] in self?.copyReply() },
            onToggle: { [weak self] in self?.togglePinned() },
            onDismiss: { [weak self] in self?.dismissNow() },
            onCard: { [weak self] c in self?.tap(c) },
            onCloseCard: { [weak self] c in self?.cards.remove(c.id) },
            onDraft: { [weak self] verb, c in self?.runDraft(verb, c) },
            onAsk: { [weak self] q in
                guard let self else { return }
                self.panel?.resignKey()       // hand the keyboard back to your app
                self.onAsk?(q)
            }
        )
        WidgetHub.send = { [weak self] q in self?.onAsk?(q) } // widget taps continue the conversation
        FloatHub.floatCurrent = { [weak self] in
            guard let self else { return }
            self.floatAnswer(pinned: true)
            self.dismissNow()
        }
        p.onEscape = { [weak self] in
            guard let self else { return }
            switch self.model.phase {
            case .rest, .done, .attention: self.dismissNow()
            case .listening, .transcribing, .thinking, .speaking: self.onStop?()
            case .dictating, .dictProcessing, .dictDone, .dictFailed: break
            }
        }
        let host = FirstClickHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: windowSize)
        p.contentView = host
        panel = p
        place()
        p.orderFrontRegardless()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in self?.place(); self?.placeCatcher() }

        cards.onChange = { [weak self] list, added in
            guard let self else { return }
            withAnimation(Motion.content) { self.model.cards = list }
            let inCall = self.model.meeting.active
            if self.model.imminentCard != nil && !inCall { self.ensureOnScreen() }
            // New cards wait quietly during a call (the right ear badge shows on hover).
            if added, self.model.phase == .rest, !self.model.sharing, !inCall { self.peek() }
        }
        cards.start()

        // No pointer poll at rest: the catcher's tracking area arms it (see "Event-driven rest").
        p.orderOut(nil) // starts invisible; ensureOnScreen() brings it back
        setUpCatcher()
        modelWatch = model.objectWillChange
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.modelSettled() }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.spaceChanged() }
        }
        checkFullscreen()
        watchOutsideClicks()
        watchRightClicks()
        if model.visible { ensureOnScreen() }
        let refresh = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, self.model.noNotch else { return }
            self.refreshDaylight()
        }
        refresh.tolerance = 15
        RunLoop.main.add(refresh, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard self != nil else { return }
            PeekHost.shared.dismiss("app switch", kind: "music")
        }
    }

    /// The screen the island lives on: the built-in display, else the focused one (lid closed).
    private var screen: NSScreen?

    private func place() {
        guard let panel else { return }
        guard let s = NotchDisplay.preferred() else { return }
        screen = s
        model.narrowScreen = s.frame.width < 1500
        let bar = s.frame.maxY - s.visibleFrame.maxY
        model.barHeight = max(24, s.safeAreaInsets.top > 0 ? s.safeAreaInsets.top : bar)
        model.screenHeight = s.visibleFrame.height
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea, s.safeAreaInsets.top > 0 {
            model.notchWidth = s.frame.width - l.width - r.width
        } else {
            model.notchWidth = 0
        }
        model.noNotch = model.notchWidth == 0
        if model.visible { ensureOnScreen() }
        let target = NSRect(x: s.frame.midX - windowSize.width / 2, y: s.frame.maxY - windowSize.height,
                            width: windowSize.width, height: windowSize.height)
        if panel.frame != target { panel.setFrame(target, display: true) }
    }

    static let debugPointer = ProcessInfo.processInfo.environment["WREN_DEBUG_POINTER"] == "1"
    private var lastInside = false

    private func pollPointer() {
        guard let panel, !model.sharing else { return }
        let m = NSEvent.mouseLocation
        let f = panel.frame
        // islandRect is in SwiftUI (top-left) coords inside the window.
        let wake = wakeZone(f)
        var r = wake
        if model.visible {
            // The island as SwiftUI last measured it, always including the wake zone. Right after
            // waking the measurement can still be empty: use a generous stand-in so it doesn't
            // close under the pointer before it has even drawn.
            let measured = islandRect.width > 24
                ? CGRect(x: f.minX + islandRect.minX, y: f.maxY - islandRect.maxY,
                         width: islandRect.width, height: islandRect.height).insetBy(dx: -6, dy: -6)
                : CGRect(x: f.midX - 240, y: f.maxY - 140, width: 480, height: 140)
            r = measured.union(wake)
            // The detached bubbles (v6 D3) sit to the right of the island: the pointer there keeps us armed.
            let n = model.island.bubbleCount
            if n > 0 {
                r = r.union(CGRect(x: f.minX + islandRect.maxX, y: f.maxY - islandRect.maxY,
                                   width: IslandMetrics.bubbleZoneWidth(n), height: islandRect.height))
            }
        }
        let inside = r.contains(m)
        if Self.debugPointer, inside != lastInside {
            lastInside = inside
            wrenLog("pointer: inside=\(inside) visible=\(model.visible) m=\(m) zone=\(r) panelVisible=\(panel.isVisible) frame=\(f)")
        }
        // Armed only while the pointer is in the top ~40 pt near the notch (the menu bar, not the
        // tab strip below it) or Wren has something open.
        let near = m.y > f.maxY - 40 && abs(m.x - f.midX) < 360
        retireIfIdle()
        // Resting with the pointer elsewhere: no clock at all, even with a live strip showing.
        // The catcher's tracking area re-arms us.
        if !near && !inside && model.phase == .rest && !model.isOpen && !panel.isKeyWindow {
            disarm()
            return
        }
        setPollRate(fast: near || inside || model.isOpen)
        if model.visible && !Motion.reduce {
            // The orb sits at the island's left; look toward the pointer.
            let orbX = f.minX + islandRect.minX + 36, orbY = f.maxY - model.barHeight / 2
            let gx = max(-1, min(1, (m.x - orbX) / 260)), gy = max(-1, min(1, (orbY - m.y) / 160))
            let g = Gaze.shared
            if abs(g.x - gx) > 0.06 || abs(g.y - gy) > 0.06 { g.x = gx; g.y = gy }
        }
        let interactive = inside && model.visible
        if panel.ignoresMouseEvents == interactive { panel.ignoresMouseEvents = !interactive }

        trail.append((ProcessInfo.processInfo.systemUptime, m))
        if trail.count > 8 { trail.removeFirst(trail.count - 8) }
        if inside {
            hoverOutSince = nil
            if hoverSince == nil { hoverSince = Date() }
            let dwell = intentDwell(at: m, frame: f)
            if dwell == nil, !model.hovering { hoverSince = Date() }   // skimming: restart the clock
            if !model.hovering, let dwell, let s = hoverSince, Date().timeIntervalSince(s) > dwell {
                ensureOnScreen()
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                withAnimation(Motion.open) { model.hovering = true }
                PeekHost.shared.hover(true)
                collapseWork?.cancel()
            }
        } else {
            hoverSince = nil
            if panel.isKeyWindow || model.pinned { return }   // typing, or pinned open: stay open
            if model.hovering {
                // v6 D5: the pointer must stay out for the hover-exit delay, so a twitch doesn't close the sheet.
                let out = hoverOutSince ?? Date()
                hoverOutSince = out
                guard Date().timeIntervalSince(out) >= Motion.hoverExit else { return }
                hoverOutSince = nil
                model.page = .home
                withAnimation(Motion.close) { model.hovering = false }
                PeekHost.shared.hover(false)
                switch model.phase {
                case .done, .attention, .dictDone, .dictFailed: scheduleCollapse(after: 2.5)
                default: break
                }
            }
        }
    }

    // Behaviour ------------------------------------------------------------------

    private func setPhase(_ p: NotchPhase) {
        guard model.phase != p else { return }
        if p != .rest { ensureOnScreen() }
        withAnimation(p == .rest ? Motion.close : Motion.open) {
            model.phase = p
            model.peeking = false
        }
        if p == .done { model.fire(.done) } else if case .attention = p { model.fire(.error) }
    }

    private func scheduleCollapse(after seconds: Double) {
        collapseWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.model.hovering else { return }
            if self.model.phase == .done, !self.model.widgets.isEmpty, !self.model.sharing { self.floatAnswer(pinned: false) }
            switch self.model.phase {
            case .done, .attention, .dictDone, .dictFailed: self.setPhase(.rest)
            default: break
            }
        }
        collapseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// Drop shelf: a drag is over (or left) the notch. Widens the island and lights `.ack`.
    func shelfHover(_ on: Bool) {
        // Leaving waits `Motion.dropClose`, so a drag that skims the edge doesn't flicker the shelf.
        let apply = { [weak self] in
            guard let self else { return }
            guard on == false || !self.model.sharing else { return }
            withAnimation(Motion.state) { self.model.shelfHover = on }
            if on { self.ensureOnScreen(); self.model.fire(.ack) } else if !self.model.visible { self.scheduleRetire() }
        }
        DispatchQueue.main.async { [weak self] in
            self?.shelfCloseWork?.cancel()
            if on { apply(); return }
            let w = DispatchWorkItem(block: apply)
            self?.shelfCloseWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + Motion.dropClose, execute: w)
        }
    }

    private func peek() {
        PeekHost.shared.present(kind: "card", show: { [weak self] in
            self?.ensureOnScreen(); self?.model.peeking = true; self?.chime("Pop")
        }, hide: { [weak self] in self?.model.peeking = false })
    }

    // Moments -----------------------------------------------------------------------

    private var momentWork: DispatchWorkItem?

    /// Shows a moment for `seconds` (held while hovered). Never during a share.
    func showMoment(_ m: NotchMoment, seconds: Double = 7) {
        DispatchQueue.main.async {
            guard !self.model.sharing, self.model.phase == .rest else { return }
            self.refreshDaylight()
            self.ensureOnScreen()
            withAnimation(Motion.open) { self.model.moment = m }
            self.scheduleMomentEnd(after: seconds)
        }
    }

    private func scheduleMomentEnd(after seconds: Double) {
        momentWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.model.hovering { self.scheduleMomentEnd(after: 2.5); return }
            withAnimation(Motion.close) { self.model.moment = nil }
        }
        momentWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    func refreshDaylight() {
        let day = AgendaNow.today()
        let df = DateFormatter(); df.dateFormat = "EEE d MMM"
        var parts = [df.string(from: Date())]
        if day.remaining > 0 { parts.append("\(day.remaining) meeting\(day.remaining == 1 ? "" : "s") left") }
        else if day.total > 0 { parts.append("calendar clear") }
        let drafts = model.cards.filter { $0.draft != nil }.count
        if drafts > 0 { parts.append("\(drafts) draft\(drafts == 1 ? "" : "s") waiting") }
        model.daySummary = parts.joined(separator: " · ")
        let now = Date(), tf = DateFormatter(); tf.dateFormat = "HH:mm"
        let up = AgendaNow.meetings(now: now).filter { $0.end > now }.min { $0.start < $1.start }
        let line = up.map { $0.start <= now ? "Now · \($0.title)" : "\(tf.string(from: $0.start)) \($0.title)" }
        if model.nextUp != line { model.nextUp = line }
        let p = Daylight.shared.phase()
        if model.dayPhase != p { withAnimation(Motion.ambient) { model.dayPhase = p } }
    }

    private var meetingTimer: Timer?

    private func refreshMeetingSpan() {
        guard model.meeting.active else { model.meetingSpan = nil; return }
        let sticky = model.meeting.title
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = AgendaNow.resolve(sticky: sticky)
            DispatchQueue.main.async {
                guard let self, self.model.meeting.active else { return }
                guard let m = found else { self.model.meetingSpan = nil; return }
                if self.model.meetingSpan?.start != m.start || self.model.meeting.title != m.title {
                    withAnimation(Motion.state) {
                        self.model.meetingSpan = (m.start, m.end)
                        self.model.meeting.title = m.title
                    }
                }
            }
        }
    }

    // Live strips -------------------------------------------------------------------

    private var musicWork: DispatchWorkItem?
    private var hintWork: DispatchWorkItem?

    /// New live insights from the meeting: keep them, and flash the newest on the strip.
    func addInsights(_ new: [MeetingInsight]) {
        DispatchQueue.main.async {
            withAnimation(Motion.state) { self.model.insights = Array((new + self.model.insights).prefix(12)) }
            if let top = new.first {
                self.showHint(NotchHint(key: top.id.uuidString, symbol: top.symbol, text: top.text,
                                        ask: "From the meeting I'm in: \(top.text) Tell me more, briefly."), allowInMeeting: true)
            }
        }
    }

    func clearInsights() { DispatchQueue.main.async { self.model.insights = [] } }

    func showHint(_ h: NotchHint, allowInMeeting: Bool = false) {
        DispatchQueue.main.async {
            guard self.model.phase == .rest, !self.model.sharing, !self.model.isOpen,
                  allowInMeeting || !self.model.meeting.active else { return }
            self.ensureOnScreen()
            withAnimation(Motion.state) { self.model.hint = h }
            self.hintWork?.cancel()
            let w = DispatchWorkItem { withAnimation(Motion.close) { self.model.hint = nil } }
            self.hintWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + (allowInMeeting ? 8 : 7), execute: w)
        }
    }

    func setLive(_ items: [LiveItem]) {
        DispatchQueue.main.async {
            withAnimation(Motion.state) { self.model.liveItems = items }
            if self.model.liveStrip != nil, !self.model.sharing { self.ensureOnScreen() }
        }
    }

    func setMusic(_ m: NowPlaying?) {
        DispatchQueue.main.async {
            let changed = m?.title != self.model.music?.title
            self.model.music = m
            if m == nil || m?.playing == false { PeekHost.shared.dismiss("stopped", kind: "music") }
            guard changed, let m, m.playing, self.model.phase == .rest, !self.model.sharing, !self.model.meeting.active else { return }
            // A peek like the rest; it also steps aside the moment you switch apps.
            PeekHost.shared.present(kind: "music", show: { [weak self] in
                self?.ensureOnScreen(); self?.model.musicPeek = true
            }, hide: { [weak self] in self?.model.musicPeek = false })
        }
    }

    /// The current answer as a floating card (pinned = keep it).
    func floatAnswer(pinned: Bool) {
        let body = model.reply.count > 400 ? String(model.reply.prefix(400)) + "…" : model.reply
        floating.spawn(title: model.heard.isEmpty ? "Wren" : model.heard, body: body,
                       widgets: model.widgets, pinned: pinned)
    }

    /// Fold everything back to rest (demo and Esc).
    /// FirstRun.swift: bring the island up for a tour step.
    func refreshTour() { DispatchQueue.main.async { if self.model.tourOn { self.ensureOnScreen() } } }

    func collapse() { DispatchQueue.main.async { self.dismissNow() } }

    /// Gestures: a pinch asks the hint's question; a fist or swipe lets it go.
    func acceptHint() {
        DispatchQueue.main.async {
            guard let h = self.model.hint else { return }
            self.hintWork?.cancel()
            withAnimation(Motion.close) { self.model.hint = nil }
            self.onAsk?(h.ask)
        }
    }
    func dismissHint() {
        DispatchQueue.main.async {
            self.hintWork?.cancel()
            withAnimation(Motion.close) { self.model.hint = nil }
        }
    }

    func setPinned(_ on: Bool) {
        DispatchQueue.main.async { if self.model.pinned != on { self.togglePinned() } }
    }

    /// Click on the island: pin it open (or unpin). Esc and clicking again close it.
    private func togglePinned() {
        if let h = model.hint {          // a hint is showing: clicking it asks
            hintWork?.cancel()
            withAnimation(Motion.close) { model.hint = nil }
            onAsk?(h.ask)
            return
        }
        ensureOnScreen()
        Gaze.shared.boop = Date()
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        if model.moment != nil {   // clicking a moment dismisses it
            momentWork?.cancel()
            withAnimation(Motion.close) { model.moment = nil }
            return
        }
        withAnimation(model.pinned ? Motion.close : Motion.open) { model.pinned.toggle() }
        if !model.pinned { panel?.resignKey(); model.peekAfterClick() }   // a click that closes: the eyes say hi once it has closed
    }

    private func copyReply() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.reply, forType: .string)
        withAnimation { model.copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation { self.model.copied = false }
        }
    }

    private func dismissNow() {
        collapseWork?.cancel()
        PeekHost.shared.dismiss("collapse")
        withAnimation(Motion.close) {
            model.hovering = false
            model.peeking = false
            model.pinned = false
            model.phase = .rest
        }
        panel?.resignKey()
    }

    /// Approve/Skip a debrief draft. Only a fixed binary, a fixed verb and a
    /// validated id are ever executed: card files can't run arbitrary commands.
    private func runDraft(_ verb: String, _ card: NotchCard) {
        // AutoMeet's own "Join muted?" / "Leave?" cards: acted on only if Wren is asking that right now.
        if let id = card.draft, id.hasPrefix("meet-") {
            if AutoMeet.shared.cardAction(verb, id: id), verb == "approve" { chime("Tink") }
            return
        }
        guard verb == "approve" || verb == "skip",
              let id = card.draft,
              id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil,
              !model.busyDrafts.contains(id) else { return }
        let tool = NSString(string: "~/.local/bin/wren-debrief").expandingTildeInPath
        withAnimation { _ = model.busyDrafts.insert(id) }
        if verb == "approve" { chime("Tink") }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = runProcess(tool, [verb, id], timeout: 300)
            DispatchQueue.main.async {
                withAnimation { _ = self.model.busyDrafts.remove(id) }
                if verb == "approve" { self.chime("Glass") }
            }
        }
    }

    private func tap(_ card: NotchCard) {
        if let u = card.url, let url = URL(string: u), url.scheme?.lowercased() == "https" {
            NSWorkspace.shared.open(url)
        } else {
            withAnimation(Motion.state) {
                model.openCard = model.openCard == card.id ? nil : card.id
            }
        }
    }
}

// MARK: - Card feed (~/.wren/cards.json, written by `wren-card`)

final class CardFeed {
    var onChange: (([NotchCard], Bool) -> Void)?
    private let url = URL(fileURLWithPath: NSString(string: "~/.wren/cards.json").expandingTildeInPath)
    private var lastStamp: Date?
    private var known = Set<String>()
    private var timer: Timer?

    func start() {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        load(initial: true)
        watch()
        // Expiry sweep only (new cards arrive through the directory watcher).
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.load(initial: false) }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// wren-card writes atomically (temp file + rename), which is a write to the directory.
    private var source: DispatchSourceFileSystemObject?
    private func watch() {
        let fd = open(url.deletingLastPathComponent().path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        src.setEventHandler { [weak self] in self?.load(initial: false) }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    private func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private func load(initial: Bool) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = attrs?[.modificationDate] as? Date
        let expiredNow = currentHasExpired()
        guard stamp != lastStamp || expiredNow else { return }
        lastStamp = stamp
        let all = (try? Data(contentsOf: url)).flatMap { try? decoder().decode([NotchCard].self, from: $0) } ?? []
        let live = Array(all.filter { ($0.expires ?? .distantFuture) > Date() }.reversed()) // newest first
        let ids = Set(live.map(\.id))
        let added = !initial && !ids.subtracting(known).isEmpty
        known = ids
        current = live
        onChange?(live, added)
    }

    private var current: [NotchCard] = []
    private func currentHasExpired() -> Bool {
        current.contains { ($0.expires ?? .distantFuture) <= Date() }
    }

    /// Goes through wren-card so every writer shares one lock (no lost updates).
    func remove(_ id: String) {
        guard id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else { return }
        let tool = NSString(string: "~/.local/bin/wren-card").expandingTildeInPath
        DispatchQueue.global(qos: .userInitiated).async {
            var env = ProcessInfo.processInfo.environment
            env["WREN_CARD_TRUSTED"] = "1" // removing a draft card you dismissed yourself
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = ["rm", id]
            p.environment = env
            try? p.run()
            p.waitUntilExit()
            DispatchQueue.main.async { self.load(initial: false) }
        }
    }
}

// MARK: - Motion
// One authored moment (the island growing out of the notch); everything else is a
// quick, quiet state change. Exits are faster than entrances. Reduce Motion swaps
// springs for short fades.

enum Motion {
    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    // v6/v7 tokens. Every spring falls back to a 0.15 s ease-out under Reduce Motion.
    static var open: Animation { reduce ? .easeOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.80) }
    static var close: Animation { reduce ? .easeOut(duration: 0.15) : .spring(response: 0.45, dampingFraction: 1.0) }
    /// Small state changes (a chip appears, a count changes, a lane switches).
    static var state: Animation { reduce ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 0.9) }
    /// Drag, swipe, hover nudge, bubbles emerging.
    static var interactive: Animation { reduce ? .easeOut(duration: 0.15) : .spring(response: 0.38, dampingFraction: 0.80) }
    /// Content in and out. `.smooth` needs macOS 14; on 13 the same family as an ease-in-out.
    static var content: Animation {
        if reduce { return .easeOut(duration: 0.15) }
        if #available(macOS 14, *) { return .smooth(duration: 0.35) }
        return .easeInOut(duration: 0.35)
    }
    /// Content follows the shape: it fades and blurs in 0.06 s after the island starts growing.
    static var contentIn: Animation { reduce ? .easeOut(duration: 0.12) : .easeOut(duration: 0.22).delay(0.06) }
    /// Content leaves faster than it arrives, so close feels quicker than open.
    static var contentOut: Animation { reduce ? .easeOut(duration: 0.1) : .easeIn(duration: 0.1) }
    /// Lists: 0.04 s per row, at most four rows staggered. Use `.animation(Motion.contentIn.delay(Motion.stagger(i)), …)`
    /// or `.transition(.islandIn)` with `.animation(Motion.rowIn(i), value: …)`.
    static func stagger(_ row: Int) -> Double { reduce ? 0 : Double(min(max(row, 0), 4)) * 0.04 }
    /// A row's entrance: the content-in curve, pushed back by its stagger.
    static func rowIn(_ row: Int) -> Animation { reduce ? .easeOut(duration: 0.12) : .easeOut(duration: 0.22).delay(0.06 + stagger(row)) }
    /// The pointer leaving the island doesn't close it until this has passed (don't close on a twitch).
    static let hoverExit: TimeInterval = 0.10
    /// The drop shelf closes this long after a drag leaves it.
    static let dropClose: TimeInterval = 0.50
}

/// The block that enters or leaves the island: scale 0.92 from the top, blur 6 → 0, with opacity.
/// Pair it with `Motion.contentIn` so the block lands 0.06 s after the shape starts moving.
private struct IslandInEffect: ViewModifier {
    var shown: Bool
    func body(content: Content) -> some View {
        let plain = shown || Motion.reduce
        content
            .scaleEffect(plain ? 1 : 0.92, anchor: .top)
            .blur(radius: plain ? 0 : 6)
    }
}

extension AnyTransition {
    /// Every block entering the island: scale 0.92 from the top + opacity + blur 6 → 0.
    static var islandIn: AnyTransition {
        .modifier(active: IslandInEffect(shown: false), identity: IslandInEffect(shown: true)).combined(with: .opacity)
    }
}

// MARK: - Views

let ion = Color(red: 0.42, green: 0.84, blue: 1.0)
let coral = Color(red: 1.0, green: 0.42, blue: 0.36)
let amber = Color(red: 1.0, green: 0.74, blue: 0.30)
let violet = Color(red: 0.70, green: 0.58, blue: 1.0)
let mint = Color(red: 0.45, green: 0.90, blue: 0.62)

extension DayPhase {
    /// Colour carries meaning only, never the time of day (PRODUCT.md): every phase draws in the same neutral ink.
    var accent: Color { HUDInk.base.opacity(0.7) }
}

struct NotchRoot: View {
    @ObservedObject var model: NotchModel
    var onRect: (CGRect) -> Void
    var onCopy: () -> Void
    var onToggle: () -> Void
    var onDismiss: () -> Void
    var onCard: (NotchCard) -> Void
    var onCloseCard: (NotchCard) -> Void
    var onDraft: (String, NotchCard) -> Void
    var onAsk: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Island(model: model, onCopy: onCopy, onToggle: onToggle, onDismiss: onDismiss,
                   onCard: onCard, onCloseCard: onCloseCard, onDraft: onDraft, onAsk: onAsk)
                .background(GeometryReader { g in
                    // Report the island's frame directly (preferences from here proved unreliable).
                    // The left-ear-only shift is an offset inside Island, so add it back here.
                    let r = g.frame(in: .named("root")).offsetBy(dx: model.restShift, dy: 0)
                    Color.clear
                        .onAppear { onRect(r) }
                        .onChange(of: r) { _, new in onRect(new) }
                })
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: "root")
    }
}

private struct RectKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

struct Island: View {
    @ObservedObject var model: NotchModel
    var onCopy: () -> Void
    var onToggle: () -> Void
    var onDismiss: () -> Void
    var onCard: (NotchCard) -> Void
    var onCloseCard: (NotchCard) -> Void
    var onDraft: (String, NotchCard) -> Void
    var onAsk: (String) -> Void

    private var slimMeeting: Bool { model.slimMeeting }
    @Namespace private var avatarNS   // v6 D4: the avatar flies from the left wing to the Home header
    @Namespace private var headerNS   // v7r: the Home hero and the compact Agents / Shelf header share their mark and title
    @Namespace private var islandNS   // v7: a promoted bubble's glyph flies into the wing, the wing's into a bubble
    @State private var pull: CGFloat = 0   // v6 D5: swipe-on-notch progress 0…1 (Pages.swift, NotchSwipe)

    private var width: CGFloat { baseWidth + (model.shelfHover ? 16 : 0) }   // ~8 pt each side while a drag hovers

    private var baseWidth: CGFloat {
        if slimMeeting { return model.notchWidth > 0 ? model.notchWidth + 40 : 2 * IslandMetrics.wingLeft.upperBound }
        if model.restLine { return RestLine.width(model) }
        // Closed at rest: never more than the notch plus one ear a side (see IslandState.widths).
        if model.compactRest { return model.restWidth }
        if model.noNotch, model.phase == .rest, !model.isOpen { return 2 * IslandMetrics.wingLeft.upperBound }
        let base = model.notchWidth > 0 ? model.notchWidth + 84 : 136
        if model.isOpen, model.phase == .rest { return IslandMetrics.expandedSize.width }   // v6 Home: 600 wide
        if model.isOpen, model.phase == .speaking || model.phase == .done,
           IslandMetrics.answerWide(reply: model.reply, typed: model.speakSilently) { return IslandMetrics.expandedSize.width }
        if model.isOpen { return max(model.widgets.isEmpty ? 440 : 480, model.notchWidth + 230) }
        if model.phase.isDictation { return base + 190 }
        // While you're talking, room for your words (a live moment, not the resting width the menu bar cares about).
        if model.phase == .listening, !model.heard.isEmpty { return base + 300 }
        if model.isWide { return base + 150 }
        if model.phase == .rest, model.liveStrip != nil { return base + 230 }
        if restLabel != nil { return base + 168 }
        return base
    }

    // Closed, the shape copies the hardware notch (small concave ears at the top,
    // tight bottom corners); open, both radii grow so it reads as a sheet.
    // Values match the open-source notch apps' measured hardware fit (closed 6/14, open 19/24).
    private var bottomRadius: CGFloat {
        if model.noNotch && !model.isOpen { return .greatestFiniteMagnitude }   // floating and closed: a capsule
        return model.isOpen ? IslandMetrics.expandedBottom : (slimMeeting ? 4 : IslandMetrics.restBottom)
    }
    private var islandShape: NotchShape { NotchShape(topRadius: topRadius, bottomRadius: bottomRadius, floating: model.noNotch) }
    private var topRadius: CGFloat { model.isOpen ? IslandMetrics.expandedTop : IslandMetrics.restTop }

    private var pendingDrafts: Int { model.cards.filter { $0.draft != nil }.count }

    private var restLabel: String? { model.restLabel }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if slimMeeting, case .meeting(_, let start, let end) = model.liveStrip {
                SlimMeetingBar(start: start, end: end, notchHeight: model.notchWidth > 0 ? model.barHeight : 0)
                    .contentShape(Rectangle())
                    .onTapGesture { onToggle() }
            } else if model.restLine {
                RestLine(model: model)
                    .contentShape(Rectangle())
                    .onTapGesture { onToggle() }
                    .transition(.opacity)
            } else if model.compactRest {
                RestEars(model: model, ns: islandNS)
                    .contentShape(Rectangle())
                    .onTapGesture { onToggle() }
                    .transition(.opacity)
            } else {
            header
                .contentShape(Rectangle())
                .onTapGesture { if model.phase == .rest { onToggle() } }
            }
            if model.isOpen {
                content
                    .padding(.horizontal, topRadius + IslandMetrics.pad)   // clear of the concave ears, then 14 pt: never drawn to the edge
                    .padding(.top, IslandMetrics.gap)
                    .padding(.bottom, IslandMetrics.pad)
                    .transition(.asymmetric(
                        insertion: AnyTransition.islandIn.animation(Motion.contentIn),
                        removal: .opacity.animation(Motion.contentOut)))
                    .opacity(model.hovering ? 1 - 0.3 * pull : 1)   // v6 D5: content dims to 0.7 while a swipe-up closes it
            }
        }
        .frame(width: width, alignment: .top)
        // v6 D5: swipe down on the notch opens it, swipe up closes it; the squeeze follows the drag.
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { pull = NotchSwipe.progress($0.translation.height, open: model.hovering) }
                .onEnded { v in NotchSwipe.ended(v.translation.height, model: model); pull = 0 }
        )
        .scaleEffect(1 + pull * 0.01, anchor: .top)
        .animation(Motion.state, value: width)   // widgets arriving widen the sheet smoothly, not in a snap
        .colorMultiply(model.dayPhase == .night ? Color(white: 0.84) : .white) // dimmer at night
        .background(
            NotchSurface(open: model.isOpen)
                .clipShape(islandShape)
                // Real depth only when it's a sheet over your work; none when it's part of the notch.
                .shadow(color: .black.opacity(model.isOpen || model.noNotch ? 0.45 : 0), radius: 18, y: 8)   // floating: always lifted
        )
        .overlay(
            // A flat hairline so the open sheet still has an edge over dark wallpapers.
            islandShape
                .stroke(LinearGradient(colors: [model.dayPhase.accent.opacity(model.isOpen ? 0.1 : 0),
                                                Color.white.opacity(model.isOpen ? 0.16 : 0)],
                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.7)
        )
        .clipShape(islandShape)
        .overlay(IslandKeyline(tint: model.compactRest ? model.island.tint : nil, topRadius: topRadius, bottomRadius: bottomRadius))
        .lightCue(model.cue, active: model.visible, in: islandShape)
        // The edge carries the state in one colour: your voice, the thinking sweep, Wren's voice, steady amber (IslandLight.swift).
        .overlay(IslandLight(phase: model.phase, accent: model.dayPhase.accent, topRadius: topRadius,
                             bottomRadius: bottomRadius, active: model.visible, floating: model.noNotch))
        .opacity(model.visible ? 1 : 0)
        .scaleEffect(x: model.visible || Motion.reduce ? 1 : 0.6, y: model.visible || Motion.reduce ? 1 : 0.4, anchor: .top)
        .animation(model.isOpen ? Motion.open : Motion.close, value: model.isOpen)
        .animation(Motion.state, value: model.isWide)
        .animation(Motion.state, value: restLabel)
        .animation(model.liveStrip == nil ? Motion.close : (model.musicPeek || model.agents.finished != nil ? Motion.open : Motion.state), value: model.liveStrip)
        .animation(Motion.state, value: slimMeeting)
        .animation(Motion.state, value: model.shelfHover)
        .animation(model.visible ? Motion.open : Motion.close, value: model.visible)
        .environment(\.colorScheme, .dark)
        // The detached bubbles for slots #2 and #3 emerge from behind the island's right edge (Bubbles.swift).
        .background(alignment: .topLeading) {
            BubbleRail(model: model, ns: islandNS)
                .offset(x: width, y: (model.barHeight - IslandMetrics.bubbleSize) / 2)
        }
        .offset(x: model.restShift)   // left ear only: keep the gap on the hardware notch
        .padding(.top, model.noNotch ? model.barHeight + IslandMetrics.floatGap : 0)   // no notch: float below the menu bar
    }

    // Header: left ear | (notch gap) | right ear, exactly menu-bar height.
    private var header: some View {
        HStack(spacing: 8) {
            if model.isOpen {
                if let app = model.contextApp, model.phase != .rest { Chip(text: "from " + app) }
            } else if model.phase == .rest, let strip = model.liveStrip {
                LiveStrip(content: strip, accent: model.dayPhase.accent, notchWidth: model.notchWidth)
                    .transition(.peek)
            } else {
                // Still when it's just showing a label (e.g. "In 2 min · Standup"): no idle ticking.
                if model.phase != .rest {   // at rest the notch is alone: no face, no mark
                    FilamentMark(mode: compactMode, height: IslandMetrics.pillMark,
                                 running: model.visible && model.phase != .rest)
                        .morph(MorphID.mark, in: headerNS, model.phase.isTurn)   // grows into the hero's mark
                }
                leftLabel
            }
            Spacer(minLength: model.notchWidth > 0 ? model.notchWidth + 8 : 6)
            if model.isOpen && model.phase == .rest && !model.tourOn {
                PageDots(model: model)   // Home · Agents · Shelf (Pages.swift)
                    .transition(.islandIn)
            } else if !(model.phase == .rest && !model.isOpen && model.liveStrip != nil) {
                rightAccessory
            }
        }
        .padding(.leading, topRadius + 10)
        .padding(.trailing, topRadius + 12)
        .frame(height: model.barHeight)
    }

    @ViewBuilder private var leftLabel: some View {
        switch model.phase {
        case .listening:
            // Live captions: the last few words as you say them.
            // Live captions fill the strip, newest words always in view (older ones fall off the front).
            // Your words become the hero's title when the sheet opens (IslandMorph).
            if model.heard.isEmpty { label("Listening").transition(.swap).morph(MorphID.title, in: headerNS) } else {
                Text(model.heard.split(separator: " ").suffix(14).joined(separator: " "))
                    .font(.hud(.body, .medium)).foregroundColor(.white.opacity(0.9))
                    .lineLimit(1).truncationMode(.head)
                    .transition(.swap)
                    .morph(MorphID.title, in: headerNS)
            }
        case .transcribing: Shimmer(text: "Catching that", base: .white.opacity(0.55)).morph(MorphID.title, in: headerNS)
        case .thinking: wrenLabel(model.activity?.text ?? "Thinking")
        case .speaking: wrenLabel("Wren")
        case .done: wrenLabel("Wren")
        case .attention: label("Needs you", color: amber)
        case .dictating:
            HStack(spacing: 6) {
                label(model.dictLocked ? "Hands-free" : "Dictating")
                if let app = model.dictApp { Chip(text: "→ " + app.replacingOccurrences(of: "Microsoft ", with: "")) }
            }
        case .dictProcessing:
            Shimmer(text: model.polish ? "Polishing" : "Writing", base: .white.opacity(0.6))
        case .dictDone(let s): label(s, color: mint)
        case .dictFailed(let s): label(s, color: amber)
        case .rest:
            if let t = restLabel {
                Text(t).font(.hud(.body, .medium)).foregroundColor(.white.opacity(0.85))
                    .lineLimit(1).transition(.opacity)
            } else if model.moment != nil {
                label("Wren")
            } else if model.isOpen {
                if model.meeting.active {
                    label("In a call")
                } else {
                    label(model.cards.isEmpty ? "Wren" : "For you")
                }
            }
        }
    }

    private func wrenLabel(_ s: String) -> some View {
        HStack(spacing: 6) {
            label(s)
            if let app = model.contextApp { Chip(text: "from " + app) }
        }
    }

    private func label(_ s: String, color: Color = .white.opacity(0.88)) -> some View {
        Text(s).font(.hud(.body, .semibold)).foregroundColor(color)
            .lineLimit(1).transition(.opacity)
    }

    @ViewBuilder private var rightAccessory: some View {
        switch model.phase {
        // The filament on the left carries the state; the right says only time or what a key does.
        case .listening, .dictating: Elapsed(since: model.turnStart)
        case .dictProcessing, .transcribing: Spinner()
        case .dictDone: Image(systemName: "checkmark.circle.fill").font(.system(size: Typo.bodySize)).foregroundColor(IslandInk.title)
        case .dictFailed: Image(systemName: "exclamationmark.circle.fill").font(.system(size: Typo.bodySize)).foregroundColor(amber)
        case .speaking: Text("Esc to stop").typoMeta()
        case .thinking: Elapsed(since: model.turnStart)
        case .done where model.followUp:
            HStack(spacing: 5) {
                Circle().fill(IslandColor.listening).frame(width: 6, height: 6)
                Text("Listening…").font(.hud(.caption, .semibold)).foregroundColor(IslandColor.listening)
            }
        case .done:
            Text("⌥ to reply").font(.hud(.caption, .medium)).foregroundColor(.white.opacity(0.4))
        case .attention: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: Typo.metaSize)).foregroundColor(amber)
        case .rest where model.meeting.active && model.isOpen:
            InCallDot()
        case .rest:
            HStack(spacing: 6) {
            if model.attending {
                Circle().fill(IslandColor.listening).frame(width: 5, height: 5)
                    .help("Listening for your voice (say \"that's all\" to stop)")
            }
            RadarDot()
            if !model.cards.isEmpty {
                Text("\(model.cards.count)")
                    .font(.hud(.caption, .bold))
                    .foregroundColor(.black)
                    .contentTransition(.numericText())
                    .frame(minWidth: 16, minHeight: 16)
                    .background(Circle().fill(amber))
                    .transition(.scale.combined(with: .opacity))
            }
            }
        }
    }

    // Body ---------------------------------------------------------------------

    /// Galleries use a sample name, so screenshots never show the real account name.
    private var firstName: String { IslandGallery.requested ? "Alex" : (NSFullUserName().split(separator: " ").first.map(String.init) ?? "") }

    /// A failure with a next step (Recovery.swift).
    private var recovery: Recovery? { Recovery.of(model.phase, reply: model.reply) }

    /// What the hero row says for each state.
    private var hero: (ReactorMode, String, String?) {
        let heard = model.heard.isEmpty ? nil : model.heard
        if let r = recovery { let h = r.hero(key: model.pttName); return (r == .signIn ? .attention : .idle, h.title, h.line) }
        switch model.phase {
        case .thinking:
            // The trace below shows the current step ("Thinking" before the first), so the hero doesn't repeat it.
            return (.thinking, heard ?? "Working on it", nil)
        case .speaking:
            return (.speaking, heard ?? "Wren",
                    AnswerSource.subtitle(trace: model.trace, onDevice: model.answeredOnDevice, fallback: nil))
        case .done:
            let how = model.actionDone == true ? "Done on your Mac" : model.actionDone == false ? "Couldn't do that"
                : AnswerSource.subtitle(trace: model.trace, onDevice: model.answeredOnDevice,
                                        fallback: model.speakSilently ? "Answered on screen" : nil)
            return (.done, heard ?? "Done", how)
        case .attention: return (.attention, "Needs you", nil)
        case .listening where heard != nil: return (.listening, heard!, "Listening")
        default:
            if model.tourOn { return (.idle, "Meet Wren", nil) }
            if let m = model.moment { return (model.dayPhase == .night ? .sleep : .idle, m.title, m.line) }
            if model.meeting.active {
                let tf = DateFormatter(); tf.dateFormat = "HH:mm"
                let since = model.meeting.since.map { " · since " + tf.string(from: $0) } ?? ""
                return (.idle, "In a call", "\(model.meeting.title ?? model.meeting.app ?? "Call")\(since)")
            }
            let name = firstName.isEmpty ? "" : ", \(firstName)"
            return (.idle, model.dayPhase.greeting + name, model.daySummary.isEmpty ? nil : model.daySummary)
        }
    }

    /// Agents and Shelf show the compact one-line header; everything else (Home, a moment, a turn) keeps the hero.
    private var compactPage: Bool {
        model.phase == .rest && !model.tourOn && model.moment == nil && model.page != .home
    }

    /// The sheet's content. At rest it must fit the 320 pt maximum, so it is offered in six steps and the first that fits is
    /// drawn: 0 everything; 1 without the suggestion chips (the lowest priority); 2 also without the key-hint / quote
    /// footer; 3 NOW trimmed to two rows with "+N" (Agents / Shelf: one row fewer); 4 the hero becomes a one-line header;
    /// 5 NOW is one row. Changes in height animate with `Motion.state`.
    @ViewBuilder private var content: some View {
        if model.phase == .rest, model.moment == nil, !model.tourOn {
            ViewThatFits(in: .vertical) {
                contentBody(level: 0)
                contentBody(level: 1)
                contentBody(level: 2)
                contentBody(level: 3)
                contentBody(level: 4)
                contentBody(level: 5)
            }
            .frame(maxHeight: IslandMetrics.contentBudget(bar: model.barHeight), alignment: .top)
            .animation(Motion.state, value: fitKey)
        } else {
            contentBody(level: 0)
        }
    }

    /// What changes the sheet's height at rest (so the growth is animated rather than snapped).
    private var fitKey: String {
        "\(model.page.rawValue)|\(model.agents.sessions.count)|\(model.reply.isEmpty)|\(model.cards.count)|\(model.askText.isEmpty)|\(model.meeting.active)|\(model.music != nil)"
    }

    @ViewBuilder private func contentBody(level: Int) -> some View {
        VStack(alignment: .leading, spacing: IslandMetrics.pad) {
            let h = hero
            if compactPage {
                // v7r: the greeting belongs to Home; Agents and Shelf get a one-line title with the eyes mark.
                PageHeader(page: model.page, agents: model.agents.sessions.count, shelf: model.galleryShelf,
                           color: heroColor, ns: headerNS)
            } else {
                HeroRow(mode: h.0, color: heroColor, title: h.1, subtitle: h.2,
                        titleLines: model.phase == .rest ? 1 : 2, subtitleLines: model.moment != nil ? 2 : 1,
                        quiet: (model.phase == .speaking || model.phase == .done) && recovery == nil, ns: headerNS,
                        compact: level >= 4 && model.phase == .rest && model.moment == nil,
                        ear: avatarNS, toEar: model.phase == .speaking || model.phase == .done)
            }
            if !(model.phase == .rest && model.moment != nil && model.moment?.quote == nil) {
                HUDRule()
            }
            switch model.phase {
            case .attention where recovery == .signIn:
                SignInSteps(accent: heroColor)
            case .attention(let msg):
                Text(msg).font(.system(size: Typo.bodySize)).foregroundColor(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            case .thinking:
                TraceList(steps: model.trace, color: heroColor).transition(.swap)
            case .done where recovery == .unheard:
                AskField(model: model, placeholder: Recovery.typeInstead, onAsk: onAsk)
            case .speaking, .done:
                AnswerView(text: model.reply,
                           room: IslandMetrics.answerRoom(screen: model.screenHeight, bar: model.barHeight,
                                                          done: model.phase == .done, widgets: !model.widgets.isEmpty),
                           streaming: model.phase == .speaking)
                    .transition(.swap)
                if !model.widgets.isEmpty { FittedWidgets(widgets: model.widgets) }
                if model.phase == .done {
                    actions
                    AskField(model: model, placeholder: "Reply to Wren…", onAsk: onAsk)
                }
            case .rest where model.tourOn:
                FirstRunView(tour: FirstRun.shared, keyName: model.pttName)
            case .rest where model.moment != nil:
                if let q = model.moment?.quote { QuoteView(quote: q, size: Typo.quoteSize, dim: false) }
            case .rest:
                // v6 pages (Pages.swift): Home = NOW · NEXT · LAST (Home.swift), the ask field and cards; Agents; Shelf.
                IslandPages(model: model, level: level) {
                    HomeZones(model: model, maxNow: level >= 5 ? 1 : (level >= 3 ? 2 : IslandMetrics.homeNowRows))
                    restPanel(agents: false, home: true, chips: level < 1, footer: level < 2)
                }
            case .listening, .transcribing:
                restPanel()
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var heardLine: some View {
        if !model.heard.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "waveform").font(.system(size: Typo.microSize, weight: .semibold))
                    .foregroundColor(.white.opacity(0.35))
                Text(model.heard)
                    .font(.hud(.body, .regular))
                    .foregroundColor(.white.opacity(0.5))
                    .lineLimit(2)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            PillButton(title: model.copied ? "Copied" : "Copy",
                       symbol: model.copied ? "checkmark" : "doc.on.doc", action: onCopy)
            PillButton(title: "Float", symbol: "rectangle.on.rectangle", action: { FloatHub.floatCurrent() })
            PillButton(title: "Dismiss", symbol: "xmark", action: onDismiss)
            Spacer()
        }
        .padding(.top, 2)
    }

    private var compactMode: ReactorMode {
        switch model.phase {
        case .listening, .dictating: return .listening
        case .transcribing, .dictProcessing, .thinking: return .thinking
        case .speaking: return .speaking
        case .dictDone, .done: return .done
        case .attention, .dictFailed: return .attention
        case .rest: return model.dayPhase == .night ? .sleep : .idle
        }
    }

    private var compactColor: Color {
        switch model.phase {
        case .listening: return coral
        case .dictating, .dictProcessing, .dictDone: return mint
        case .attention, .dictFailed: return amber
        case .rest where model.cards.contains { $0.draft != nil }: return amber
        default: return model.dayPhase.accent
        }
    }

    private var heroColor: Color {
        switch model.phase {
        case .attention: return amber
        default: return model.dayPhase.accent
        }
    }

    @ViewBuilder private var insightList: some View {
        if model.meeting.active && !model.insights.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("From this meeting").font(.hud(.body, .semibold)).foregroundColor(.white.opacity(0.7))
                ForEach(model.insights.prefix(5)) { ins in
                    Button { onAsk("From the meeting I'm in: \(ins.text) Tell me more, briefly.") } label: {
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: ins.symbol).font(.system(size: Typo.metaSize, weight: .semibold))
                                .foregroundColor(ins.kind == "risk" ? amber : model.dayPhase.accent).frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ins.text).font(.hud(.body, .regular)).foregroundColor(.white.opacity(0.88))
                                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                                if let src = ins.source, !src.isEmpty, src != "null" {
                                    Text((src as NSString).lastPathComponent).font(.hud(.caption, .regular)).foregroundColor(.white.opacity(0.35))
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// `home`: Home's LAST row already shows the answer, so it isn't echoed here. `chips` and `footer` are the parts that
    /// give way first when the sheet is out of room (see `content`).
    @ViewBuilder private func restPanel(agents: Bool = true, home: Bool = false, chips: Bool = true, footer: Bool = true) -> some View {
        insightList
        if agents { AgentRows(model: model) }
        if let m = model.music { NowPlayingRow(song: m, accent: model.dayPhase.accent) }
        AskField(model: model, placeholder: model.meeting.active ? "Ask quietly, or type /" : "Ask Wren anything, or type /", onAsk: onAsk)
        if model.askText.isEmpty && chips { suggestions }
        if model.cards.isEmpty && footer {
            if !model.meeting.active {
                HStack(spacing: 14) {
                    HStack(spacing: 7) {
                        Keycap(text: model.pttName)
                        Text("Ask Wren").font(.hud(.body, .regular)).foregroundColor(.white.opacity(0.62))
                    }
                    HStack(spacing: 7) {
                        Keycap(text: FnMonitor.key.name)
                        Text("Dictate anywhere").font(.hud(.body, .regular)).foregroundColor(.white.opacity(0.62))
                    }
                    FindKey()   // "/ Every command" (Findable.swift)
                }
            }
            if !model.reply.isEmpty {
                if !home { HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: Typo.microSize, weight: .semibold))
                        .foregroundColor(.white.opacity(0.3))
                    Text(model.reply).font(.hud(.body, .regular)).foregroundColor(.white.opacity(0.62))
                        .lineLimit(3)
                } }
            } else if !model.meeting.active {
                FindHint(phase: model.dayPhase)   // the quote keeps the evening; by day the "/" key says it (Findable.swift)
            }
        } else if !model.cards.isEmpty {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(model.cards.prefix(8)) { c in
                        CardRow(card: c, open: model.openCard == c.id,
                                busy: c.draft.map { model.busyDrafts.contains($0) } ?? false || c.state == "working",
                                onTap: { onCard(c) }, onClose: { onCloseCard(c) },
                                onApprove: { onDraft("approve", c) }, onSkip: { onDraft("skip", c) })
                    }
                }
            }
            .frame(maxHeight: 336)
            .fixedSize(horizontal: false, vertical: model.cards.count <= 4)
            if pendingDrafts > 0 {
                Text(pendingDrafts == 1 ? "1 draft is waiting for you. Nothing is sent until you approve it."
                                        : "\(pendingDrafts) drafts are waiting for you. Nothing is sent until you approve.")
                    .font(.system(size: Typo.metaSize)).foregroundColor(.white.opacity(0.58))
            }
        }
    }

    /// The call you're in: what it is, how long it's run, and that Wren stays quiet.
    private var meetingRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "phone.fill")
                .font(.system(size: Typo.metaSize, weight: .semibold))
                .foregroundColor(mint)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(mint.opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text(model.meeting.title ?? "Call in \(model.meeting.app ?? "progress")")
                    .font(.hud(.body, .semibold)).foregroundColor(.white.opacity(0.92)).lineLimit(1)
                Text("\(model.meeting.app ?? "Call") · answers stay on screen · hidden when you share")
                    .font(.system(size: Typo.metaSize)).foregroundColor(.white.opacity(0.48)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    /// Context-aware one-tap questions (answered silently, like typed ones): the app you were in (ContextChips),
    /// else the fixed set below.
    @ViewBuilder private var suggestions: some View {
        if !ContextChips.chips(model.contextActions).isEmpty {
            ContextChipRow(actions: model.contextActions, onTap: model.onContextAction)
        } else {
            fixedSuggestions
        }
    }

    private var fixedSuggestions: some View {
        // Short labels; each sends a fuller question.
        let items: [(String, String)] = model.meeting.active
            ? [("Brief me", "Brief me on the meeting I'm in now: who's in it, what's open with them, and what I should push for."),
               ("Open items", "What's open in Jira or waiting on the people in this meeting?"),
               ("What to raise", "Given this meeting and my current priorities, what should I raise?")]
            : (model.cards.contains { $0.draft != nil }
                ? [("Waiting on me", "What's waiting on me right now?"),
                   ("Next up", "What's next on my calendar today, and what should I prepare?"),
                   ("My drafts", "Summarise the debrief drafts waiting for my approval.")]
                : [("Next up", "What's next on my calendar today, and what should I prepare?"),
                   ("Waiting on me", "What's waiting on me right now?"),
                   ("Risks this week", "What are the biggest risks for my team this week?")])
        return HStack(spacing: 6) {
            ForEach(items, id: \.0) { item in
                SuggestionChip(text: item.0) { onAsk(item.1) }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Pieces

/// The hardware notch's silhouette: flush top edge, concave "ears" where it meets the
/// menu bar (topRadius), rounded bottom corners (bottomRadius). Both radii animate.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    /// No notch to grow from: a rounded shape of its own (a capsule when short), not a fake notch.
    var floating = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        if floating {
            return RoundedRectangle(cornerRadius: min(bottomRadius, rect.height / 2), style: .continuous).path(in: rect)
        }
        let t = min(topRadius, rect.width / 4)
        let b = min(bottomRadius, rect.height / 2, (rect.width - 2 * t) / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // left ear: curves inward from the menu bar line
        p.addQuadCurve(to: CGPoint(x: rect.minX + t, y: rect.minY + t),
                       control: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t + b, y: rect.maxY),
                       control: CGPoint(x: rect.minX + t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - t, y: rect.maxY - b),
                       control: CGPoint(x: rect.maxX - t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                       control: CGPoint(x: rect.maxX - t, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

/// Wren's face: an orb with two eyes. It blinks, looks toward your pointer, widens
/// when listening, glances up while thinking, squints happily when done, and gets
/// sleepy at night. Nothing animates unless the notch is visible. No blur layers.
struct Orb: View {
    @ObservedObject var model: NotchModel
    @ObservedObject private var meter = LevelMeter.shared
    @ObservedObject private var gaze = Gaze.shared

    private var color: Color {
        switch model.phase {
        case .listening: return coral
        case .dictating, .dictProcessing, .dictDone: return mint
        case .attention, .dictFailed: return amber
        case .rest: return model.cards.contains { $0.draft != nil } ? amber : model.dayPhase.accent
        default: return model.dayPhase.accent
        }
    }

    private var working: Bool {
        model.phase == .thinking || model.phase == .transcribing || model.phase == .dictProcessing
    }
    private var live: Bool {
        model.phase == .listening || model.phase == .speaking || model.phase == .dictating
    }

    var body: some View {
        let fps: Double = (working || live) ? 30 : 15
        TimelineView(.animation(minimumInterval: 1 / fps, paused: !model.visible)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let boopAge = tl.date.timeIntervalSince(gaze.boop)
            let squish: CGFloat = boopAge < 0.35 && !Motion.reduce ? 1 - 0.14 * CGFloat(sin(boopAge / 0.35 * .pi)) : 1
            let size: CGFloat = (model.isOpen ? 15 : 13) + (live ? meter.level * 3 : 0)
            ZStack {
                Circle().fill(color.opacity(0.2)).frame(width: size + 6, height: size + 6)
                Circle()
                    .fill(RadialGradient(colors: [.white.opacity(0.95), color, color.opacity(0.8)],
                                         center: UnitPoint(x: 0.3, y: 0.25), startRadius: 0, endRadius: size * 0.75))
                    .frame(width: size, height: size)
                Eyes(expression: expression(t: t, boopAge: boopAge), size: size)
                if working {
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .frame(width: size + 7, height: size + 7)
                        .rotationEffect(.radians(Motion.reduce ? 0 : t * 4.2))
                }
            }
            .scaleEffect(x: 2 - squish, y: squish)
            .frame(width: 22, height: 22)
        }
        .accessibilityLabel("Wren")
    }

    private func expression(t: Double, boopAge: Double) -> Eyes.Expression {
        if boopAge < 0.9 { return .happy }
        let calm = Motion.reduce
        // Two incommensurate cycles give an irregular, natural blink.
        let blink = !calm && ((t.truncatingRemainder(dividingBy: 4.7) < 0.12)
                              || (t.truncatingRemainder(dividingBy: 11.3) < 0.1))
        let gx = calm ? 0 : gaze.x, gy = calm ? 0 : gaze.y
        switch model.phase {
        case .listening: return .open(height: 1.25, dx: gx * 0.5, dy: -0.4, blink: false)
        case .dictating: return .open(height: 1.0, dx: 0, dy: 0.6, blink: blink)
        case .transcribing, .dictProcessing: return .open(height: 0.9, dx: -0.4, dy: 0.5, blink: false)
        case .thinking:
            let side: CGFloat = calm ? 0.5 : (sin(t * 1.4) > 0 ? 0.7 : -0.3)
            return .open(height: 1.0, dx: side, dy: -0.7, blink: blink)
        case .speaking: return .open(height: 0.85 + meter.level * 0.4, dx: gx * 0.6, dy: gy * 0.4, blink: blink)
        case .done, .dictDone: return .happy
        case .attention, .dictFailed: return .open(height: 1.3, dx: 0, dy: -0.2, blink: false)
        case .rest:
            if model.dayPhase == .night && !model.isOpen { return .sleepy }
            return .open(height: 1.0, dx: gx, dy: gy, blink: blink)
        }
    }
}

struct Eyes: View {
    enum Expression: Equatable {
        case open(height: CGFloat, dx: CGFloat, dy: CGFloat, blink: Bool)
        case happy, sleepy
    }
    var expression: Expression
    var size: CGFloat
    private let ink = Color(red: 0.04, green: 0.06, blue: 0.12)

    var body: some View {
        let w = size * 0.15, gap = size * 0.21
        HStack(spacing: gap) {
            eye(w: w); eye(w: w)
        }
        .offset(x: offset.dx * size * 0.09, y: offset.dy * size * 0.07 - size * 0.02)
        .animation(Motion.reduce ? nil : Motion.interactive, value: expression)
    }

    private var offset: (dx: CGFloat, dy: CGFloat) {
        if case let .open(_, dx, dy, _) = expression { return (dx, dy) }
        return (0, 0)
    }

    @ViewBuilder private func eye(w: CGFloat) -> some View {
        switch expression {
        case let .open(height, _, _, blink):
            Capsule().fill(ink).frame(width: w, height: blink ? w * 0.35 : size * 0.3 * height)
        case .happy:  // ^ ^
            HappyArc().stroke(ink, style: StrokeStyle(lineWidth: w * 0.75, lineCap: .round))
                .frame(width: w * 1.6, height: w * 0.9)
        case .sleepy: // half-closed lids
            Capsule().fill(ink).frame(width: w * 1.25, height: w * 0.4).offset(y: size * 0.04)
        }
    }
}

private struct HappyArc: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.6))
        return p
    }
}

/// Audio level as four bars. Height follows the real level (smoothed upstream),
/// with a little per-bar phase so it reads as voice; no glow, no shadow.
struct Bars: View {
    @ObservedObject private var meter = LevelMeter.shared
    @ObservedObject private var live = NotchLive.shared
    var color: Color

    private func barHeight(_ i: Int, _ t: Double) -> CGFloat {
        let di = Double(i)
        let wobble: Double = 0.6 + 0.4 * sin(t * (6.5 + di * 1.9) + di * 1.4)
        let center: Double = (i == 1 || i == 2) ? 1.0 : 0.72
        let level = Double(meter.level)
        return CGFloat(3.0 + level * 13.0 * wobble * center)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: Motion.reduce || !live.on)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule().fill(color).frame(width: 2.5, height: barHeight(i, t))
                }
            }
            .frame(height: 18)
        }
    }
}

/// Static "you're in a call" mark for the right ear. No animation: zero cost once drawn.
struct InCallDot: View {
    private let green = Color(red: 0.15, green: 0.80, blue: 0.25) // macOS's own in-use green
    var body: some View {
        Circle().fill(green).frame(width: 6, height: 6)
            .overlay(Circle().stroke(green.opacity(0.3), lineWidth: 3).frame(width: 10, height: 10))
            .accessibilityLabel("In a call")
    }
}

/// A greeting, a wrap-up or a nudge: one clear line of purpose, optional quote.
struct MomentView: View {
    var moment: NotchMoment
    var accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: moment.symbol).font(.system(size: Typo.bodySize, weight: .semibold)).foregroundColor(accent)
                Text(moment.title).font(.system(size: Typo.titleSize, weight: .semibold)).foregroundColor(.white.opacity(0.95))
                    .lineLimit(1)
            }
            if let line = moment.line {
                Text(line).font(.hud(.body, .regular)).foregroundColor(.white.opacity(0.66))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let q = moment.quote { QuoteView(quote: q, size: Typo.quoteSize, dim: false).padding(.top, 2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Quotes get their own voice (New York italic) so they read as words, not interface.
struct QuoteView: View {
    var quote: Quote
    var size: CGFloat
    var dim: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("“\(quote.text)”")
                .font(Typo.quote(size))
                .foregroundColor(.white.opacity(dim ? 0.55 : 0.86))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            if let a = quote.author {
                Text(a).font(.system(size: size - IslandMetrics.quoteAuthorStep, weight: .medium))
                    .foregroundColor(.white.opacity(dim ? 0.35 : 0.5))
            }
        }
    }
}

struct SuggestionChip: View {
    var text: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: Typo.metaSize, weight: .medium))
                .foregroundColor(.white.opacity(hover ? 0.92 : 0.66))
                .lineLimit(1)
                .fixedSize()   // a chip is never cut mid-word; labels are kept short instead
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(hover ? 0.12 : 0.06)))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

struct Spinner: View {
    @ObservedObject private var live = NotchLive.shared
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !live.on)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(ion)
                        .frame(width: 4, height: 4)
                        .opacity(0.3 + 0.7 * max(0, sin(t * 5 - Double(i) * 0.7)))
                }
            }
        }
    }
}

struct Shimmer: View {
    @ObservedObject private var live = NotchLive.shared
    var text: String
    var base: Color
    var size: CGFloat = 12

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !live.on)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let x = CGFloat((t * 0.7).truncatingRemainder(dividingBy: 1.6)) - 0.3
            Text(text).font(.system(size: size, weight: .semibold)).foregroundColor(base)
                .overlay(
                    LinearGradient(colors: [.clear, .white, .clear],
                                   startPoint: UnitPoint(x: x - 0.25, y: 0.5),
                                   endPoint: UnitPoint(x: x + 0.25, y: 0.5))
                        .mask(Text(text).font(.system(size: size, weight: .semibold)))
                )
                .lineLimit(1)
        }
    }
}

struct ActivityRow: View {
    var activity: NotchActivity

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: activity.symbol)
                .font(.hud(.body, .semibold))
                .foregroundColor(ion)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ion.opacity(0.14)))
            Shimmer(text: activity.text, base: .white.opacity(0.75), size: Typo.bodySize)
            Spacer(minLength: 0)
        }
        .id(activity.text)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}

struct PillButton: View {
    var title: String
    var symbol: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: Typo.microSize, weight: .semibold))
                Text(title).font(.hud(.footnote, .medium))
            }
            .foregroundColor(.white.opacity(hover ? 0.95 : 0.7))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(hover ? 0.16 : 0.09)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct ApproveButton: View {
    var title: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "checkmark").font(.system(size: Typo.microSize, weight: .bold))
                Text(title).font(.hud(.footnote, .semibold))
            }
            .foregroundColor(.black.opacity(0.85))
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Capsule().fill(ion.opacity(hover ? 1 : 0.88)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct Chip: View {
    var text: String
    var body: some View {
        Text(text)
            .font(Typo.meta)
            .foregroundStyle(IslandInk.meta)
            .lineLimit(1)
            .padding(.horizontal, IslandMetrics.chipPadH).padding(.vertical, IslandMetrics.chipPadV)
            .background(Capsule().fill(IslandMetrics.fill1))
    }
}

struct Elapsed: View {
    var since: Date?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let s = Int(tl.date.timeIntervalSince(since ?? tl.date))
            Text(s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s")
                .font(.hud(.caption, .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.38))
                .contentTransition(.numericText())
        }
    }
}

struct Keycap: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.hud(.caption, .semibold))
            .foregroundColor(.white.opacity(0.8))
            .padding(.horizontal, 6).padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.5))
    }
}

struct CardRow: View {
    var card: NotchCard
    var open: Bool
    var busy: Bool = false
    var onTap: () -> Void
    var onClose: () -> Void
    var onApprove: () -> Void = {}
    var onSkip: () -> Void = {}
    @State private var hover = false

    private var style: (String, Color) {
        switch card.kind ?? "note" {
        case "meeting": return ("calendar", ion)
        case "artifact": return ("doc.richtext", violet)
        case "jira": return ("checklist", Color(red: 0.42, green: 0.62, blue: 1.0))
        case "person": return ("person.fill", mint)
        case "alert": return ("bell.badge.fill", amber)
        case "detail": return ("text.alignleft", .white.opacity(0.8))
        case "draft": return (card.state == "failed" ? "exclamationmark.arrow.circlepath" : "square.and.pencil",
                              card.state == "failed" ? amber : violet)
        default: return ("sparkle", .white.opacity(0.8))
        }
    }

    /// A meeting card carrying a call link (pre-flight adds Teams/Zoom/Meet links from your calendar).
    private var isJoinable: Bool {
        guard card.kind == "meeting", let u = card.url?.lowercased() else { return false }
        return ["teams.microsoft", "zoom.us", "meet.google", "webex"].contains { u.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: style.0)
                    .font(.hud(.footnote, .semibold))
                    .foregroundColor(style.1)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(style.1.opacity(0.15)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(card.title).font(.hud(.body, .semibold))
                        .foregroundColor(.white.opacity(0.92)).lineLimit(1)
                    if let s = card.subtitle {
                        Text(s).font(.system(size: Typo.metaSize)).foregroundColor(.white.opacity(0.48)).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if hover {
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: Typo.microSize, weight: .bold))
                            .foregroundColor(.white.opacity(0.55))
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color.white.opacity(0.1)))
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                    .transition(.opacity)
                }
                if isJoinable {
                    // The call link from your calendar: one click, no hunting in Teams.
                    Button(action: onTap) {
                        HStack(spacing: 5) {
                            Image(systemName: "video.fill").font(.system(size: Typo.microSize, weight: .bold))
                            Text("Join").font(.hud(.footnote, .semibold))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(mint))
                    }
                    .buttonStyle(.plain)
                    .help("Join the call")
                    .accessibilityLabel("Join \(card.title)")
                } else {
                    Image(systemName: card.url != nil ? "arrow.up.right" : (open ? "chevron.up" : "chevron.down"))
                        .font(.system(size: Typo.microSize, weight: .bold))
                        .foregroundColor(.white.opacity(card.url != nil || card.body != nil ? 0.5 : 0))
                }
            }
            if open, let b = card.body {
                Text(b).font(.hud(.body, .regular)).lineSpacing(2)
                    .foregroundColor(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.leading, 36)
                    .transition(.opacity)
            }
            if card.draft != nil {
                HStack(spacing: 8) {
                    if busy {
                        Spinner()
                        Text("Working…").font(.hud(.footnote, .medium)).foregroundColor(.white.opacity(0.55))
                    } else {
                        ApproveButton(title: card.action ?? "Approve", action: onApprove)
                        PillButton(title: "Skip", symbol: "xmark", action: onSkip)
                        if card.body != nil && !open {
                            Text("Click to read the draft").font(.hud(.caption, .regular)).foregroundColor(.white.opacity(0.32))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 36)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(hover ? 0.08 : 0.045)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onHover { h in withAnimation(Motion.hover) { hover = h } }
    }
}

// MARK: - Typing to Wren

/// A non-activating panel that can still take keyboard focus for the ask field,
/// without bringing Wren to the front or stealing your app's activation.
/// SwiftUI host that acts on the first click even though the panel isn't key.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Invisible to the eye (alpha 0.004 so macOS still routes clicks to it), visible to the pointer.
final class CatcherView: NSView {
    var onEnter: () -> Void = {}
    var onClick: () -> Void = {}
    var onRightClick: () -> Void = {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { onEnter() }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func rightMouseDown(with event: NSEvent) { onRightClick() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.004).setFill()
        dirtyRect.fill()
    }
}

final class KeyablePanel: NSPanel {
    var onEscape: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { resignKey(); onEscape() } // Esc
}

struct AskField: View {
    @ObservedObject var model: NotchModel
    var placeholder: String
    var onAsk: (String) -> Void
    @State private var focused = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.cursor").font(.system(size: Typo.metaSize, weight: .semibold))
                .foregroundColor(.white.opacity(focused ? 0.7 : 0.35))
            TextField(placeholder, text: $model.askText, onEditingChanged: { focused = $0 }, onCommit: submit)
                .textFieldStyle(.plain)
                .font(.hud(.body, .regular))
                .foregroundColor(.white.opacity(0.92))
            if !model.askText.isEmpty {
                Button(action: submit) {
                    Image(systemName: "arrow.up").font(.system(size: Typo.microSize, weight: .bold)).foregroundColor(.black)
                        .frame(width: 20, height: 20).background(Circle().fill(model.dayPhase.accent))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send")
                .transition(.scale.combined(with: .opacity))
            } else {
                Text("Answers on screen").font(Typo.micro).foregroundStyle(IslandInk.micro)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(focused ? 0.09 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(Color.white.opacity(focused ? 0.16 : 0.05), lineWidth: 0.6))
        .animation(Motion.state, value: model.askText.isEmpty)
        .slashCommands(model)   // "/" lists every command and this app's questions (Findable.swift)
    }

    private func submit() {
        if Slash.take(model) { return }   // Return on the "/" list picks the highlighted row
        let q = model.askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        model.askText = ""
        DispatchQueue.main.async { model.askText = "" } // the field editor can re-sync after commit
        onAsk(q)
    }
}


/// Widgets sized to their content, scrolling only past 380 pt.
struct FittedWidgets: View {
    var widgets: [WrenWidget]
    @State private var height: CGFloat = 60

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            WidgetStack(widgets: widgets)
                .background(GeometryReader { g in
                    Color.clear.preference(key: WidgetHeightKey.self, value: g.size.height)
                })
        }
        .onPreferenceChange(WidgetHeightKey.self) { h in
            withAnimation(Motion.content) { height = min(max(h, 30), 380) }
        }
        .frame(height: height)
    }
}

private struct WidgetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
