// TouchBarStrip: Wren on the Touch Bar, whichever app is in front.
//
//   • A Wren key in the Control Strip, always there. Its colour says what Wren is doing: coral while it
//     listens, ion while it thinks or speaks, amber while an agent waits on you. Tap it to open the bar.
//   • The bar: "Hold to talk" and the ContextActions for the app in front (summarise this page, draft a reply,
//     rewrite the selection, join the meeting about to start, the agent that needs you…). It follows the
//     front app while it's open; the Wren key closes it.
//   • While you talk, dictate or Wren answers: one line of what it hears, writes down or says (newest words
//     first), and Stop during an answer. If the bar was closed it opens for that and closes after (setting
//     `touchBar.live`), except in a call (the call app's mute key lives there). Never while presenting.
//
// A bar outside our own window needs the private DFR calls (what MTMR and Pock use). They're looked up at run
// time (`responds(to:)`, `dlsym`), so a macOS without them simply gets no Touch Bar: never a crash. On by
// default only on Macs with a Touch Bar (setting `touchBar.enabled`).
//
// Event-driven: ContextFeed (the front app, the turn state, agents, the situation) calls refresh(_:); nothing
// polls, and nothing on the bar animates. Every action opens, asks or drafts (ContextActions.swift).

import AppKit
import Combine
import IOKit

final class TouchBarStrip: NSObject, NSTouchBarDelegate {
    static let shared = TouchBarStrip()

    /// Wired by main: what a tap does, and hold to talk (true on press, false on release). Scenes come from
    /// ContextFeed, which calls refresh(_:).
    var perform: (ContextAction) -> Void = { _ in }
    var talk: (Bool) -> Void = { _ in }

    static var enabled: Bool { UserDefaults.standard.object(forKey: "touchBar.enabled") as? Bool ?? hasTouchBar }
    /// The bar opens on its own for a turn or a dictation (and closes after).
    static var live: Bool { UserDefaults.standard.object(forKey: "touchBar.live") as? Bool ?? true }
    /// The line's width on the bar: room for a phrase, and still room for Stop or Listening beside it (about 636 pt
    /// is free between ✕ and the Control Strip; at 620 the bar dropped Stop).
    private static let tickerWidth: ClosedRange<CGFloat> = 160...460

    private let stripID = NSTouchBarItem.Identifier("io.github.sir-ad.wren.strip")
    private let keyPrefix = "io.github.sir-ad.wren.key."
    private var stripItem: NSCustomTouchBarItem?
    private var stripButton: NSButton?
    private var bar: NSTouchBar?
    private var shown: [ContextAction] = []
    private var lastScene: ActionScene?
    private var holding = false
    private var generation = 0
    private var visible: NSKeyValueObservation?
    private var toggleObserver: NSObjectProtocol?
    private var transient = false                 // opened for this turn or dictation, not by you
    private var tickerField: NSTextField?
    private var tickerPending = false
    private var heard = "", reply = ""
    private var dictated: [Int: String] = [:]     // dictation phrases by index (a phrase can be replaced)
    private var subs: [AnyCancellable] = []

    // MARK: lifecycle

    func start() {
        guard stripItem == nil, Self.enabled, Self.hasTouchBar, DFR.available else { return }
        let button = NSButton(image: Self.symbol("bird.fill"), target: self, action: #selector(stripTapped))
        button.setAccessibilityLabel("Wren")
        let item = NSCustomTouchBarItem(identifier: stripID)
        item.view = button
        stripItem = item; stripButton = button
        DFR.addTrayItem(item)
        DFR.setStripPresence(stripID, true)
        // Same as tapping the Wren key, for a keyboard shortcut or a test: it only opens or closes the bar.
        toggleObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("io.github.sir-ad.wren.touchbar"), object: nil, queue: .main) { [weak self] _ in
            self?.stripTapped()
        }
        wrenLog("touch bar: on")
        refresh(ContextFeed.shared.current)
    }

    func stop() {
        guard let item = stripItem else { return }
        close()
        DFR.setStripPresence(stripID, false)
        DFR.removeTrayItem(item)
        if let o = toggleObserver { DistributedNotificationCenter.default().removeObserver(o) }
        toggleObserver = nil; stripItem = nil; stripButton = nil
        wrenLog("touch bar: off")
    }

    /// The setting changed.
    func apply() { Self.enabled ? start() : stop() }

    // MARK: updates (events only)

    func refresh(_ s: ActionScene) {
        guard stripItem != nil, s != lastScene else { return }
        lastScene = s
        tintStrip(s)
        // Never rebuild under a finger (the release would be lost). isOpen also restores the key after ✕.
        guard !holding else { return }
        let busy = s.turn != .idle && !s.presenting && Self.live
        if !isOpen {
            // Not in a call: Zoom and Teams keep mute and camera on the bar, and a bar that opens by itself would
            // cover them. (Opened by you, it still shows the line.)
            guard busy, s.call == nil else { return }
            transient = true
        } else if transient && !busy {
            close(); return
        }
        let next = ContextActions.actions(for: s)
        if next != shown { present(next) }
        updateTicker()
    }

    // MARK: the line

    /// What you say (live captions) and what Wren answers (streaming), from the notch's model.
    func watch(_ model: NotchModel) {
        subs = [
            model.$heard.sink { [weak self] t in self?.heard = t; self?.updateTicker() },
            model.$reply.sink { [weak self] t in self?.reply = t; self?.updateTicker() },
        ]
    }

    /// Dictation: a new take, then each phrase as the stream finishes (or replaces) it. Any thread.
    func dictationBegan() { DispatchQueue.main.async { self.dictated = [:]; self.updateTicker() } }
    func dictationPhrase(_ i: Int, _ text: String) {
        DispatchQueue.main.async { self.dictated[i] = text; self.updateTicker() }
    }

    /// At most about eight updates a second, however fast the answer streams.
    private func updateTicker() {
        guard tickerField != nil, !tickerPending else { return }
        tickerPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            self.tickerPending = false
            self.tickerField?.stringValue = self.tickerText()
        }
    }

    private func tickerText() -> String {
        let said = dictated.keys.sorted().compactMap { dictated[$0] }.joined(separator: " ")
        switch lastScene?.turn ?? .idle {
        case .dictating: return Self.oneLine(said, else: "Listening…")
        case .listening: return Self.oneLine(heard, else: "Listening…")
        case .thinking: return Self.oneLine(reply.isEmpty ? heard : reply, else: "Thinking…")
        case .speaking: return Self.oneLine(reply, else: "…")
        case .idle: return ""
        }
    }

    /// One line, markdown marks dropped, the newest words kept (the label truncates at the head).
    static func oneLine(_ s: String, else fallback: String) -> String {
        let flat = s.replacingOccurrences(of: #"[#*`_>|]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return flat.isEmpty ? fallback : String(flat.suffix(200))
    }

    private var isOpen: Bool {
        // Closed by ✕ (or another app's bar): macOS also took the Wren key out of the Control Strip, so put it back.
        if let b = bar, !b.isVisible {
            bar = nil; shown = []; visible = nil; tickerField = nil; transient = false
            DFR.setStripPresence(stripID, true); releaseHold()
        }
        return bar != nil
    }

    private func tintStrip(_ s: ActionScene) {
        let color: NSColor?
        switch s.turn {
        case .listening: color = NSColor(HUDColor.State.listening)
        case .thinking, .speaking: color = NSColor(HUDColor.primary)
        case .dictating: color = NSColor(HUDColor.State.dictation)
        case .idle: color = s.agents.contains(where: \.needsYou) && !s.presenting ? NSColor(HUDColor.State.attention) : nil
        }
        stripButton?.bezelColor = color
    }

    // MARK: the bar

    @objc private func stripTapped() {
        if isOpen { close() } else { transient = false; present(ContextActions.actions(for: ContextFeed.shared.current)) }
    }

    /// One bar, its keys swapped in place: presenting a second bar stacks it on the first, and closing the top
    /// one then uncovers a stale one. Each set of keys gets fresh identifiers (the bar caches items by id).
    private func present(_ actions: [ContextAction]) {
        generation += 1
        shown = actions
        let ids = actions.map { NSTouchBarItem.Identifier(keyPrefix + "\(generation)." + $0.id) }
        if let b = bar {
            b.defaultItemIdentifiers = ids
            return
        }
        let b = NSTouchBar()
        b.delegate = self
        b.defaultItemIdentifiers = ids
        bar = b
        DFR.present(b, trayID: stripID)
        // ✕ closes it without a callback; isVisible is observable, so the Wren key comes back at once.
        visible = b.observe(\.isVisible, options: [.new]) { [weak self] bar, _ in
            DispatchQueue.main.async { if !bar.isVisible, self?.bar === bar { _ = self?.isOpen } }
        }
    }

    func close() {
        guard let b = bar else { return }
        DFR.dismiss(b)
        bar = nil; shown = []; visible = nil; tickerField = nil; transient = false
        DFR.setStripPresence(stripID, true)        // dismissing takes the Wren key out of the Control Strip
        releaseHold()
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let id = String(identifier.rawValue.dropFirst(keyPrefix.count).drop(while: { $0 != "." }).dropFirst())
        guard let action = shown.first(where: { $0.id == id }) else { return nil }
        let item = NSCustomTouchBarItem(identifier: identifier)
        if action.kind == .ticker {
            let label = NSTextField(labelWithString: tickerText())
            label.lineBreakMode = .byTruncatingHead
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.tickerWidth.lowerBound).isActive = true
            label.widthAnchor.constraint(lessThanOrEqualToConstant: Self.tickerWidth.upperBound).isActive = true
            tickerField = label
            item.view = label
            item.visibilityPriority = .low            // if space runs out, the line goes, never Stop
            return item
        }
        let button = NSButton(title: action.title, image: Self.symbol(action.symbol), target: self, action: #selector(keyTapped(_:)))
        button.imagePosition = .imageLeading
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.setAccessibilityLabel(action.label)
        switch action.tone {
        case .plain: break
        case .accent: button.bezelColor = NSColor(HUDColor.primary).withAlphaComponent(0.55)
        case .attention: button.bezelColor = NSColor(HUDColor.State.attention).withAlphaComponent(0.7)
        }
        if action.kind == .stop { item.visibilityPriority = .high }
        if action.kind == .talk {
            // Hold to talk: press starts recording, release sends it (a gesture, so a tap doesn't also fire).
            button.action = nil
            let press = NSPressGestureRecognizer(target: self, action: #selector(talkGesture(_:)))
            press.minimumPressDuration = 0
            press.allowedTouchTypes = .direct
            button.addGestureRecognizer(press)
        }
        item.view = button
        return item
    }

    @objc private func keyTapped(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let action = shown.first(where: { $0.id == id }) else { return }
        wrenLog("touch bar: \(action.id)")
        perform(action)
    }

    @objc private func talkGesture(_ g: NSPressGestureRecognizer) {
        switch g.state {
        case .began:
            holding = true
            (g.view as? NSButton)?.bezelColor = NSColor(HUDColor.State.listening)
            talk(true)
        case .ended, .cancelled, .failed:
            guard holding else { return }
            holding = false
            talk(false)
            lastScene = nil
            refresh(ContextFeed.shared.current)
        default: break
        }
    }

    /// The bar went away under a finger: the release will never arrive, so end the recording now.
    private func releaseHold() {
        guard holding else { return }
        holding = false
        talk(false)
    }

    private static func symbol(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
    }

    // MARK: hardware

    /// A Touch Bar is a built-in HID device named "TouchBarUserDevice" (Apple silicon) or a "dfr" display
    /// service (Intel with T1/T2). Read once.
    static let hasTouchBar: Bool = {
        let byProduct = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
        byProduct[kIOPropertyMatchKey] = ["Product": "TouchBarUserDevice"]
        for match in [byProduct, IOServiceNameMatching("dfr") as NSMutableDictionary] {
            let svc = IOServiceGetMatchingService(kIOMainPortDefault, match)
            if svc != 0 { IOObjectRelease(svc); return true }
        }
        return false
    }()
}

/// The private calls, looked up at run time. Every one is optional: missing means "no Touch Bar".
private enum DFR {
    private static let lib = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY)
    private typealias SetPresence = @convention(c) (CFString, Bool) -> Void
    private typealias Present3 = @convention(c) (AnyObject, Selector, NSTouchBar, Int64, NSString) -> Void

    private static let presentSel = NSSelectorFromString("presentSystemModalTouchBar:placement:systemTrayItemIdentifier:")
    private static let dismissSel = NSSelectorFromString("dismissSystemModalTouchBar:")
    private static let addSel = NSSelectorFromString("addSystemTrayItem:")
    private static let removeSel = NSSelectorFromString("removeSystemTrayItem:")

    private static func sym<T>(_ name: String, _: T.Type) -> T? {
        guard let lib, let p = dlsym(lib, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    static var available: Bool {
        (NSTouchBar.self as AnyObject).responds(to: presentSel) && (NSTouchBarItem.self as AnyObject).responds(to: addSel)
            && sym("DFRElementSetControlStripPresenceForIdentifier", SetPresence.self) != nil
    }

    static func addTrayItem(_ item: NSTouchBarItem) {
        _ = (NSTouchBarItem.self as AnyObject).perform(addSel, with: item)
    }

    static func removeTrayItem(_ item: NSTouchBarItem) {
        let cls = NSTouchBarItem.self as AnyObject
        if cls.responds(to: removeSel) { _ = cls.perform(removeSel, with: item) }
    }

    static func setStripPresence(_ id: NSTouchBarItem.Identifier, _ on: Bool) {
        sym("DFRElementSetControlStripPresenceForIdentifier", SetPresence.self)?(id.rawValue as CFString, on)
    }

    /// Placement 0: the Control Strip stays beside the bar, so the Wren key (which closes it), brightness and volume
    /// stay in reach. (The system ✕ shows only while the presenting app is in front, and Wren never is.)
    static func present(_ bar: NSTouchBar, trayID: NSTouchBarItem.Identifier) {
        let cls: AnyObject = NSTouchBar.self
        guard let m = class_getClassMethod(NSTouchBar.self, presentSel) else { return }
        let f = unsafeBitCast(method_getImplementation(m), to: Present3.self)
        f(cls, presentSel, bar, 0, trayID.rawValue as NSString)
    }

    static func dismiss(_ bar: NSTouchBar) {
        let cls = NSTouchBar.self as AnyObject
        if cls.responds(to: dismissSel) { _ = cls.perform(dismissSel, with: bar) }
    }
}

// MARK: - Preview

/// `Wren --touch-bar-preview`: the Touch Bar's gallery. Plays a dictation, a question and an answer on the real
/// bar with fixed text (quit the running Wren first: both would own the Wren key), then exits. Capture it with
/// `screencapture -b` while it plays.
extension TouchBarStrip {
    static var previewRequested: Bool { CommandLine.arguments.contains("--touch-bar-preview") }

    static func preview() {
        let t = shared, m = NotchModel()
        t.start()
        guard t.stripItem != nil else { print("touch bar preview: no Touch Bar here"); exit(1) }
        t.watch(m)
        func scene(_ turn: ActionScene.Turn) -> ActionScene { ActionScene(bundle: "com.apple.Notes", turn: turn) }
        let steps: [(TimeInterval, String, () -> Void)] = [
            (0, "dictating", { t.dictationBegan(); t.refresh(scene(.dictating)) }),
            (0.5, "", { t.dictationPhrase(0, "Send Priya the payroll summary") }),
            (2.5, "dictating · two phrases", { t.dictationPhrase(1, "and copy the finance channel before Friday") }),
            (4.5, "listening", { m.heard = "What's left on the payroll release"; t.refresh(scene(.listening)) }),
            (6.5, "thinking", { t.refresh(scene(.thinking)) }),
            (8.5, "speaking", {
                m.reply = "Two things are left: the **tax table** update, which Leo ships Thursday, and sign-off from finance."
                t.refresh(scene(.speaking))
            }),
            (10.5, "idle · closes", { t.refresh(scene(.idle)) }),
            (12.5, "", { t.stop(); exit(0) }),
        ]
        for (at, name, f) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                if !name.isEmpty { print("touch bar preview: \(name)") }
                f()
            }
        }
    }
}
