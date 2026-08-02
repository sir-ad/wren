// ClaudeVoice — menu-bar push-to-talk for Claude Code.
//
// Hold Right ⌥ (Option) anywhere → speak → release → local whisper.cpp
// transcribes → `claude -p` (headless, conversation continues) → reply is
// spoken with native macOS speech synthesis. Free: no API audio costs.

import AppKit
import AVFoundation

// MARK: - Config

enum Config {
    static var projectDir: String {
        get {
            UserDefaults.standard.string(forKey: "projectDir")
                ?? NSHomeDirectory()
        }
        set { UserDefaults.standard.set(newValue, forKey: "projectDir") }
    }
    static var modelsDir: String {
        NSString(string: "~/Library/Application Support/ClaudeVoice/models").expandingTildeInPath
    }
    static var whisperModel: String {
        get {
            UserDefaults.standard.string(forKey: "whisperModel")
                ?? (modelsDir + "/ggml-base.en.bin")
        }
        set { UserDefaults.standard.set(newValue, forKey: "whisperModel") }
    }
    static var claudeArgs: [String] {
        (UserDefaults.standard.string(forKey: "claudeArgs") ?? "")
            .split(separator: " ").map(String.init)
    }
}

let VOICE_PROMPT = """
You are being used through a VOICE interface: the user spoke this message and \
will HEAR your reply read aloud by text-to-speech. Answer concisely in plain \
spoken prose — no markdown, no headers, no code blocks unless explicitly asked \
(and then keep them tiny). Lead with the outcome in one or two sentences. \
If the task will take a while, still do it fully, then summarize what happened.
"""

let MAX_TTS_CHARS = 1_500

// MARK: - Process helpers

func findExecutable(_ name: String) -> String? {
    var candidates = [
        "/opt/homebrew/bin/\(name)",
        "/usr/local/bin/\(name)",
        NSString(string: "~/.local/bin/\(name)").expandingTildeInPath,
        NSString(string: "~/.claude/local/\(name)").expandingTildeInPath,
    ]
    if let cached = UserDefaults.standard.string(forKey: "path.\(name)") {
        candidates.insert(cached, at: 0)
    }
    for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
        return c
    }
    // Fall back to a login shell so we see the user's real PATH.
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-lc", "command -v \(name)"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = Pipe()
    guard (try? p.run()) != nil else { return nil }
    p.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if let out, !out.isEmpty, FileManager.default.isExecutableFile(atPath: out) {
        UserDefaults.standard.set(out, forKey: "path.\(name)")
        return out
    }
    return nil
}

struct ProcResult {
    let code: Int32
    let out: String
    let err: String
}

func runProcess(_ path: String, _ args: [String], cwd: String? = nil,
                timeout: TimeInterval = 1800) -> ProcResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
    var env = ProcessInfo.processInfo.environment
    let home = NSHomeDirectory()
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:"
        + (env["PATH"] ?? "/usr/bin:/bin")
    p.environment = env

    let outPipe = Pipe(), errPipe = Pipe()
    p.standardOutput = outPipe
    p.standardError = errPipe
    var outData = Data(), errData = Data()
    let lock = NSLock()
    outPipe.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        lock.lock(); outData.append(d); lock.unlock()
    }
    errPipe.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        lock.lock(); errData.append(d); lock.unlock()
    }
    do { try p.run() } catch {
        return ProcResult(code: 127, out: "", err: "\(error.localizedDescription)")
    }
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    p.waitUntilExit()
    killer.cancel()
    outPipe.fileHandleForReading.readabilityHandler = nil
    errPipe.fileHandleForReading.readabilityHandler = nil
    if let rest = try? outPipe.fileHandleForReading.readToEnd() {
        lock.lock(); outData.append(rest); lock.unlock()
    }
    if let rest = try? errPipe.fileHandleForReading.readToEnd() {
        lock.lock(); errData.append(rest); lock.unlock()
    }
    lock.lock()
    defer { lock.unlock() }
    return ProcResult(
        code: p.terminationStatus,
        out: String(data: outData, encoding: .utf8) ?? "",
        err: String(data: errData, encoding: .utf8) ?? ""
    )
}

// MARK: - Recorder (16kHz mono 16-bit WAV — what whisper.cpp wants)

final class Recorder {
    private var recorder: AVAudioRecorder?
    private var url: URL?

    func start() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("claudevoice-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let r = try AVAudioRecorder(url: url, settings: settings)
        r.isMeteringEnabled = true
        r.record()
        recorder = r
        self.url = url
    }

    /// Current input level, normalized 0…1 (for the HUD).
    func meterLevel() -> CGFloat {
        guard let r = recorder else { return 0 }
        r.updateMeters()
        let db = r.averagePower(forChannel: 0) // ≈ -50…0 dB for speech
        return CGFloat(max(0, min(1, (db + 50) / 50)))
    }

    /// Stops and returns the file URL, or nil if the take was too short (<0.5s).
    func stop() -> URL? {
        guard let r = recorder else { return nil }
        let duration = r.currentTime
        r.stop()
        recorder = nil
        defer { url = nil }
        guard let u = url else { return nil }
        if duration < 0.5 {
            try? FileManager.default.removeItem(at: u)
            return nil
        }
        return u
    }
}

// MARK: - Push-to-talk monitor (hold Right ⌥)

final class PTTMonitor {
    var onDown: () -> Void = {}
    var onUp: () -> Void = {}
    private var pressed = false
    private var monitors: [Any] = []

    private static let rightOptionKeyCode: UInt16 = 61

    func start() {
        let handle: (NSEvent) -> Void = { [weak self] event in
            guard let self, event.keyCode == Self.rightOptionKeyCode else { return }
            let down = event.modifierFlags.contains(.option)
            if down && !self.pressed {
                self.pressed = true
                DispatchQueue.main.async { self.onDown() }
            } else if !down && self.pressed {
                self.pressed = false
                DispatchQueue.main.async { self.onUp() }
            }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handle) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { e in
            handle(e); return e
        }) {
            monitors.append(local)
        }
    }
}

// MARK: - App

enum AppState {
    case idle, recording, transcribing, thinking, speaking
    case blocked(String)

    var symbol: String {
        switch self {
        case .idle: return "mic"
        case .recording: return "mic.fill"
        case .transcribing: return "waveform"
        case .thinking: return "hourglass"
        case .speaking: return "speaker.wave.2.fill"
        case .blocked: return "exclamationmark.triangle"
        }
    }

    var label: String {
        switch self {
        case .idle: return "Idle — hold Right ⌥ to talk"
        case .recording: return "Recording… (release to send)"
        case .transcribing: return "Transcribing…"
        case .thinking: return "Claude Code is working…"
        case .speaking: return "Speaking…"
        case .blocked(let why): return why
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let recorder = Recorder()
    private let ptt = PTTMonitor()
    private let speaker = Speaker()
    private let workQueue = DispatchQueue(label: "claudevoice.pipeline")
    private let hud = JarvisHUD()
    private var meterTimer: Timer?

    private var state: AppState = .idle {
        didSet { DispatchQueue.main.async { self.render() } }
    }
    private var firstTurn = true
    private var busy = false
    private var lastHeard = ""
    private var lastReply = ""

    private var claudePath: String?
    private var whisperPath: String?

    // Menu items we update in place
    private let stateItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let heardItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let replyItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let projectItem = NSMenuItem(title: "", action: #selector(chooseProject), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        speaker.onLevel = { [weak self] level in self?.hud.setLevel(level) }
        speaker.onFinish = { [weak self] in
            guard let self else { return }
            if case .speaking = self.state { self.state = .idle }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        buildMenu()
        render()

        // Resolve external binaries off the main thread (login shell fallback is slow).
        workQueue.async { [self] in
            claudePath = findExecutable("claude")
            whisperPath = findExecutable("whisper-cli") ?? findExecutable("whisper-cpp")
            var missing: [String] = []
            if claudePath == nil { missing.append("claude CLI") }
            if whisperPath == nil { missing.append("whisper-cli (brew install whisper-cpp)") }
            if !FileManager.default.fileExists(atPath: Config.whisperModel) {
                missing.append("whisper model (run claude-voice/setup.sh)")
            }
            if !missing.isEmpty {
                state = .blocked("Missing: " + missing.joined(separator: ", "))
            }
        }

        requestPermissions()

        ptt.onDown = { [weak self] in self?.pttDown() }
        ptt.onUp = { [weak self] in self?.pttUp() }
        ptt.start()
    }

    private func requestPermissions() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) {
            // The system shows its own prompt; the app must be relaunched after granting.
            DispatchQueue.main.async {
                self.stateItem.title = "Grant Accessibility access, then relaunch"
            }
        }
    }

    // MARK: Push-to-talk

    private func pttDown() {
        if case .blocked = state { return }
        if busy { return }
        if speaker.isSpeaking {
            speaker.stop() // barge-in
        }
        do {
            try recorder.start()
            state = .recording
            meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.hud.setLevel(self.recorder.meterLevel())
            }
        } catch {
            state = .blocked("Mic error: \(error.localizedDescription)")
        }
    }

    private func pttUp() {
        meterTimer?.invalidate()
        meterTimer = nil
        guard case .recording = state else { return }
        guard let wav = recorder.stop() else {
            state = .idle
            return
        }
        busy = true
        state = .transcribing
        workQueue.async { [self] in
            defer { busy = false }
            guard let text = transcribe(wav), !text.isEmpty else {
                state = .idle
                return
            }
            DispatchQueue.main.async {
                self.lastHeard = text
                self.render()
            }
            state = .thinking
            let reply = askClaude(text)
            DispatchQueue.main.async {
                self.lastReply = reply
                self.render()
            }
            speak(reply)
        }
    }

    // MARK: Pipeline stages

    private func transcribe(_ wav: URL) -> String? {
        defer { try? FileManager.default.removeItem(at: wav) }
        guard let whisperPath else { return nil }
        let result = runProcess(
            whisperPath,
            ["-m", Config.whisperModel, "-f", wav.path, "--no-timestamps", "--no-prints"],
            timeout: 120
        )
        guard result.code == 0 else {
            state = .blocked("Transcription failed")
            return nil
        }
        return result.out
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func askClaude(_ text: String) -> String {
        guard let claudePath else { return "The claude CLI was not found." }
        var args = ["-p", text, "--append-system-prompt", VOICE_PROMPT]
        if !firstTurn { args.insert("--continue", at: 0) }
        args.append(contentsOf: Config.claudeArgs)
        let result = runProcess(claudePath, args, cwd: Config.projectDir)
        firstTurn = false
        if result.code != 0 {
            let err = result.err.isEmpty ? result.out : result.err
            return err.isEmpty
                ? "Claude Code returned an unknown error."
                : "Claude Code error: " + String(err.prefix(300))
        }
        let reply = result.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return reply.isEmpty ? "Claude Code finished but returned no text." : reply
    }

    private func speak(_ text: String) {
        state = .speaking
        let clipped = String(text.prefix(MAX_TTS_CHARS))
        DispatchQueue.main.async { self.speaker.speak(clipped) }
    }

    // MARK: UI

    private func buildMenu() {
        let menu = NSMenu()
        stateItem.isEnabled = false
        heardItem.isEnabled = false
        replyItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(.separator())
        menu.addItem(heardItem)
        menu.addItem(replyItem)
        menu.addItem(withTitle: "Copy Last Reply", action: #selector(copyReply), keyEquivalent: "c")
        menu.addItem(withTitle: "Stop Speaking", action: #selector(stopSpeaking), keyEquivalent: ".")
        menu.addItem(.separator())
        menu.addItem(withTitle: "New Conversation", action: #selector(newConversation), keyEquivalent: "n")
        projectItem.target = self
        menu.addItem(projectItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ClaudeVoice", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
        statusItem.menu = menu
    }

    private func render() {
        switch state {
        case .recording: hud.show(.recording)
        case .transcribing: hud.show(.transcribing)
        case .thinking: hud.show(.thinking)
        case .speaking: hud.show(.speaking)
        case .idle, .blocked: hud.hide()
        }
        stateItem.title = state.label
        heardItem.title = lastHeard.isEmpty ? "You: —" : "You: " + truncate(lastHeard)
        replyItem.title = lastReply.isEmpty ? "Claude: —" : "Claude: " + truncate(lastReply)
        projectItem.title = "Project: " + (NSString(string: Config.projectDir).abbreviatingWithTildeInPath) + "…"
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: state.label)
            button.image?.isTemplate = true
        }
    }

    private func truncate(_ s: String, max: Int = 60) -> String {
        s.count <= max ? s : String(s.prefix(max)) + "…"
    }

    // MARK: Menu actions

    @objc private func copyReply() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastReply, forType: .string)
    }

    @objc private func stopSpeaking() {
        speaker.stop()
    }

    @objc private func newConversation() {
        firstTurn = true
        lastHeard = ""
        lastReply = ""
        render()
    }

    @objc private func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: Config.projectDir)
        panel.prompt = "Use as Project"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            Config.projectDir = url.path
            firstTurn = true // new project ⇒ new conversation
            render()
        }
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
