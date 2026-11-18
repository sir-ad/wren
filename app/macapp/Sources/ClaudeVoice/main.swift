// ClaudeVoice — menu-bar push-to-talk for Claude Code.
//
// Hold the push-to-talk key (default Right ⌥) anywhere → speak → release →
// local whisper.cpp transcribes → `claude -p` streams its reply →
// sentences are spoken as they arrive (native TTS, audio-reactive HUD).
// Tap the key while Claude is working to cancel the turn.

import AppKit
import AVFoundation
import ServiceManagement

// MARK: - Config

enum Config {
    static let pttOptions: [(name: String, keyCode: UInt16, flag: NSEvent.ModifierFlags)] = [
        ("Right ⌥ Option", 61, .option),
        ("Right ⌘ Command", 54, .command),
    ]
    static var pttIndex: Int {
        get { min(max(UserDefaults.standard.integer(forKey: "pttIndex"), 0), pttOptions.count - 1) }
        set { UserDefaults.standard.set(newValue, forKey: "pttIndex") }
    }
    static var pttKey: (name: String, keyCode: UInt16, flag: NSEvent.ModifierFlags) {
        pttOptions[pttIndex]
    }
    static var projectDir: String {
        get {
            UserDefaults.standard.string(forKey: "projectDir") ?? NSHomeDirectory()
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
    static var voiceId: String {
        get { UserDefaults.standard.string(forKey: "voiceId") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "voiceId") }
    }
    static var claudeArgsString: String {
        get { UserDefaults.standard.string(forKey: "claudeArgs") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "claudeArgs") }
    }
    static var claudeArgs: [String] {
        claudeArgsString.split(separator: " ").map(String.init)
    }
}

let VOICE_PROMPT = """
You are being used through a VOICE interface: the user spoke this message and \
will HEAR your reply read aloud by text-to-speech. Answer concisely in plain \
spoken prose — no markdown, no headers, no code blocks unless explicitly asked \
(and then keep them tiny). Lead with the outcome in one or two sentences. \
If the task will take a while, still do it fully, then summarize what happened.

VISUAL WIDGETS: the user also sees a panel under the Mac's notch. When the answer has \
structure (a schedule, tickets/people/links, numbers, progress, a comparison, a checklist), \
END the reply with ONE fenced block opened by ```widget and containing JSON. It is drawn on \
screen and never read aloud, so keep the spoken part short ("Here's your afternoon.") and \
don't read the data out. Real data only; omit the block for simple answers.
{"type": "<type>", "title": "<short>", "items": [...]} with type one of:
- timeline: items {time, title, subtitle?, now?: true on the current/next one}
- list: items {title, subtitle?, meta? (short status), url? (https only), icon? (SF Symbol name), tone? good|warn|bad}
- stats: items {label, value, delta?, tone?} (max 4)
- progress: items {label, value 0-100, note?, tone?}
- bars: items {label, value (number)}, unit?
- checklist: items {text, done}
- table: columns [...], rows [[...]] (max 5 columns, 8 rows)
- note: body
"""

let MAX_SPOKEN_CHARS = 2_500 // speak at most this much; the rest stays in the menu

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

/// The office network re-signs HTTPS (Cloudflare gateway). Node-based tools need the
/// gateway certificate; set it here so voice keeps working after a reboot even
/// when `launchctl setenv` hasn't been re-run.
func withCompanyCertificate(_ env: inout [String: String]) {
    let cert = NSString(string: "~/.config/certs/cloudflare-gateway.pem").expandingTildeInPath
    if env["NODE_EXTRA_CA_CERTS"] == nil, FileManager.default.fileExists(atPath: cert) {
        env["NODE_EXTRA_CA_CERTS"] = cert
    }
}

struct ProcResult {
    let code: Int32
    let out: String
    let err: String
}

func runProcess(_ path: String, _ args: [String], cwd: String? = nil,
                timeout: TimeInterval = 120) -> ProcResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
    var env = ProcessInfo.processInfo.environment
    withCompanyCertificate(&env)
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:"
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

// MARK: - Push-to-talk monitor (configurable modifier key)

final class PTTMonitor {
    var onDown: () -> Void = {}
    var onUp: () -> Void = {}
    private var pressed = false
    private var monitors: [Any] = []

    func start() {
        let handle: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            let key = Config.pttKey
            guard event.keyCode == key.keyCode else { return }
            let down = event.modifierFlags.contains(key.flag)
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

// MARK: - App state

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
        case .idle: return "Idle — hold \(Config.pttKey.name) to talk"
        case .recording: return "Recording… (release to send)"
        case .transcribing: return "Transcribing…"
        case .thinking: return "Claude Code is working… (tap \(Config.pttKey.name) to cancel)"
        case .speaking: return "Speaking… (hold \(Config.pttKey.name) to interrupt)"
        case .blocked(let why): return why
        }
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let recorder = Recorder()
    private let ptt = PTTMonitor()
    private let speaker = Speaker()
    private let runner = ClaudeRunner()
    private let hud = JarvisHUD()
    private let prefs = PreferencesController()
    private let workQueue = DispatchQueue(label: "claudevoice.pipeline")
    private var meterTimer: Timer?

    // Dictation (Fn) + context + screen-share guard
    private let fn = FnMonitor()
    private let dictRecorder = Recorder()
    private let shareGuard = ScreenShareGuard()
    private let dictQueue = DispatchQueue(label: "claudevoice.dictation")
    private var dictTimer: Timer?
    private var dictStarted: Date?
    private var dictTarget: NSRunningApplication?
    private var lastDictation = ""
    private var turnContext = WorkContext()
    private var polishDictation: Bool {
        get { UserDefaults.standard.bool(forKey: "polishDictation") }
        set { UserDefaults.standard.set(newValue, forKey: "polishDictation"); hud.model.polish = newValue }
    }
    private let polishItem = NSMenuItem(title: "Polish dictation with Claude (slower)", action: #selector(togglePolish), keyEquivalent: "")
    private let hideItem = NSMenuItem(title: "Hide notch (presenting)", action: #selector(toggleHide), keyEquivalent: "h")
    private let smartItem = NSMenuItem(title: "Smarter answers (Opus, slower)", action: #selector(toggleSmart), keyEquivalent: "")
    private let widgetParser = WidgetStreamParser()
    private var speakThisTurn = true
    /// Sonnet by default: noticeably faster voice turns. Opus on request.
    private var voiceModel: String {
        get { UserDefaults.standard.string(forKey: "voiceModel") ?? "sonnet" }
        set { UserDefaults.standard.set(newValue, forKey: "voiceModel") }
    }

    private var state: AppState = .idle {
        didSet { DispatchQueue.main.async { self.render() } }
    }
    private var firstTurn = true
    private var runnerActive = false
    private var sentenceBuffer = ""
    private var spokenChars = 0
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
        if CommandLine.arguments.contains("--share-check") {
            print(shareGuard.diagnose())
            print("matched:", shareGuard.matches().joined(separator: " | "))
            exit(0)
        }
        speaker.onLevel = { [weak self] level in self?.hud.setLevel(level) }
        hud.setPTTName(Config.pttKey.name.replacingOccurrences(of: " Option", with: "")
            .replacingOccurrences(of: " Command", with: ""))
        speaker.onIdle = { [weak self] in self?.checkTurnComplete() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        buildMenu()
        render()

        try? FileManager.default.createDirectory(
            atPath: Config.modelsDir, withIntermediateDirectories: true)
        registerLoginItemOnce()

        // Resolve external binaries off the main thread (login shell fallback is slow).
        workQueue.async { [self] in
            claudePath = findExecutable("claude")
            whisperPath = findExecutable("whisper-cli") ?? findExecutable("whisper-cpp")
            var missing: [String] = []
            if claudePath == nil { missing.append("claude CLI") }
            if whisperPath == nil { missing.append("whisper-cli (brew install whisper-cpp)") }
            if !FileManager.default.fileExists(atPath: Config.whisperModel) {
                missing.append("whisper model (Preferences → download)")
            }
            if !missing.isEmpty {
                state = .blocked("Missing: " + missing.joined(separator: ", "))
            }
        }

        requestPermissions()

        ptt.onDown = { [weak self] in self?.pttDown() }
        ptt.onUp = { [weak self] in self?.pttUp() }
        ptt.start()

        widgetParser.onText = { [weak self] t in
            guard let self else { return }
            self.hud.appendReply(t)
            self.sentenceBuffer += t
            self.flushSentences(force: false)
        }
        widgetParser.onWidgets = { [weak self] ws in self?.hud.addWidgets(ws) }
        hud.onAsk = { [weak self] q in self?.ask(q) }

        fn.onStart = { [weak self] in self?.dictStart() }
        fn.onStop = { [weak self] in self?.dictStop() }
        fn.onCancel = { [weak self] in self?.dictCancel() }
        fn.start()

        hud.model.polish = polishDictation
        shareGuard.onChange = { [weak self] on in self?.hud.setSharing(on) }
        shareGuard.start()
        Vocabulary.ensureFile()

        if CommandLine.arguments.contains("--notch-demo") { runNotchDemo() }
    }

    // MARK: Dictation (hold fn anywhere → text typed where the cursor is)

    private func dictStart() {
        guard case .idle = state, whisperPath != nil else { fn.reset(); return }
        dictTarget = NSWorkspace.shared.frontmostApplication
        do { try dictRecorder.start() } catch {
            hud.dictation(.failed("Mic unavailable")); return
        }
        dictStarted = Date()
        hud.dictation(.listening(app: dictTarget?.localizedName, locked: false))
        var wasLocked = false
        dictTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.hud.setLevel(self.dictRecorder.meterLevel())
            if self.fn.isLocked != wasLocked {
                wasLocked = self.fn.isLocked
                self.hud.dictation(.listening(app: self.dictTarget?.localizedName, locked: wasLocked))
            }
        }
    }

    private func dictCancel() {
        dictTimer?.invalidate(); dictTimer = nil
        if let wav = dictRecorder.stop() { try? FileManager.default.removeItem(at: wav) }
        hud.dictationCancelled()
    }

    private func dictStop() {
        dictTimer?.invalidate(); dictTimer = nil
        guard let wav = dictRecorder.stop() else { hud.dictationCancelled(); return }
        if Date().timeIntervalSince(dictStarted ?? Date()) < 0.35 {
            try? FileManager.default.removeItem(at: wav); hud.dictationCancelled(); return
        }
        hud.dictation(.processing)
        let target = dictTarget
        let polish = polishDictation
        dictQueue.async { [self] in
            guard let raw = transcribe(wav, blockOnFail: false), !raw.isEmpty else {
                hud.dictation(.failed("Didn't catch that")); return
            }
            var text = DictationCleanup.local(raw)
            if polish, let claudePath, !text.isEmpty {
                let dir = NSString(string: "~/.jarvis/work").expandingTildeInPath
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                let r = runProcess(claudePath, ["-p", DictationCleanup.polishPrompt(text, app: target?.localizedName),
                                                "--model", "haiku", "--max-turns", "1", "--output-format", "text"],
                                   cwd: dir, timeout: 15)
                let out = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
                if r.code == 0, !out.isEmpty, out.count < text.count * 2 + 40 { text = out }
            }
            guard !text.isEmpty else { hud.dictation(.failed("Didn't catch that")); return }
            DispatchQueue.main.async {
                // Only type into the app you were in when you started speaking.
                self.lastDictation = text
                let words = text.split { $0 == " " || $0 == "\n" }.count
                TextInserter.insertWhenFrontmost(text, target: target) { typed in
                    self.hud.dictation(.done(typed ? "\(words) word\(words == 1 ? "" : "s") typed"
                                                   : "Copied · press ⌘V"))
                }
            }
        }
    }

    /// Plays every notch state with sample data (no mic, no Claude). Each step
    /// lasts `step` seconds; set NOTCH_DEMO_STEP to slow it down for screenshots.
    private func runNotchDemo() {
        let step = Double(ProcessInfo.processInfo.environment["NOTCH_DEMO_STEP"] ?? "") ?? 3.5
        let reply = "In this morning's payroll sync you settled on a 30-day encashment cap. "
            + "Tax treatment is still open, and Ryan owes the API estimate by Thursday."
        var t = 1.0
        func at(_ f: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f); t += step
        }
        var levelTimer: Timer?
        func wiggle(_ on: Bool) {
            levelTimer?.invalidate()
            guard on else { hud.setLevel(0); return }
            levelTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { _ in
                self.hud.setLevel(CGFloat.random(in: 0.25...0.9))
            }
        }
        at { self.hud.dictation(.listening(app: "Microsoft Teams", locked: false)); wiggle(true) }
        at { self.hud.dictation(.listening(app: "Microsoft Teams", locked: true)) }
        at { wiggle(false); self.hud.dictation(.processing) }
        at { self.hud.dictation(.done("18 words typed")) }
        at { self.hud.setContextApp("Google Chrome"); self.hud.show(.recording); wiggle(true) }
        at { wiggle(false); self.hud.show(.transcribing) }
        at {
            self.hud.setHeard("What did we decide in the payroll sync this morning?")
            self.hud.show(.thinking)
            self.hud.setActivity(describeTool("mcp__screenpipe__list-meetings"))
        }
        at { self.hud.setActivity(describeTool("mcp__atlassian__searchJiraIssuesUsingJql")) }
        at {
            self.hud.show(.speaking); wiggle(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                self.hud.addWidgets(JarvisWidget.parse(#"""
                [{"type":"timeline","title":"Rest of today","items":[
                  {"time":"14:00","title":"Monthly roadmap","subtitle":"Max, Ken, Leo"},
                  {"time":"15:00","title":"HubSpot | Jira idea (TO & ATS)","subtitle":"Theo, Mariah","now":true},
                  {"time":"16:30","title":"Kiosk iOS QA sync","subtitle":"Felix, Ivy"}]},
                 {"type":"stats","title":"Encashment","items":[
                  {"label":"Clients using it","value":42,"delta":"12%"},
                  {"label":"Open stories","value":4,"delta":"+1 today","tone":"warn"},
                  {"label":"QA target","value":"2 Dec","tone":"good"}]}]
                """#))
            }
            for (i, w) in reply.split(separator: " ").enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.09) {
                    self.hud.appendReply(String(w) + " ")
                }
            }
        }
        t += 1.5
        at { wiggle(false); self.hud.setReply(reply); self.hud.hide() }
        t += 6
        at {
            let card = NSString(string: "~/.local/bin/jarvis-card").expandingTildeInPath
            _ = runProcess(card, ["add", "Payroll sync in 5 min", "--kind", "meeting", "--id", "demo-meet",
                                  "--subtitle", "Nina, Ryan, Freya · Teams", "--ttl", "10m"])
            _ = runProcess(card, ["add", "Leave Encashment PRD v3", "--kind", "artifact", "--id", "demo-prd",
                                  "--subtitle", "3 open comments · edited Fri", "--ttl", "10m",
                                  "--body", "Nina asked for cap options last week. Open question: tax treatment."])
            _ = runProcess(card, ["add", "ABC-518 · Encashment cap config", "--kind", "jira", "--id", "demo-jira",
                                  "--subtitle", "In progress · Ryan", "--ttl", "10m"])
        }
        t += 3
        at { self.hud.attention("Demo finished. Clear the sample cards with: jarvis-card clear") }
    }

    private func registerLoginItemOnce() {
        // Auto-enable once when running from /Applications; Preferences can turn it off.
        guard Bundle.main.bundlePath.hasPrefix("/Applications/"),
              !UserDefaults.standard.bool(forKey: "didAutoLoginItem")
        else { return }
        try? SMAppService.mainApp.register()
        UserDefaults.standard.set(true, forKey: "didAutoLoginItem")
    }

    private func requestPermissions() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) {
            DispatchQueue.main.async {
                self.stateItem.title = "Grant Accessibility access, then relaunch"
            }
        }
    }

    // MARK: Push-to-talk state machine

    private func pttDown() {
        if fn.active { return } // dictating
        if case .blocked(let why) = state {
            // Re-check: maybe the model was downloaded or the CLI installed since.
            guard dependenciesReady() else { hud.attention(why); return }
            state = .idle
        }
        switch state {
        case .blocked, .transcribing, .recording:
            return
        case .thinking:
            runner.cancel() // tap while working = cancel the turn
        case .speaking:
            if runnerActive { runner.cancel(); runnerActive = false } // drop late deltas now
            speaker.stop()
            startRecording() // barge-in: interrupt and talk over it
            captureContext()
        case .idle:
            startRecording()
            captureContext()
        }
    }

    /// App, window and selection, captured after recording starts (no clipped words)
    /// and off the main thread (Accessibility calls can be slow).
    private func captureContext() {
        DispatchQueue.global(qos: .userInitiated).async {
            let ctx = ContextReader.capture()
            DispatchQueue.main.async {
                self.turnContext = ctx
                self.hud.setContextApp(ctx.app)
            }
        }
    }

    private func dependenciesReady() -> Bool {
        if claudePath == nil { claudePath = findExecutable("claude") }
        if whisperPath == nil { whisperPath = findExecutable("whisper-cli") ?? findExecutable("whisper-cpp") }
        return claudePath != nil && whisperPath != nil && FileManager.default.fileExists(atPath: Config.whisperModel)
    }

    private func pttUp() {
        meterTimer?.invalidate()
        meterTimer = nil
        guard case .recording = state else { return }
        guard let wav = recorder.stop() else {
            state = .idle
            return
        }
        state = .transcribing
        runner.prepare()
        workQueue.async { [self] in
            guard let text = transcribe(wav), !text.isEmpty else {
                if case .transcribing = state { state = .idle }
                return
            }
            DispatchQueue.main.async {
                self.lastHeard = text
                self.render()
            }
            hud.beginTurn(heard: text)
            let ctx = DispatchQueue.main.sync { () -> WorkContext in self.speakThisTurn = true; return self.turnContext }
            state = .thinking
            runTurn(text, context: ctx)
        }
    }

    private func startRecording() {
        do {
            try recorder.start()
            state = .recording
            let t = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.hud.setLevel(self.recorder.meterLevel())
            }
            meterTimer = t
        } catch {
            state = .blocked("Mic error: \(error.localizedDescription)")
        }
    }

    // MARK: Pipeline

    private func transcribe(_ wav: URL, blockOnFail: Bool = true) -> String? {
        defer { try? FileManager.default.removeItem(at: wav) }
        guard let whisperPath else { return nil }
        var args = ["-m", Config.whisperModel, "-f", wav.path,
                    "--no-timestamps", "--no-prints"]
        if !Config.whisperModel.hasSuffix(".en.bin") {
            args += ["-l", "auto"] // multilingual model: detect the language
        }
        let vocab = Vocabulary.whisperPrompt() // names + jargon → correct spellings
        if !vocab.isEmpty { args += ["--prompt", vocab] }
        let result = runProcess(whisperPath, args, timeout: 120)
        guard result.code == 0 else {
            if blockOnFail { hud.attention("Couldn't transcribe that. Try again.") }
            return nil
        }
        return result.out
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Runs on workQueue. Streams Claude's reply; sentences are spoken as
    /// they complete while the CLI keeps working.
    private func runTurn(_ text: String, context: WorkContext = WorkContext()) {
        guard let claudePath else {
            state = .blocked("Missing: claude CLI")
            return
        }
        DispatchQueue.main.async {
            self.runnerActive = true
            self.sentenceBuffer = ""
            self.spokenChars = 0
            self.widgetParser.reset()
        }
        var args = Config.claudeArgs
        if !args.contains("--model") { args += ["--model", voiceModel] }
        let prefix = (context.promptPrefix(for: text) ?? "") + AmbientContext.snapshot()
        let wasFirstTurn = firstTurn
        firstTurn = false
        let outcome = runner.run(
            prompt: prefix + text, firstTurn: wasFirstTurn, claudePath: claudePath,
            cwd: Config.projectDir, extraArgs: args,
            systemPrompt: VOICE_PROMPT,
            onTool: { [weak self] name in self?.hud.setActivity(describeTool(name)) }
        ) { delta in
            DispatchQueue.main.async { self.ingest(delta) }
        }
        DispatchQueue.main.async {
            self.runnerActive = false
            if outcome.cancelled {
                self.speaker.stop()
                self.sentenceBuffer = ""
                self.lastReply = "(cancelled)"
                switch self.state {
                case .thinking, .speaking:
                    self.hud.setReply("")
                    self.state = .idle
                default: break // already recording the next question
                }
                return
            }
            self.widgetParser.finish()
            self.flushSentences(force: true)
            let display = WidgetStreamParser.strip(outcome.text)
            self.lastReply = display.isEmpty && outcome.failed ? "(error)" : display
            if !display.isEmpty { self.hud.setReply(display) }
            if outcome.failed { self.hud.attention("Claude Code returned an error. Check `claude auth status` in a terminal.") }
            self.render()
            if outcome.failed && self.spokenChars == 0 {
                NSSound(named: "Basso")?.play()
            }
            self.checkTurnComplete()
        }
    }

    /// Main thread. Accumulates streamed text; enqueues completed sentences.
    private func ingest(_ delta: String) {
        guard runnerActive else { return } // late deltas after cancel
        widgetParser.feed(delta) // text → speech + notch; ```widget blocks → widgets
    }

    private func flushSentences(force: Bool) {
        var chunk: String?
        if force {
            chunk = sentenceBuffer
            sentenceBuffer = ""
        } else {
            // Cut at the LAST sentence end (. ! ? … or newline) followed by
            // whitespace — trailing "." might be "3.14" still streaming.
            var cut: String.Index?
            var i = sentenceBuffer.startIndex
            while i < sentenceBuffer.endIndex {
                let ch = sentenceBuffer[i]
                let next = sentenceBuffer.index(after: i)
                if ch == "\n" {
                    cut = next
                } else if ".!?…".contains(ch), next < sentenceBuffer.endIndex,
                          sentenceBuffer[next].isWhitespace {
                    cut = next
                }
                i = next
            }
            if let c = cut {
                chunk = String(sentenceBuffer[..<c])
                sentenceBuffer = String(sentenceBuffer[c...])
            }
        }
        guard let chunk else { return }
        let clean = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, spokenChars < MAX_SPOKEN_CHARS else { return }
        spokenChars += clean.count
        if case .thinking = state { state = .speaking }
        guard speakThisTurn else { return } // typed question → silent answer in the notch
        speaker.enqueue(clean)
    }

    private func checkTurnComplete() {
        DispatchQueue.main.async {
            guard !self.runnerActive, !self.speaker.isActive else { return }
            switch self.state {
            case .thinking, .speaking: self.state = .idle
            default: break
            }
        }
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
        smartItem.state = voiceModel == "opus" ? .on : .off
        menu.addItem(smartItem)
        projectItem.target = self
        menu.addItem(projectItem)
        menu.addItem(.separator())
        let dictHeader = NSMenuItem(title: "Dictation: hold fn anywhere · double-tap fn for hands-free", action: nil, keyEquivalent: "")
        dictHeader.isEnabled = false
        menu.addItem(dictHeader)
        polishItem.state = polishDictation ? .on : .off
        menu.addItem(polishItem)
        menu.addItem(withTitle: "Paste Last Dictation", action: #selector(pasteLastDictation), keyEquivalent: "v")
        menu.addItem(withTitle: "Edit Vocabulary…", action: #selector(editVocabulary), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(hideItem)
        menu.addItem(withTitle: "Check Screen-Share Detection…", action: #selector(checkShare), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Preferences…", action: #selector(showPreferences), keyEquivalent: ",")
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
        case .idle: hud.hide()
        case .blocked(let why): hud.attention(why)
        }
        stateItem.title = state.label
        heardItem.title = lastHeard.isEmpty ? "You: —" : "You: " + truncate(lastHeard)
        replyItem.title = lastReply.isEmpty ? "Claude: —" : "Claude: " + truncate(lastReply)
        projectItem.title = "Project: "
            + (NSString(string: Config.projectDir).abbreviatingWithTildeInPath) + "…"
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
        checkTurnComplete()
    }

    /// A question typed into the notch: same pipeline, answered silently.
    private func ask(_ q: String) {
        guard case .idle = state, !fn.active else { return }
        hud.beginTurn(heard: q)
        lastHeard = q
        speakThisTurn = false
        state = .thinking
        runner.prepare()
        workQueue.async { [self] in
            let ctx = ContextReader.capture()
            hud.setContextApp(ctx.app)
            runTurn(q, context: ctx)
        }
    }

    @objc private func toggleSmart() {
        voiceModel = voiceModel == "opus" ? "sonnet" : "opus"
        smartItem.state = voiceModel == "opus" ? .on : .off
    }

    @objc private func togglePolish() {
        polishDictation.toggle()
        polishItem.state = polishDictation ? .on : .off
    }

    @objc private func pasteLastDictation() {
        guard !lastDictation.isEmpty else { return }
        TextInserter.insert(lastDictation)
    }

    @objc private func editVocabulary() {
        Vocabulary.ensureFile()
        NSWorkspace.shared.open(URL(fileURLWithPath: Vocabulary.file))
    }

    @objc private func toggleHide() {
        shareGuard.manualHide.toggle()
        hideItem.state = shareGuard.manualHide ? .on : .off
    }

    @objc private func checkShare() {
        let path = NSString(string: "~/.jarvis/share-check.txt").expandingTildeInPath
        try? shareGuard.diagnose().write(toFile: path, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func newConversation() {
        firstTurn = true
        lastHeard = ""
        lastReply = ""
        render()
    }

    @objc private func showPreferences() {
        prefs.show()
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

// MARK: - Tool activity → plain words for the notch

func describeTool(_ raw: String) -> NotchActivity {
    let n = raw.lowercased()
    func has(_ s: String...) -> Bool { s.contains { n.contains($0) } }
    if has("peekaboo") {
        return NotchActivity(symbol: "eye", text: "Looking at your screen")
    }
    if has("screenpipe") {
        if has("meeting") { return NotchActivity(symbol: "person.2.wave.2", text: "Recalling the meeting") }
        return NotchActivity(symbol: "clock.arrow.circlepath", text: "Searching your screen history")
    }
    if has("jira", "issue", "jql") { return NotchActivity(symbol: "checklist", text: "Checking Jira") }
    if has("confluence") { return NotchActivity(symbol: "doc.text", text: "Reading Confluence") }
    if has("calendar", "meeting_availability", "available_time") {
        return NotchActivity(symbol: "calendar", text: "Checking your calendar")
    }
    if has("email", "outlook_email", "gmail") { return NotchActivity(symbol: "envelope", text: "Searching your mail") }
    if has("teams", "chat_message") { return NotchActivity(symbol: "bubble.left.and.bubble.right", text: "Searching Teams") }
    if has("sharepoint", "drive") { return NotchActivity(symbol: "folder", text: "Searching files") }
    if has("figma") { return NotchActivity(symbol: "paintpalette", text: "Opening Figma") }
    if has("artifact", "claude docs") { return NotchActivity(symbol: "doc.richtext", text: "Finding your artifacts") }
    if has("toolsearch") { return NotchActivity(symbol: "magnifyingglass", text: "Picking the right tool") }
    if n == "bash" { return NotchActivity(symbol: "terminal", text: "Running a quick check") }
    if has("read", "grep", "glob") { return NotchActivity(symbol: "doc.text.magnifyingglass", text: "Reading files") }
    if has("web") { return NotchActivity(symbol: "globe", text: "Searching the web") }
    return NotchActivity(symbol: "sparkles", text: "Working")
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
