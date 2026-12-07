// Listener — hands-free Wren. Talks to the `wren-listen` worker (openWakeWord, Silero VAD,
// smart-turn, WeSpeaker voiceprint) over stdin/stdout.
//   • "Hey Jarvis", checked against your voice
//   • attention mode: after a conversation, just keep talking (your voice only)
//   • talk-over: start speaking while Wren talks and it ducks, then stops if it's you
//   • enrolment: "Train my voice" builds the voiceprint and a wake-word verifier
// The mic lives in AudioCore (echo-cancelled through the speakers) and is released whenever the
// listener is paused: in calls, during screen shares, while dictating, or when switched off.

import Accelerate
import AVFoundation
import Foundation

final class Listener {
    /// you | other | unsure (voiceprint, can't tell yet) | none (no voiceprint)
    enum Verdict: String { case you, other, unsure, none }
    enum Event {
        case wake(score: Double, voice: Double)
        case rejected(voice: Double)
        case level(CGFloat)
        case utterance(URL, voice: Double, source: String, verdict: Verdict)
        case onset, offset
        case barge(voice: Double, verdict: Verdict)
        case voice(Double, Verdict)
        case enrolled(kind: String, count: Int)
        case enrollFailed(String)
        case voiceprint(clips: Int, accept: Double, verifier: Bool)
        case nothing
        case error(String)
    }

    static var hasVoiceprint: Bool {
        FileManager.default.fileExists(atPath: voiceDir + "/voiceprint.json")
    }
    static let voiceDir = NSString(string: "~/Library/Application Support/Wren/voice").expandingTildeInPath

    /// Attention mode: after a spoken answer, keep listening (your voice only) for this long.
    static var attentionSeconds: Double {
        get { UserDefaults.standard.object(forKey: "attentionSeconds") as? Double ?? 180 }
        set { UserDefaults.standard.set(newValue, forKey: "attentionSeconds") }
    }

    var onEvent: (Event) -> Void = { _ in }
    /// Push-to-talk recording from the same echo-cancelled 16 kHz stream (audio thread).
    static var tapSink: (([Int16]) -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private(set) var paused = false
    private var stopping = false
    private var restarts = 0

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "wakeWord") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "wakeWord") }
    }

    private var path: String? {
        let p = NSString(string: "~/.local/bin/wren-listen").expandingTildeInPath
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    func start() {
        guard Self.enabled, process == nil, let path else { return }
        stopping = false
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["--pipe"]     // the app owns the mic; the worker only listens to frames
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        // Keep the tail of stderr so a crash says why (it used to go to /dev/null).
        var errTail = Data()
        let errLock = NSLock()
        p.standardError = errPipe
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            errLock.lock(); errTail.append(d); if errTail.count > 2000 { errTail = errTail.suffix(800) }; errLock.unlock()
        }
        let born = Date()
        p.qualityOfService = .utility
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in self?.read(h.availableData) }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self else { return }
                self.process = nil
                self.input = nil                      // writes to a dead worker were the "listener: write failed" lines
                if !self.stopping {
                    errLock.lock(); let tail = String(decoding: errTail.suffix(300), as: UTF8.self); errLock.unlock()
                    wrenLog("listener: worker exited (status \(proc.terminationStatus))"
                              + (tail.isEmpty ? "" : ": " + tail.replacingOccurrences(of: "\n", with: " ⏎ ")))
                }
                // A worker that ran a while before dying isn't a crash loop: don't let 5 crashes over days end hands-free.
                if Date().timeIntervalSince(born) > 60 { self.restarts = 0 }
                // Crashed or killed: come back (with backoff), unless we stopped it on purpose.
                guard !self.stopping, Self.enabled else { return }
                guard self.restarts < 5 else { wrenLog("listener: worker keeps crashing; hands-free off until relaunch"); return }
                self.restarts += 1
                let wasPaused = self.paused
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(self.restarts * 3)) {
                    self.start()
                    if wasPaused { self.paused = false; self.setPaused(true) }
                }
            }
        }
        do { try p.run() } catch { wrenLog("listener: couldn't start (\(error.localizedDescription))"); return }
        process = p
        input = inPipe.fileHandleForWriting
        paused = false
        startMic()
        wrenLog("listener: listening for \"Hey Jarvis\"")
    }

    // Microphone (in-app, so it uses Wren's own permission; shared with the voice) --------

    private var pending = [Int16]()
    private let writeQueue = DispatchQueue(label: "wren.listener.write")
    private var micStarted = false

    private func startMic() {
        guard !micStarted else { return }
        micStarted = true
        AudioCore.shared.startMic { [weak self] buf in self?.convert(buf) }
    }

    private func stopMic() {
        guard micStarted else { return }
        micStarted = false
        AudioCore.shared.stopMic()
        writeQueue.async { self.pending.removeAll() }
    }

    private var sentFrames = 0
    private var loggedFirst = false

    private var phase: Double = 0          // resampler position carried across buffers
    private var lastSample: Float = 0
    private var firHistory: [Float] = []   // input carried over between buffers (FIR path)
    private var firTaps: [Float] = []
    private var firFactor = 0

    /// Windowed-sinc low-pass for decimating by `factor` (cutoff at 90% of the new Nyquist, Blackman window).
    private static func lowpass(factor: Int, taps: Int = 96) -> [Float] {
        let fc = 0.9 / (2.0 * Double(factor))           // cycles per input sample
        let m = Double(taps - 1)
        var h = (0..<taps).map { i -> Double in
            let x = Double(i) - m / 2
            let sinc = x == 0 ? 2 * fc : sin(2 * .pi * fc * x) / (.pi * x)
            let w = 0.42 - 0.5 * cos(2 * .pi * Double(i) / m) + 0.08 * cos(4 * .pi * Double(i) / m)
            return sinc * w
        }
        let sum = h.reduce(0, +)
        h = h.map { $0 / sum }
        return h.map(Float.init)
    }

    /// Mic buffer (any rate, float) → 16 kHz int16. At whole-number ratios (48 kHz, 32 kHz, the usual case) it's
    /// a proper anti-aliased decimation (96-tap FIR through vDSP); the old 3-sample box average let 8–16 kHz
    /// fold back into the band the wake model listens to at only about -6 dB. Other rates (44.1 kHz) keep the
    /// box average, which carries its fractional position across buffers so the output rate stays exact.
    private func convert(_ buf: AVAudioPCMBuffer) {
        if !loggedFirst { loggedFirst = true; wrenLog("listener: mic audio flowing (\(buf.format.sampleRate) Hz)") }
        guard let src = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
        let n = Int(buf.frameLength)
        let step = buf.format.sampleRate / 16000.0       // 3.0 at 48 kHz
        var samples: [Int16] = []
        samples.reserveCapacity(Int(Double(n) / step) + 2)
        let whole = Int(step.rounded())
        if whole >= 1, abs(step - Double(whole)) < 1e-6 {
            if whole == 1 {
                for i in 0..<n { samples.append(Int16(max(-1, min(1, src[i])) * 32767)) }
            } else {
                if firFactor != whole { firFactor = whole; firTaps = Self.lowpass(factor: whole); firHistory = [] }
                let p = firTaps.count
                firHistory.append(contentsOf: UnsafeBufferPointer(start: src, count: n))
                let outN = firHistory.count >= p ? (firHistory.count - p) / whole + 1 : 0
                if outN > 0 {
                    var out = [Float](repeating: 0, count: outN)
                    vDSP_desamp(firHistory, vDSP_Stride(whole), firTaps, &out, vDSP_Length(outN), vDSP_Length(p))
                    for v in out { samples.append(Int16(max(-1, min(1, v)) * 32767)) }
                    firHistory.removeFirst(outN * whole)
                }
            }
        } else {
            var pos = phase
            while pos + step <= Double(n) {
                let i0 = Int(pos), i1 = min(n, Int(pos + step))
                var acc: Float = 0
                for i in i0..<max(i1, i0 + 1) { acc += src[min(i, n - 1)] }
                let v = acc / Float(max(1, i1 - i0))
                samples.append(Int16(max(-1, min(1, v)) * 32767))
                pos += step
            }
            phase = pos - Double(n)
        }
        guard !samples.isEmpty else { return }
        LiveCaptions.shared.feed(samples)      // no-op unless you're mid-sentence
        Self.tapSink?(samples)
        spotQueue.async { self.spot(samples) }
        writeQueue.async {
            self.pending += samples
            while self.pending.count >= 1280 {
                let frame = Array(self.pending.prefix(1280))
                self.pending.removeFirst(1280)
                var msg = Data([0x41]) // "A"
                frame.withUnsafeBufferPointer { msg.append(Data(buffer: $0)) }
                do { try self.input?.write(contentsOf: msg) } catch {
                    if self.sentFrames % 100 == 0 { wrenLog("listener: write failed (\(error.localizedDescription))") }
                }
                self.sentFrames += 1
                if self.sentFrames == 50 { wrenLog("listener: 50 frames sent to the worker") }
            }
        }
    }

    func stop() {
        stopping = true
        stopMic()
        send("quit")
        process?.terminate()
        process = nil
        input = nil
    }

    func setPaused(_ p: Bool) {
        guard p != paused else { return }
        wrenLog("listener: \(p ? "paused" : "resumed")")
        paused = p
        if p { stopMic(); speakingSent = false } else { startMic() }   // paused = the mic is really released
        send(p || deaf ? "pause" : "resume")
    }

    /// Dictation: the ears stop listening for "Hey Jarvis" but the mic stays open (dictation records the same
    /// stream). Releasing and reopening the echo-cancelled mic cost ~1 s at each end and clipped first words.
    private(set) var deaf = false
    func setDeaf(_ d: Bool) {
        guard d != deaf else { return }
        deaf = d
        if !paused { send(d ? "pause" : "resume") }
    }

    // MARK: Second wake path: Apple's on-device recogniser listening for the name
    //
    // The wake-word model scores the echo-cancelled mic poorly at a normal speaking volume (logs: ~0.0 when
    // talking normally, 0.46–0.59 only when calling out). So whenever someone is speaking, the same frames also
    // go to SpeechAnalyzer (on-device, nothing leaves the Mac); "Jarvis" in its text wakes Wren the same way.
    static var spotEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "wake.spotter") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "wake.spotter") }
    }
    private let spotQueue = DispatchQueue(label: "wren.listener.spot")
    private lazy var spotter: LiveCaptions = {
        let c = LiveCaptions()
        c.ignoresSetting = true
        c.extraVocab = ["Jarvis", "Hey Jarvis"]
        c.onText = { [weak self] text in self?.spotted(text) }
        return c
    }()
    private var spotActive = false, spotFired = false
    private var spotStart = Date(), spotLoud = Date(), spotCooldown = Date.distantPast
    private var preroll: [Int16] = []
    private var wrenTalking = false
    /// When the worker's voice detector last heard speech (spotQueue). The spotter starts only then: on any
    /// sound over -48 dBFS it ran Apple's recogniser through music, typing and fans (~10% of a core).
    private var lastSpeech = Date.distantPast

    private func spot(_ samples: [Int16]) {
        guard Self.spotEnabled, !paused, !deaf, !wrenTalking, Date() > spotCooldown else {
            if spotActive { spotter.end(); spotActive = false }
            preroll.removeAll(keepingCapacity: true)
            return
        }
        if !spotter.ready { spotter.prepare(); return }
        var acc: Float = 0
        for v in samples { let f = Float(v) / 32768; acc += f * f }
        let loud = (acc / Float(max(1, samples.count))).squareRoot() > 0.004
        let now = Date()
        if !spotActive {
            preroll += samples
            // 1 s before the sound: the worker's "speech" arrives ~0.2–0.3 s after the voice starts.
            if preroll.count > 16000 { preroll.removeFirst(preroll.count - 16000) }
            guard loud, now.timeIntervalSince(lastSpeech) < 1.5 else { return }
            spotter.begin()
            spotter.feed(preroll)
            preroll.removeAll(keepingCapacity: true)
            spotActive = true; spotFired = false; spotStart = now; spotLoud = now
            return
        }
        spotter.feed(samples)
        if loud { spotLoud = now }
        if now.timeIntervalSince(spotLoud) > 1.0 || now.timeIntervalSince(spotStart) > 8 {
            spotter.end(); spotActive = false
        }
    }

    /// When the acoustic wake model last came close ("near" from the worker). Main thread.
    private var lastNear = Date.distantPast

    /// Main thread: partial text from the spotter.
    private func spotted(_ text: String) {
        guard !spotFired, !paused, !deaf, !wrenTalking else { return }
        let nearMiss = Date().timeIntervalSince(lastNear) < 2.0
        guard let why = WakeName.addressed(text, nearMiss: nearMiss) else { return }
        spotFired = true
        wrenLog("listener: heard the name (speech recogniser, \(why)): \"\(text.suffix(60))\"")
        send("spot")
        spotQueue.async {
            self.spotCooldown = Date().addingTimeInterval(5)
            if self.spotActive { self.spotter.end(); self.spotActive = false }
        }
    }

    /// Open the follow-up window (speech counts without the wake word for ~8 s).
    func follow() { if !paused { send("follow") } }

    /// Attention mode: speech in your voice counts without the wake word for `seconds` (0 ends it).
    func attend(_ seconds: Double) { if !paused { send("attend \(Int(seconds))") } }

    /// Wren is talking: watch for you talking over it. Only when that can't be Wren's own voice
    /// leaking back (echo-cancelled or headphones), or when a voiceprint can tell you apart.
    private var speakingSent = false
    func setSpeaking(_ on: Bool) {
        spotQueue.async { self.wrenTalking = on }
        let want = on && !paused && (AudioCore.shared.echoSafe || Self.hasVoiceprint)
        guard want != speakingSent else { return }
        speakingSent = want
        send("speaking \(want ? 1 : 0)")
    }

    /// Decline a talk-over the worker is capturing.
    func drop() { send("drop") }

    func enroll(_ what: String) { send("enroll \(what)") }

    private func send(_ cmd: String) {
        writeQueue.async {
            guard let input = self.input else { return }
            try? input.write(contentsOf: Data([0x43]) + Data((cmd + "\n").utf8)) // "C"
        }
    }

    private func read(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        buffer.append(chunk)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer.prefix(upTo: nl), as: UTF8.self)
            buffer.removeSubrange(...nl)
            let parts = line.split(separator: " ").map(String.init)
            guard let kind = parts.first else { continue }
            func d(_ i: Int) -> Double { parts.count > i ? Double(parts[i]) ?? -1 : -1 }
            func v(_ i: Int) -> Verdict { parts.count > i ? Verdict(rawValue: parts[i]) ?? .none : .none }
            let rest = parts.dropFirst().joined(separator: " ")
            let ev: Event?
            switch kind {
            case "near": DispatchQueue.main.async { self.lastNear = Date() }; ev = nil
            case "speech": spotQueue.async { self.lastSpeech = Date() }; ev = nil
            case "wake": ev = .wake(score: d(1), voice: d(2))
            case "rejected": ev = .rejected(voice: d(1))
            case "level": ev = .level(CGFloat(max(0, d(1))))
            case "utterance" where parts.count > 1:
                ev = .utterance(URL(fileURLWithPath: parts[1]), voice: d(2), source: parts.count > 3 ? parts[3] : "wake", verdict: v(4))
            case "onset": ev = .onset
            case "offset": ev = .offset
            case "barge": ev = .barge(voice: d(1), verdict: v(2))
            case "voice": ev = .voice(d(1), v(2))
            case "enrolled": ev = .enrolled(kind: parts.count > 1 ? parts[1] : "", count: Int(d(2)))
            case "enroll-failed": ev = .enrollFailed(rest)
            case "voiceprint": ev = .voiceprint(clips: Int(d(1)), accept: d(2), verifier: d(3) == 1)
            case "nothing": ev = .nothing
            case "error": ev = .error(rest)
            default: ev = nil
            }
            if let ev { DispatchQueue.main.async { self.onEvent(ev) } }
        }
    }
}
