// Teleprompter — your script scrolls in the notch, right under the camera, so you read
// while looking at the lens. It's Jarvis's take on a notch teleprompter.
//
//   • Hover over it to pause. Move away to resume. Click to pause or resume. Scroll to scrub.
//   • ⌃⌥⌘P shows or hides it. While it's up: ⌥⌘↑ / ⌥⌘↓ go back or forward a line,
//     ⌥⌘P pauses or resumes. These keys are only registered while it's on screen.
//   • Voice glow: the edge brightens with how loud you speak. The mic is used only for loudness:
//     nothing is recorded, kept or sent, and it's on only while the prompter is up. Optionally the
//     script waits whenever you stop talking ("Pause when I stop talking").
//   • Hidden from screen shares, recordings and screenshots by default (sharingType = none).
//     Unlike the rest of Jarvis it stays up during a share: that's when you need it.
//   • Script: ~/.jarvis/prompter/script.md (private). `jarvis-prompter` loads a script and
//     opens, closes or restarts it, so Claude can set it up when you ask by voice.

import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine
import SwiftUI

// MARK: - Settings and state

enum PrompterInk: String, CaseIterable, Identifiable {
    case white, light, accent, amber, mint
    var id: String { rawValue }
    var label: String {
        switch self {
        case .white: return "White"
        case .light: return "Soft"
        case .accent: return "Daylight"
        case .amber: return "Amber"
        case .mint: return "Mint"
        }
    }
    var color: Color {
        switch self {
        case .white: return .white
        case .light: return Color(white: 0.78)
        case .accent: return Daylight.shared.phase().accent
        case .amber: return Color(red: 1.0, green: 0.74, blue: 0.30)
        case .mint: return Color(red: 0.45, green: 0.90, blue: 0.62)
        }
    }
}

final class Prompter: ObservableObject {
    static let shared = Prompter()
    private let d = UserDefaults.standard

    // Script and position
    @Published var script: String = "" { didSet { if script != oldValue { rendered = Self.render(script); scheduleSave() } } }
    @Published private(set) var rendered = AttributedString()   // parsed once per edit, not per frame
    @Published var offset: CGFloat = 0          // points scrolled past the reading line
    @Published var contentHeight: CGFloat = 0
    @Published var playing = false              // your choice (click / ⌥⌘P)
    @Published var hovering = false             // pointer over the prompter: always paused
    @Published var holdUntil: Date = .distantPast // the short lead-in before it starts rolling
    @Published var level: CGFloat = 0           // voice loudness 0…1 (smoothed)
    @Published var talking = false
    @Published var open = false

    // Settings (persisted)
    @Published var speed: Double { didSet { d.set(speed, forKey: "prompter.speed") } }          // points per second
    @Published var fontSize: Double { didSet { d.set(fontSize, forKey: "prompter.fontSize") } }
    @Published var width: Double { didSet { d.set(width, forKey: "prompter.width") } }
    @Published var lines: Int { didSet { d.set(lines, forKey: "prompter.lines") } }
    @Published var ink: PrompterInk { didSet { d.set(ink.rawValue, forKey: "prompter.ink") } }
    @Published var centered: Bool { didSet { d.set(centered, forKey: "prompter.centered") } }
    @Published var hideFromShare: Bool { didSet { d.set(hideFromShare, forKey: "prompter.hideFromShare") } }
    @Published var voiceGlow: Bool { didSet { d.set(voiceGlow, forKey: "prompter.voiceGlow") } }
    @Published var followVoice: Bool { didSet { d.set(followVoice, forKey: "prompter.followVoice") } }

    static let dir = NSString(string: "~/.jarvis/prompter").expandingTildeInPath
    static var scriptPath: String { dir + "/script.md" }
    static var commandPath: String { dir + "/command" }

    private var saveWork: DispatchWorkItem?
    private(set) var lastWritten = ""

    init() {
        let d = UserDefaults.standard
        func num(_ k: String, _ def: Double) -> Double { d.object(forKey: k) == nil ? def : d.double(forKey: k) }
        speed = num("prompter.speed", 30)
        fontSize = num("prompter.fontSize", 20)
        width = num("prompter.width", 500)
        lines = d.object(forKey: "prompter.lines") == nil ? 4 : max(2, min(10, d.integer(forKey: "prompter.lines")))
        ink = PrompterInk(rawValue: d.string(forKey: "prompter.ink") ?? "") ?? .white
        centered = d.object(forKey: "prompter.centered") == nil ? true : d.bool(forKey: "prompter.centered")
        hideFromShare = d.object(forKey: "prompter.hideFromShare") == nil ? true : d.bool(forKey: "prompter.hideFromShare")
        voiceGlow = d.object(forKey: "prompter.voiceGlow") == nil ? true : d.bool(forKey: "prompter.voiceGlow")
        followVoice = d.bool(forKey: "prompter.followVoice")
        let initial = (try? String(contentsOfFile: Self.scriptPath, encoding: .utf8)) ?? Self.sample
        lastWritten = initial
        script = initial
        rendered = Self.render(initial)
    }

    var lineHeight: CGFloat { CGFloat(fontSize) * 1.38 }
    var ended: Bool { contentHeight > 0 && offset >= maxOffset - 0.5 }
    var maxOffset: CGFloat { max(0, contentHeight - lineHeight) }
    var progress: CGFloat { maxOffset > 0 ? min(1, offset / maxOffset) : 0 }
    var waitingForVoice: Bool { followVoice && !talking }
    /// Rolling right now?
    var rolling: Bool { open && playing && !hovering && !ended && Date() >= holdUntil && !waitingForVoice }

    static func render(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }

    func restart() {
        offset = 0
        playing = true
        holdUntil = Date().addingTimeInterval(2)
    }

    func step(_ lines: Int) {
        withAnimation(.easeOut(duration: 0.22)) {
            offset = max(0, min(maxOffset, offset + CGFloat(lines) * lineHeight))
        }
    }

    func scrub(_ dy: CGFloat) { offset = max(0, min(maxOffset, offset - dy)) }

    // Saving --------------------------------------------------------------------

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    func save() {
        Self.ensureDir()
        let text = script
        guard text != lastWritten else { return }
        lastWritten = text
        FileManager.default.createFile(atPath: Self.scriptPath, contents: Data(text.utf8),
                                       attributes: [.posixPermissions: 0o600])
    }

    /// The file changed underneath us (jarvis-prompter, or you edited it elsewhere).
    func reloadFromDisk() -> Bool {
        guard let text = try? String(contentsOfFile: Self.scriptPath, encoding: .utf8),
              text != lastWritten, text != script else { return false }
        lastWritten = text
        script = text
        offset = 0
        return true
    }

    static func ensureDir() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir) {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    static let sample = """
    Welcome to the Jarvis teleprompter.

    Your script scrolls right here, under the camera, so you read while looking at the people you're talking to.

    Hover over the notch and it pauses. Move away and it carries on. Click to pause or resume, and scroll to go back or forward.

    While it's up, Option Command Up and Down move a line, and Option Command P pauses.

    The edge glows with your voice. If you like, the script can wait whenever you stop talking.

    It's hidden from screen shares and recordings, so only you can see it.

    Paste your own script in the editor, or ask Jarvis to put one here.
    """
}

// MARK: - Controller

final class PrompterController {
    static let shared = PrompterController()
    let model = Prompter.shared

    private var panel: NSPanel?
    private var host: PrompterHostView<PrompterView>?
    private var tick: Timer?
    private var lastTick: CFTimeInterval = 0
    private var keyIDs: [UInt32] = []
    private let voice = VoiceLoudness()
    private var lastVoice: CFTimeInterval = 0
    private var dirSource: DispatchSourceFileSystemObject?
    private var editor: NSWindow?
    private var observers: [Any] = []
    private var settingsSink: [Any] = []

    /// Space around the shape for the voice glow.
    static let margin: CGFloat = 26
    private var barHeight: CGFloat = 32
    private var shapeSize: CGSize = .zero

    // Lifecycle ---------------------------------------------------------------

    /// Called once at launch: watches ~/.jarvis/prompter for jarvis-prompter commands.
    func start() {
        Prompter.ensureDir()
        watchDir()
        handleCommand()
        voice.onLevel = { [weak self] v in self?.ingest(level: v) }
    }

    var isOpen: Bool { panel != nil }

    func toggle() { isOpen ? close() : show() }

    func show(restart: Bool = false) {
        if panel == nil { build() }
        guard let panel else { return }
        if restart || model.ended { model.restart() } else if !model.open { model.playing = true; model.holdUntil = Date().addingTimeInterval(1.2) }
        model.open = true
        relayout()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.reduce ? 0.12 : 0.24
            panel.animator().alphaValue = 1
        }
        registerKeys()
        startTicking()
        updateMic()
        jarvisLog("teleprompter: open (\(model.script.count) chars, share-hidden=\(model.hideFromShare))")
    }

    func close() {
        guard let p = panel else { return }
        panel = nil; host = nil
        model.open = false
        model.hovering = false
        stopTicking()
        unregisterKeys()
        voice.stop()
        model.level = 0; model.talking = false
        model.save()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
        jarvisLog("teleprompter: closed")
    }

    // Window ------------------------------------------------------------------

    private func build() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        // Over the menu bar, under Jarvis's own island (so a reply still shows on top).
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        applySharing(p)
        let h = PrompterHostView(rootView: PrompterView(model: model, barHeight: barHeight))
        h.onScroll = { [weak self] dy in self?.model.scrub(dy) }
        h.onClick = { [weak self] in self?.togglePlay() }
        h.onRightClick = { [weak self] e in self?.contextMenu(e) }
        p.contentView = h
        panel = p; host = h

        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                self?.relayout()
            })
        // Settings that change the panel's size or capture rule apply live.
        settingsSink = [
            model.$width.sink { [weak self] _ in DispatchQueue.main.async { self?.relayout() } },
            model.$lines.sink { [weak self] _ in DispatchQueue.main.async { self?.relayout() } },
            model.$fontSize.sink { [weak self] _ in DispatchQueue.main.async { self?.relayout() } },
            model.$hideFromShare.sink { [weak self] _ in DispatchQueue.main.async { if let p = self?.panel { self?.applySharing(p) } } },
            model.$voiceGlow.sink { [weak self] _ in DispatchQueue.main.async { self?.updateMic() } },
            model.$followVoice.sink { [weak self] _ in DispatchQueue.main.async { self?.updateMic() } },
        ]
    }

    private func applySharing(_ w: NSWindow) {
        let devCapture = ProcessInfo.processInfo.environment["JARVIS_ALLOW_CAPTURE"] == "1"
        w.sharingType = (model.hideFromShare && !devCapture) ? .none : .readOnly
        editor?.sharingType = model.hideFromShare ? .none : .readOnly
    }

    /// The notch screen (or the main one), with the prompter hanging from the top centre.
    private func relayout() {
        guard let panel else { return }
        let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let s = screen else { return }
        let bar = s.safeAreaInsets.top > 0 ? s.safeAreaInsets.top : (s.frame.maxY - s.visibleFrame.maxY)
        barHeight = max(24, bar)
        var notch: CGFloat = 0
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea, s.safeAreaInsets.top > 0 {
            notch = s.frame.width - l.width - r.width
        }
        let w = max(CGFloat(model.width), notch + 40)
        let h = barHeight + 8 + CGFloat(model.lines) * model.lineHeight + 16
        shapeSize = CGSize(width: w + 2 * PrompterView.ear, height: h)
        let m = Self.margin
        let frame = NSRect(x: s.frame.midX - shapeSize.width / 2 - m, y: s.frame.maxY - h - m,
                           width: shapeSize.width + 2 * m, height: h + m)
        host?.rootView = PrompterView(model: model, barHeight: barHeight)
        panel.setFrame(frame, display: true)
    }

    /// Where the black shape is, in screen coordinates.
    private var shapeRect: NSRect {
        guard let f = panel?.frame else { return .zero }
        let m = Self.margin
        return NSRect(x: f.minX + m, y: f.minY + m, width: f.width - 2 * m, height: f.height - m)
    }

    // Ticking -----------------------------------------------------------------

    private func startTicking() {
        stopTicking()
        lastTick = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.frame() }
        RunLoop.main.add(t, forMode: .common)
        tick = t
    }

    private func stopTicking() { tick?.invalidate(); tick = nil }

    private func frame() {
        let now = CACurrentMediaTime()
        let dt = min(0.1, now - lastTick)
        lastTick = now

        // Hover: paused while the pointer is over it, and only then does it take clicks.
        let inside = shapeRect.contains(NSEvent.mouseLocation)
        if inside != model.hovering { model.hovering = inside }
        if let p = panel, p.ignoresMouseEvents == inside { p.ignoresMouseEvents = !inside }

        // Talking: a little hangover so the script doesn't stutter between words.
        let talking = now - lastVoice < 1.4
        if talking != model.talking { model.talking = talking }

        if model.rolling {
            model.offset = min(model.maxOffset, model.offset + CGFloat(model.speed * dt))
        } else if model.level > 0.001, !(model.voiceGlow || model.followVoice) {
            model.level = 0
        }
    }

    private func ingest(level raw: CGFloat) {
        let a = model.level
        // Fast attack, slow release, so the glow breathes with the voice instead of flickering.
        let v = raw > a ? a + (raw - a) * 0.55 : a + (raw - a) * 0.12
        model.level = v
        if raw > 0.2 { lastVoice = CACurrentMediaTime() }
    }

    private func updateMic() {
        guard model.open, model.voiceGlow || model.followVoice else { voice.stop(); model.level = 0; return }
        voice.start()
    }

    private func togglePlay() {
        if model.ended { model.restart(); return }
        model.playing.toggle()
        model.holdUntil = .distantPast
    }

    // Keys --------------------------------------------------------------------

    private func registerKeys() {
        guard keyIDs.isEmpty else { return }
        let mods = cmdKey | optionKey
        keyIDs = [
            HotKeys.shared.register(keyCode: kVK_UpArrow, modifiers: mods) { [weak self] in self?.model.step(-1) },
            HotKeys.shared.register(keyCode: kVK_DownArrow, modifiers: mods) { [weak self] in self?.model.step(1) },
            HotKeys.shared.register(keyCode: kVK_ANSI_P, modifiers: mods) { [weak self] in self?.togglePlay() },
        ]
    }

    private func unregisterKeys() {
        keyIDs.forEach { HotKeys.shared.unregister($0) }
        keyIDs = []
    }

    // Menu --------------------------------------------------------------------

    private func contextMenu(_ e: NSEvent) {
        let m = NSMenu()
        func add(_ title: String, _ action: @escaping () -> Void) {
            let it = ClosureMenuItem(title: title, action: action)
            m.addItem(it)
        }
        add(model.playing ? "Pause" : "Resume") { [weak self] in self?.togglePlay() }
        add("Start Over") { [weak self] in self?.model.restart() }
        m.addItem(.separator())
        add("Faster") { [weak self] in self.map { $0.model.speed = min(120, $0.model.speed + 5) } }
        add("Slower") { [weak self] in self.map { $0.model.speed = max(5, $0.model.speed - 5) } }
        add("Bigger Text") { [weak self] in self.map { $0.model.fontSize = min(40, $0.model.fontSize + 2) } }
        add("Smaller Text") { [weak self] in self.map { $0.model.fontSize = max(12, $0.model.fontSize - 2) } }
        m.addItem(.separator())
        add("Edit Script…") { [weak self] in self?.openEditor() }
        add("Close Teleprompter") { [weak self] in self?.close() }
        if let v = host { NSMenu.popUpContextMenu(m, with: e, for: v) }
    }

    // Editor ------------------------------------------------------------------

    func openEditor() {
        if let w = editor {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }
        let view = PrompterEditor(model: model,
                                  onStart: { [weak self] in self?.show(restart: true) },
                                  onClose: { [weak self] in self?.close() },
                                  isOpen: { [weak self] in self?.isOpen ?? false })
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Teleprompter"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: view)
        w.minSize = NSSize(width: 620, height: 420)
        w.center()
        // Keep the title bar clear of the prompter hanging from the notch.
        if let s = w.screen ?? NSScreen.main {
            let maxTop = s.frame.maxY - 260
            if w.frame.maxY > maxTop { w.setFrameTopLeftPoint(NSPoint(x: w.frame.minX, y: maxTop)) }
        }
        w.sharingType = model.hideFromShare ? .none : .readOnly
        editor = w
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                self?.model.save()
                self?.editor = nil
            })
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    // jarvis-prompter ---------------------------------------------------------

    private func watchDir() {
        let fd = Darwin.open(Prompter.dir, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            // Let the writer finish (it writes the script, then the command).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if self.model.reloadFromDisk(), self.isOpen { self.model.restart() }
                self.handleCommand()
            }
        }
        src.setCancelHandler { Darwin.close(fd) }
        src.resume()
        dirSource = src
    }

    private func handleCommand() {
        let path = Prompter.commandPath
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: path)
        let cmd = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        jarvisLog("teleprompter: command \(cmd)")
        switch cmd {
        case "open", "show": show()
        case "start", "restart": show(restart: true)
        case "close", "hide": close()
        case "toggle": toggle()
        case "pause": model.playing = false
        case "play", "resume": if isOpen { model.playing = true; model.holdUntil = .distantPast } else { show() }
        case "edit": openEditor()
        case "faster": model.speed = min(120, model.speed + 5)
        case "slower": model.speed = max(5, model.speed - 5)
        default: break
        }
    }
}

/// A menu item that runs a closure (keeps the context menu self-contained).
private final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

/// Clicks, scroll and right-click for the prompter, even though its panel never becomes key.
final class PrompterHostView<Content: View>: NSHostingView<Content> {
    var onScroll: (CGFloat) -> Void = { _ in }
    var onClick: () -> Void = {}
    var onRightClick: (NSEvent) -> Void = { _ in }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func scrollWheel(with e: NSEvent) { onScroll(e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 14) }
    override func mouseUp(with e: NSEvent) { onClick() }
    override func rightMouseDown(with e: NSEvent) { onRightClick(e) }
}

// MARK: - Voice loudness (never recorded)

/// Reads only the loudness of the default input. No audio is stored or sent anywhere.
/// It never asks for the microphone itself: without access, the glow simply stays still.
final class VoiceLoudness {
    var onLevel: (CGFloat) -> Void = { _ in }
    private var engine: AVAudioEngine?

    func start() {
        guard engine == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let e = AVAudioEngine()
        let input = e.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            guard let ch = buf.floatChannelData?[0] else { return }
            let n = Int(buf.frameLength)
            guard n > 0 else { return }
            var sum: Float = 0
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(n))
            let db = 20 * log10(max(rms, 1e-6))
            // −52 dB (room) … −14 dB (raised voice) → 0…1
            let v = CGFloat(max(0, min(1, (db + 52) / 38)))
            DispatchQueue.main.async { self?.onLevel(v) }
        }
        do {
            try e.start()
            engine = e
        } catch {
            input.removeTap(onBus: 0)
            jarvisLog("teleprompter: voice glow unavailable (\(error.localizedDescription))")
        }
    }

    func stop() {
        guard let e = engine else { return }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        engine = nil
    }
}

// MARK: - The prompter

struct PrompterView: View {
    @ObservedObject var model: Prompter
    var barHeight: CGFloat
    static let ear: CGFloat = 12

    private var accent: Color { Daylight.shared.phase().accent }

    var body: some View {
        let m = PrompterController.margin
        ZStack(alignment: .top) {
            shape
                .padding(.horizontal, m)
                .padding(.bottom, m)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var shape: some View {
        let ns = NotchShape(topRadius: Self.ear, bottomRadius: 22)
        let glow = model.voiceGlow ? model.level : 0
        return ZStack(alignment: .top) {
            ns.fill(Color.black)
            reader
                .padding(.horizontal, Self.ear + 18)
                .padding(.top, barHeight + 8)
                .padding(.bottom, 16)
            footer
        }
        .clipShape(ns)
        .overlay(ns.stroke(accent.opacity(0.14 + 0.7 * glow), lineWidth: 0.8 + 1.4 * glow))
        .shadow(color: accent.opacity(0.85 * glow), radius: 4 + 14 * glow)
        .animation(.linear(duration: 0.06), value: glow)
    }

    /// The script, scrolling up toward the camera. The reading line is the top of this area.
    private var reader: some View {
        GeometryReader { g in
            Text(model.rendered)
                .font(.system(size: model.fontSize, weight: .semibold, design: .rounded))
                .lineSpacing(model.fontSize * 0.38 - 4)
                .multilineTextAlignment(model.centered ? .center : .leading)
                .foregroundColor(model.ink.color.opacity(Daylight.shared.phase() == .night ? 0.88 : 1))
                .frame(width: g.size.width, alignment: model.centered ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { t in
                    Color.clear.preference(key: PrompterHeightKey.self, value: t.size.height)
                })
                .offset(y: -model.offset)
                .frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
        .clipped()
        .mask(LinearGradient(stops: [
            .init(color: .black.opacity(0.35), location: 0),
            .init(color: .black, location: 0.12),
            .init(color: .black, location: 0.62),
            .init(color: .black.opacity(0.0), location: 1),
        ], startPoint: .top, endPoint: .bottom))
        .onPreferenceChange(PrompterHeightKey.self) { h in model.contentHeight = h }
    }

    /// Progress hairline (the HUD "rule") and a quiet state word.
    private var footer: some View {
        VStack(spacing: 0) {
            Spacer()
            HStack(spacing: 6) {
                if let s = status {
                    Text(s).font(.system(size: 9.5, weight: .semibold)).tracking(0.4)
                        .foregroundColor(accent.opacity(0.85))
                        .transition(.opacity)
                }
                Spacer()
            }
            .padding(.horizontal, Self.ear + 22)
            .padding(.bottom, 6)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.08))
                    Rectangle().fill(accent.opacity(0.7)).frame(width: g.size.width * model.progress)
                }
            }
            .frame(height: 1)
            .padding(.horizontal, Self.ear + 22)
            .padding(.bottom, 5)
        }
        .animation(.easeOut(duration: 0.15), value: status)
    }

    private var status: String? {
        if model.ended { return "End · click to start over" }
        if model.hovering { return "Paused" }
        if !model.playing { return "Paused · click or ⌥⌘P" }
        if Date() < model.holdUntil { return "Starting…" }
        if model.waitingForVoice { return "Waiting for you" }
        return nil
    }
}

private struct PrompterHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Editor

struct PrompterEditor: View {
    @ObservedObject var model: Prompter
    var onStart: () -> Void
    var onClose: () -> Void
    var isOpen: () -> Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Script").font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary)
                    Spacer()
                    Text(stats).font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary)
                }
                TextEditor(text: $model.script)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1)))
                HStack(spacing: 8) {
                    Button("Paste from Clipboard") {
                        if let s = NSPasteboard.general.string(forType: .string), !s.isEmpty { model.script = s; model.offset = 0 }
                    }
                    Button("Clear") { model.script = ""; model.offset = 0 }
                    Spacer()
                    Text("**bold** and *italic* work").font(.system(size: 11)).foregroundColor(.secondary)
                }
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section("Scrolling") {
                        slider("Speed", value: $model.speed, range: 5...120, step: 1, unit: "pt/s")
                        Toggle("Pause when I stop talking", isOn: $model.followVoice)
                    }
                    section("Look") {
                        slider("Text size", value: $model.fontSize, range: 12...40, step: 1, unit: "pt")
                        slider("Width", value: $model.width, range: 320...800, step: 10, unit: "pt")
                        Stepper("Lines shown: \(model.lines)", value: $model.lines, in: 2...10)
                        Picker("Align", selection: $model.centered) {
                            Text("Centre").tag(true); Text("Left").tag(false)
                        }.pickerStyle(.segmented)
                        HStack(spacing: 8) {
                            ForEach(PrompterInk.allCases) { ink in
                                Circle().fill(ink.color).frame(width: 20, height: 20)
                                    .overlay(Circle().stroke(Color.accentColor, lineWidth: model.ink == ink ? 2.5 : 0).padding(-3))
                                    .help(ink.label)
                                    .onTapGesture { model.ink = ink }
                            }
                        }
                    }
                    section("Privacy") {
                        Toggle("Hide from screen shares and recordings", isOn: $model.hideFromShare)
                        Toggle("Voice glow", isOn: $model.voiceGlow)
                        Text("The mic is used only for loudness while the prompter is up. Nothing is recorded or sent.")
                            .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Hover the notch to pause · click to pause or resume · scroll to scrub")
                        Text("⌃⌥⌘P show or hide · ⌥⌘↑ ⌥⌘↓ a line · ⌥⌘P pause")
                        Text("Right-click the prompter for speed and size")
                    }
                    .font(.system(size: 11)).foregroundColor(.secondary)
                    HStack {
                        Button(action: onStart) { Text("Start from the Top").frame(maxWidth: .infinity) }
                            .keyboardShortcut(.defaultAction)
                            .controlSize(.large)
                        Button("Close", action: onClose).controlSize(.large)
                    }
                }
                .padding(16)
            }
            .frame(width: 280)
        }
    }

    private var stats: String {
        let words = model.script.split { $0.isWhitespace || $0.isNewline }.count
        // ~6.2 characters per word at the chosen scroll speed is a rough guide; spoken pace is ~140 wpm.
        let minutes = Double(words) / 140
        let m = Int(minutes), s = Int((minutes - Double(m)) * 60)
        return "\(words) words · about \(m):\(String(format: "%02d", s)) spoken"
    }

    @ViewBuilder
    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(.secondary)
            content()
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue)) \(unit)").monospacedDigit().foregroundColor(.secondary)
            }
            .font(.system(size: 12))
            Slider(value: value, in: range, step: step)
        }
    }
}
