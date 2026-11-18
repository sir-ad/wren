// NotchHUD — Jarvis's ambient surface. A black "island" anchored to the top
// centre of the screen that blends into the notch (or the menu bar on Macs
// without one). It rests as a small glowing orb, widens while you talk,
// drops open while Claude works and speaks, and shows cards pushed by
// `jarvis-card` (meeting pre-flight, details Claude wants you to see).
//
// Drop-in replacement for JarvisHUD: show(mode) / hide() / setLevel(_:) keep
// working, plus heard/reply/activity/attention hooks used by AppDelegate.

import AppKit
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
final class LevelMeter: ObservableObject {
    static let shared = LevelMeter()
    @Published var level: CGFloat = 0
}

final class NotchModel: ObservableObject {
    @Published var phase: NotchPhase = .rest
    @Published var level: CGFloat = 0
    @Published var heard = ""
    @Published var reply = ""
    @Published var activity: NotchActivity?
    @Published var cards: [NotchCard] = []
    @Published var hovering = false
    @Published var peeking = false
    @Published var openCard: String?
    @Published var copied = false
    @Published var busyDrafts = Set<String>()
    @Published var sharing = false          // screen share detected → never drawn
    @Published var contextApp: String?      // app Jarvis was asked from
    @Published var dictApp: String?         // app dictation will type into
    @Published var dictLocked = false
    @Published var polish = false
    @Published var turnStart: Date?
    @Published var widgets: [JarvisWidget] = []
    @Published var askText = ""

    var pttName = "Right ⌥"
    var notchWidth: CGFloat = 0 // 0 = no physical notch
    var barHeight: CGFloat = 32

    var isOpen: Bool {
        switch phase {
        case .thinking, .speaking, .done, .attention: return true
        case .rest: return hovering || peeking
        default: return false
        }
    }
    var isWide: Bool { phase == .listening || phase == .transcribing || phase.isDictation }

    /// A meeting card that is about to start counts as "something active".
    var imminentCard: NotchCard? {
        cards.first { $0.kind == "meeting" && ($0.title.hasPrefix("Now") || $0.title.hasPrefix("In 1 min") || $0.title.hasPrefix("In 2 min")) }
    }

    /// Ambient: nothing is drawn unless something is happening.
    var visible: Bool {
        if sharing { return false }
        return phase != .rest || hovering || peeking || imminentCard != nil
    }
}

// MARK: - Controller (same surface as the old JarvisHUD)

final class JarvisHUD {
    enum Mode { case recording, transcribing, thinking, speaking }

    let model = NotchModel()
    var onDismissCard: ((String) -> Void)?
    /// Typed question from the notch's ask field.
    var onAsk: ((String) -> Void)?

    private var panel: NSPanel?
    private var islandRect: CGRect = .zero // window coords, top-left origin
    private var pollTimer: Timer?
    private var hoverSince: Date?
    private var collapseWork: DispatchWorkItem?
    private var peekWork: DispatchWorkItem?
    private let cards = CardFeed()

    private let windowSize = CGSize(width: 700, height: 720)

    init() {
        DispatchQueue.main.async { self.setUp() }
    }

    /// No sounds while a screen share is detected (they'd be heard in the call).
    private func chime(_ name: String) {
        guard !model.sharing else { return }
        NSSound(named: name)?.play()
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

    func addWidgets(_ ws: [JarvisWidget]) {
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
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
        }
    }

    func setReply(_ text: String) {
        DispatchQueue.main.async { self.model.reply = text }
    }

    func setActivity(_ activity: NotchActivity?) {
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.2)) { self.model.activity = activity }
        }
    }

    func attention(_ message: String) {
        DispatchQueue.main.async {
            self.setPhase(.attention(message))
            self.scheduleCollapse(after: 8)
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
            if on {
                panel.orderOut(nil)          // gone from the window list, not just transparent
                self.model.hovering = false
                self.model.peeking = false
            } else {
                panel.orderFrontRegardless()
            }
        }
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
        // JARVIS_ALLOW_CAPTURE=1 is only for taking screenshots of the UI during development.
        p.sharingType = ProcessInfo.processInfo.environment["JARVIS_ALLOW_CAPTURE"] == "1" ? .readOnly : .none

        let root = NotchRoot(
            model: model,
            onRect: { [weak self] r in self?.islandRect = r },
            onCopy: { [weak self] in self?.copyReply() },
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
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: windowSize)
        p.contentView = host
        panel = p
        place()
        p.orderFrontRegardless()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in self?.place() }

        cards.onChange = { [weak self] list, added in
            guard let self else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) { self.model.cards = list }
            if added, self.model.phase == .rest, !self.model.sharing { self.peek() }
        }
        cards.start()

        // 20 Hz pointer poll: hover-to-open and click-through outside the island.
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.pollPointer() }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func place() {
        guard let panel else { return }
        let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 })
            ?? NSScreen.screens.first ?? NSScreen.main
        guard let s = screen else { return }
        let bar = s.frame.maxY - s.visibleFrame.maxY
        model.barHeight = max(24, s.safeAreaInsets.top > 0 ? s.safeAreaInsets.top : bar)
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea, s.safeAreaInsets.top > 0 {
            model.notchWidth = s.frame.width - l.width - r.width
        } else {
            model.notchWidth = 0
        }
        panel.setFrame(NSRect(x: s.frame.midX - windowSize.width / 2,
                              y: s.frame.maxY - windowSize.height,
                              width: windowSize.width, height: windowSize.height),
                       display: true)
    }

    private func pollPointer() {
        guard let panel, !model.sharing else { return }
        let m = NSEvent.mouseLocation
        let f = panel.frame
        // islandRect is in SwiftUI (top-left) coords inside the window.
        var r = CGRect(x: f.minX + islandRect.minX,
                       y: f.maxY - islandRect.maxY,
                       width: islandRect.width, height: islandRect.height)
            .insetBy(dx: -4, dy: -4)
        if !model.visible {
            // Invisible at rest: a slim hot zone at the top centre wakes it.
            r = CGRect(x: f.midX - 90, y: f.maxY - model.barHeight, width: 180, height: model.barHeight)
        }
        let inside = r.contains(m)
        let interactive = inside && model.visible
        if panel.ignoresMouseEvents == interactive { panel.ignoresMouseEvents = !interactive }

        if inside {
            if hoverSince == nil { hoverSince = Date() }
            let dwell = model.visible ? 0.12 : 0.35 // deliberate dwell before an invisible notch appears
            if !model.hovering, let s = hoverSince, Date().timeIntervalSince(s) > dwell {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { model.hovering = true }
                collapseWork?.cancel()
            }
        } else {
            hoverSince = nil
            if panel.isKeyWindow { return }   // typing in the ask field: stay open
            if model.hovering {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { model.hovering = false }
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
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            model.phase = p
            model.peeking = false
        }
    }

    private func scheduleCollapse(after seconds: Double) {
        collapseWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.model.hovering else { return }
            switch self.model.phase {
            case .done, .attention, .dictDone, .dictFailed: self.setPhase(.rest)
            default: break
            }
        }
        collapseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private func peek() {
        peekWork?.cancel()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { model.peeking = true }
        chime("Pop")
        let w = DispatchWorkItem { [weak self] in
            withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { self?.model.peeking = false }
        }
        peekWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: w)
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
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
            model.hovering = false
            model.peeking = false
            model.phase = .rest
        }
    }

    /// Approve/Skip a debrief draft. Only a fixed binary, a fixed verb and a
    /// validated id are ever executed: card files can't run arbitrary commands.
    private func runDraft(_ verb: String, _ card: NotchCard) {
        guard verb == "approve" || verb == "skip",
              let id = card.draft,
              id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil,
              !model.busyDrafts.contains(id) else { return }
        let tool = NSString(string: "~/.local/bin/jarvis-debrief").expandingTildeInPath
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
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                model.openCard = model.openCard == card.id ? nil : card.id
            }
        }
    }
}

// MARK: - Card feed (~/.jarvis/cards.json, written by `jarvis-card`)

final class CardFeed {
    var onChange: (([NotchCard], Bool) -> Void)?
    private let url = URL(fileURLWithPath: NSString(string: "~/.jarvis/cards.json").expandingTildeInPath)
    private var lastStamp: Date?
    private var known = Set<String>()
    private var timer: Timer?

    func start() {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        load(initial: true)
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.load(initial: false) }
        RunLoop.main.add(t, forMode: .common)
        timer = t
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

    /// Goes through jarvis-card so every writer shares one lock (no lost updates).
    func remove(_ id: String) {
        guard id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else { return }
        let tool = NSString(string: "~/.local/bin/jarvis-card").expandingTildeInPath
        DispatchQueue.global(qos: .userInitiated).async {
            var env = ProcessInfo.processInfo.environment
            env["JARVIS_CARD_TRUSTED"] = "1" // removing a draft card you dismissed yourself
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

// MARK: - Views

private let ion = Color(red: 0.42, green: 0.84, blue: 1.0)
private let coral = Color(red: 1.0, green: 0.42, blue: 0.36)
private let amber = Color(red: 1.0, green: 0.74, blue: 0.30)
private let violet = Color(red: 0.70, green: 0.58, blue: 1.0)
private let mint = Color(red: 0.45, green: 0.90, blue: 0.62)

struct NotchRoot: View {
    @ObservedObject var model: NotchModel
    var onRect: (CGRect) -> Void
    var onCopy: () -> Void
    var onDismiss: () -> Void
    var onCard: (NotchCard) -> Void
    var onCloseCard: (NotchCard) -> Void
    var onDraft: (String, NotchCard) -> Void
    var onAsk: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Island(model: model, onCopy: onCopy, onDismiss: onDismiss,
                   onCard: onCard, onCloseCard: onCloseCard, onDraft: onDraft, onAsk: onAsk)
                .background(GeometryReader { g in
                    Color.clear.preference(key: RectKey.self, value: g.frame(in: .named("root")))
                })
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: "root")
        .onPreferenceChange(RectKey.self) { onRect($0) }
    }
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct RectKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

struct Island: View {
    @ObservedObject var model: NotchModel
    var onCopy: () -> Void
    var onDismiss: () -> Void
    var onCard: (NotchCard) -> Void
    var onCloseCard: (NotchCard) -> Void
    var onDraft: (String, NotchCard) -> Void
    var onAsk: (String) -> Void

    private var width: CGFloat {
        let base = model.notchWidth > 0 ? model.notchWidth + 84 : 136
        if model.isOpen { return max(model.widgets.isEmpty ? 440 : 480, model.notchWidth + 230) }
        if model.phase.isDictation { return base + 190 }
        if model.isWide { return base + 150 }
        return base + (restLabel == nil ? 0 : 168)
    }

    private var bottomRadius: CGFloat { model.isOpen ? 26 : model.barHeight * 0.45 }

    private var pendingDrafts: Int { model.cards.filter { $0.draft != nil }.count }

    /// Compact label: the most time-sensitive card (meeting/alert), else the newest.
    private var restLabel: String? {
        guard model.phase == .rest, !model.isOpen else { return nil }
        if let c = model.imminentCard { return c.title }
        let urgent = model.cards.first { $0.kind == "meeting" || $0.kind == "alert" }
        return (urgent ?? model.cards.first)?.title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if model.isOpen {
                content
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                    .padding(.bottom, 16)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: -6)).animation(.easeOut(duration: 0.22).delay(0.06)),
                        removal: .opacity.animation(.easeIn(duration: 0.12))))
            }
        }
        .frame(width: width, alignment: .top)
        .background(
            NotchShape(bottomRadius: bottomRadius, flare: 7)
                .fill(Color.black)
                .shadow(color: .black.opacity(model.isOpen ? 0.5 : 0), radius: 22, y: 10)
        )
        .overlay(
            // hairline glass edge so the open panel reads on dark wallpapers
            NotchShape(bottomRadius: bottomRadius, flare: 7)
                .stroke(LinearGradient(colors: [.white.opacity(0), .white.opacity(model.isOpen ? 0.13 : 0.05)],
                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
        )
        .clipShape(NotchShape(bottomRadius: bottomRadius, flare: 7))
        .opacity(model.visible ? 1 : 0)
        .scaleEffect(x: model.visible ? 1 : 0.6, y: model.visible ? 1 : 0.4, anchor: .top)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: model.isOpen)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: model.isWide)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: restLabel)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: model.visible)
        .environment(\.colorScheme, .dark)
    }

    // Header: left ear | (notch gap) | right ear, exactly menu-bar height.
    private var header: some View {
        HStack(spacing: 8) {
            Orb(model: model)
            leftLabel
            Spacer(minLength: model.notchWidth > 0 ? model.notchWidth + 8 : 6)
            rightAccessory
        }
        .padding(.leading, 7 + 10)
        .padding(.trailing, 7 + 12)
        .frame(height: model.barHeight)
    }

    @ViewBuilder private var leftLabel: some View {
        switch model.phase {
        case .listening: label("Listening")
        case .transcribing: Shimmer(text: "Catching that", base: .white.opacity(0.55))
        case .thinking: jarvisLabel("Working")
        case .speaking: jarvisLabel("Jarvis")
        case .done: jarvisLabel("Jarvis")
        case .attention: label("Needs you", color: amber)
        case .dictating:
            HStack(spacing: 6) {
                label(model.dictLocked ? "Hands-free" : "Dictating")
                if let app = model.dictApp { Chip(text: "→ " + app) }
            }
        case .dictProcessing:
            Shimmer(text: model.polish ? "Polishing" : "Writing", base: .white.opacity(0.6))
        case .dictDone(let s): label(s, color: mint)
        case .dictFailed(let s): label(s, color: amber)
        case .rest:
            if let t = restLabel {
                Text(t).font(.system(size: 12, weight: .medium)).foregroundColor(.white.opacity(0.85))
                    .lineLimit(1).transition(.opacity)
            } else if model.isOpen {
                label(model.cards.isEmpty ? "Jarvis" : "For you")
            }
        }
    }

    private func jarvisLabel(_ s: String) -> some View {
        HStack(spacing: 6) {
            label(s)
            if let app = model.contextApp { Chip(text: "from " + app) }
        }
    }

    private func label(_ s: String, color: Color = .white.opacity(0.88)) -> some View {
        Text(s).font(.system(size: 12, weight: .semibold)).foregroundColor(color)
            .lineLimit(1).transition(.opacity)
    }

    @ViewBuilder private var rightAccessory: some View {
        switch model.phase {
        case .listening: Bars(color: coral)
        case .dictating: Bars(color: mint)
        case .dictProcessing, .transcribing: Spinner()
        case .dictDone: Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundColor(mint)
        case .dictFailed: Image(systemName: "exclamationmark.circle.fill").font(.system(size: 13)).foregroundColor(amber)
        case .speaking: Bars(color: ion)
        case .thinking:
            HStack(spacing: 7) {
                Elapsed(since: model.turnStart)
                Spinner()
            }
        case .done:
            Text("⌥ to reply").font(.system(size: 10.5, weight: .medium)).foregroundColor(.white.opacity(0.4))
        case .attention: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundColor(amber)
        case .rest:
            if !model.cards.isEmpty {
                Text("\(model.cards.count)")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundColor(.black)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(Circle().fill(amber))
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    // Body ---------------------------------------------------------------------

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.phase {
            case .attention(let msg):
                Text(msg).font(.system(size: 13)).foregroundColor(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            case .thinking:
                heardLine
                ActivityRow(activity: model.activity ?? NotchActivity(symbol: "sparkles", text: "Thinking"))
            case .speaking, .done:
                heardLine
                ReplyText(text: model.reply)
                if !model.widgets.isEmpty { FittedWidgets(widgets: model.widgets) }
                if model.phase == .done {
                    actions
                    AskField(model: model, placeholder: "Reply to Jarvis…", onAsk: onAsk)
                }
            case .rest, .listening, .transcribing:
                restPanel
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var heardLine: some View {
        if !model.heard.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "waveform").font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white.opacity(0.35))
                Text(model.heard)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.5))
                    .lineLimit(2)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            PillButton(title: model.copied ? "Copied" : "Copy",
                       symbol: model.copied ? "checkmark" : "doc.on.doc", action: onCopy)
            PillButton(title: "Dismiss", symbol: "xmark", action: onDismiss)
            Spacer()
        }
        .padding(.top, 2)
    }

    @ViewBuilder private var restPanel: some View {
        AskField(model: model, placeholder: "Ask Jarvis anything…", onAsk: onAsk)
        if model.cards.isEmpty {
            HStack(spacing: 14) {
                HStack(spacing: 7) {
                    Keycap(text: model.pttName)
                    Text("Ask Jarvis").font(.system(size: 12.5)).foregroundColor(.white.opacity(0.62))
                }
                HStack(spacing: 7) {
                    Keycap(text: "fn")
                    Text("Dictate anywhere").font(.system(size: 12.5)).foregroundColor(.white.opacity(0.62))
                }
            }
            if !model.reply.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("LAST").font(.system(size: 9.5, weight: .semibold)).tracking(1.2)
                        .foregroundColor(.white.opacity(0.3))
                    Text(model.reply).font(.system(size: 12.5)).foregroundColor(.white.opacity(0.72))
                        .lineLimit(3)
                }
            }
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 6) {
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
            HStack(spacing: 6) {
                Keycap(text: model.pttName)
                Text(pendingDrafts > 0 ? "\(pendingDrafts) draft\(pendingDrafts == 1 ? "" : "s") wait for you · nothing is sent until you approve"
                                       : "Hold to ask about these")
                    .font(.system(size: 11)).foregroundColor(.white.opacity(0.4))
            }
        }
    }
}

// MARK: - Pieces

struct NotchShape: Shape {
    var bottomRadius: CGFloat
    var flare: CGFloat

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        // Top edge is flush with the screen; small outward flares at the top
        // corners melt the island into the menu bar like a physical notch.
        let r = min(bottomRadius, rect.height / 2, rect.width / 2 - flare)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + flare, y: rect.minY + flare),
                       control: CGPoint(x: rect.minX + flare, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + flare, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + flare + r, y: rect.maxY),
                       control: CGPoint(x: rect.minX + flare, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - flare - r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - flare, y: rect.maxY - r),
                       control: CGPoint(x: rect.maxX - flare, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - flare, y: rect.minY + flare))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                       control: CGPoint(x: rect.maxX - flare, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

struct Orb: View {
    @ObservedObject var model: NotchModel
    @ObservedObject private var meter = LevelMeter.shared

    private var color: Color {
        switch model.phase {
        case .listening: return coral
        case .dictating, .dictProcessing, .dictDone: return mint
        case .attention, .dictFailed: return amber
        case .rest: return model.cards.isEmpty ? ion : amber
        default: return ion
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !model.visible)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let breathe = 0.5 + 0.5 * sin(t * 1.6)
            let live = model.phase == .listening || model.phase == .speaking || model.phase == .dictating
            let size: CGFloat = 10 + (live ? meter.level * 5 : CGFloat(breathe) * 1.2)
            ZStack {
                Circle().fill(color.opacity(0.35)).frame(width: size + 8, height: size + 8).blur(radius: 5)
                Circle()
                    .fill(RadialGradient(colors: [.white, color, color.opacity(0.6)],
                                         center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.7))
                    .frame(width: size, height: size)
                if model.phase == .thinking || model.phase == .transcribing || model.phase == .dictProcessing {
                    Circle()
                        .trim(from: 0, to: 0.32)
                        .stroke(AngularGradient(colors: [color.opacity(0), color], center: .center),
                                style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        .frame(width: size + 7, height: size + 7)
                        .rotationEffect(.radians(t * 4.2))
                }
            }
            .frame(width: 20, height: 20)
            .opacity(model.phase == .rest && model.cards.isEmpty && !model.isOpen ? 0.75 : 1)
        }
    }
}

struct Bars: View {
    @ObservedObject private var meter = LevelMeter.shared
    var color: Color
    private var level: CGFloat { meter.level }

    private func barHeight(_ i: Int, _ t: Double) -> CGFloat {
        let di = Double(i)
        let speed: Double = 7.0 + di * 1.7
        let wobble: Double = 0.55 + 0.45 * sin(t * speed + di * 1.3)
        let center: Double = 1.0 - abs(di - 2.0) * 0.22
        let lv = Double(level)
        let h: Double = 3.0 + lv * 13.0 * wobble * center + 1.5 * wobble
        return CGFloat(h)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule().fill(color).frame(width: 2.6, height: barHeight(i, t))
                        .shadow(color: color.opacity(0.7), radius: 3)
                }
            }
            .frame(height: 18)
        }
    }
}

struct Spinner: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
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
    var text: String
    var base: Color
    var size: CGFloat = 12

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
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
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(ion)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ion.opacity(0.14)))
            Shimmer(text: activity.text, base: .white.opacity(0.75), size: 13)
            Spacer(minLength: 0)
        }
        .id(activity.text)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}

struct ReplyText: View {
    var text: String
    @State private var height: CGFloat = 20
    private let maxH: CGFloat = 168

    /// Light markdown (bold, italics, `code`, links) while keeping line breaks.
    private var rendered: AttributedString {
        let t = text.isEmpty ? " " : text
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: t, options: opts)) ?? AttributedString(t)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                Text(rendered)
                    .font(.system(size: 14.5, weight: .regular))
                    .lineSpacing(3)
                    .foregroundColor(.white.opacity(0.93))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        url.scheme?.lowercased() == "https" ? .systemAction : .discarded
                    })
                    .background(GeometryReader { g in
                        Color.clear.preference(key: HeightKey.self, value: g.size.height)
                    })
                    .id("end")
            }
            .onPreferenceChange(HeightKey.self) { h in
                withAnimation(.easeOut(duration: 0.18)) { height = min(max(h, 18), maxH) }
            }
            .frame(height: height)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                         .init(color: .black, location: 0.85),
                                         .init(color: .black.opacity(text.count > 260 ? 0.2 : 1), location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onChange(of: text) { _ in proxy.scrollTo("end", anchor: .bottom) }
        }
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
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .medium))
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
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                Text(title).font(.system(size: 11.5, weight: .semibold))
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
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(.white.opacity(0.55))
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}

struct Elapsed: View {
    var since: Date?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let s = Int(tl.date.timeIntervalSince(since ?? tl.date))
            Text(s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.38))
        }
    }
}

struct Keycap: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: style.0)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(style.1)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(style.1.opacity(0.15)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(card.title).font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92)).lineLimit(1)
                    if let s = card.subtitle {
                        Text(s).font(.system(size: 11)).foregroundColor(.white.opacity(0.48)).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if hover {
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white.opacity(0.55))
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
                Image(systemName: card.url != nil ? "arrow.up.right" : (open ? "chevron.up" : "chevron.down"))
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(.white.opacity(card.url != nil || card.body != nil ? 0.4 : 0))
            }
            if open, let b = card.body {
                Text(b).font(.system(size: 12)).lineSpacing(2)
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
                        Text("Working…").font(.system(size: 11.5, weight: .medium)).foregroundColor(.white.opacity(0.55))
                    } else {
                        ApproveButton(title: card.action ?? "Approve", action: onApprove)
                        PillButton(title: "Skip", symbol: "xmark", action: onSkip)
                        if card.body != nil && !open {
                            Text("Click to read the draft").font(.system(size: 10.5)).foregroundColor(.white.opacity(0.32))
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
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

// MARK: - Typing to Jarvis

/// A non-activating panel that can still take keyboard focus for the ask field,
/// without bringing ClaudeVoice to the front or stealing your app's activation.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { resignKey() } // Esc
}

struct AskField: View {
    @ObservedObject var model: NotchModel
    var placeholder: String
    var onAsk: (String) -> Void
    @State private var focused = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.cursor").font(.system(size: 11, weight: .semibold))
                .foregroundColor(.white.opacity(focused ? 0.7 : 0.35))
            TextField(placeholder, text: $model.askText, onEditingChanged: { focused = $0 }, onCommit: submit)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundColor(.white.opacity(0.92))
            if !model.askText.isEmpty {
                Button(action: submit) {
                    Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold)).foregroundColor(.black)
                        .frame(width: 20, height: 20).background(Circle().fill(Color(red: 0.42, green: 0.84, blue: 1.0)))
                }
                .buttonStyle(.plain)
                .transition(.scale.combined(with: .opacity))
            } else {
                Text("silent reply").font(.system(size: 10)).foregroundColor(.white.opacity(0.25))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(focused ? 0.09 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(Color.white.opacity(focused ? 0.16 : 0.05), lineWidth: 0.6))
        .animation(.easeOut(duration: 0.15), value: model.askText.isEmpty)
    }

    private func submit() {
        let q = model.askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        model.askText = ""
        onAsk(q)
    }
}


/// Widgets sized to their content, scrolling only past 380 pt.
struct FittedWidgets: View {
    var widgets: [JarvisWidget]
    @State private var height: CGFloat = 60

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            WidgetStack(widgets: widgets)
                .background(GeometryReader { g in
                    Color.clear.preference(key: WidgetHeightKey.self, value: g.size.height)
                })
        }
        .onPreferenceChange(WidgetHeightKey.self) { h in
            withAnimation(.easeOut(duration: 0.2)) { height = min(max(h, 30), 380) }
        }
        .frame(height: height)
    }
}

private struct WidgetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
