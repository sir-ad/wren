// Speaker — queued text-to-speech with real audio levels.
//
// Sentences are enqueued as they stream in from Claude. Each is rendered to a
// file — by the local neural voice (Kokoro via `wren-tts`) when it's installed,
// otherwise by the best installed system voice — then played with AVAudioPlayer
// metering so the HUD rides the actual waveform. The next sentence renders while
// the current one plays, so speech is continuous, with a short breath between
// sentences and a longer one between paragraphs. All public methods are main-thread.

import AVFoundation
import AppKit

final class Speaker: NSObject {
    var onLevel: ((CGFloat) -> Void)?
    var onIdle: (() -> Void)?   // queue fully drained
    var onStart: (() -> Void)?  // audio started coming out (the ears switch on talk-over detection)
    var onStopped: (() -> Void)? // stop() cut it off
    var onSentence: ((Int) -> Void)? // the nth spoken chunk of this answer started (the Stage follows along)
    /// What's being said right now (so an interruption can tell Claude where it was cut off).
    private(set) var currentText = ""
    private var readyText = ""
    private(set) var spokenSoFar: [String] = []

    private let synth = AVSpeechSynthesizer()
    private let neural = NeuralVoice.shared
    private var queue: [String] = []
    private var clauseEnds: Set<String> = []   // queued chunks that end mid-sentence (a short breath, not a pause)
    private var rendering = false
    private var readyURL: URL?
    private var playing = false
    private let fx = VoiceFX.shared
    private var playingURL: URL?
    private var meterTimer: Timer?
    private var generation = 0

    var isActive: Bool {
        playing || rendering || readyURL != nil || !queue.isEmpty
    }

    override init() {
        super.init()
        neural.warmUp()
    }

    /// Plays a pre-rendered clip now (acknowledgements), only if nothing else is speaking.
    func playClip(_ url: URL) {
        guard !isActive else { return }
        if let why = Etiquette.speechBlock(unprompted: false) { Etiquette.denied("acknowledgement", why); return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wren-clip-\(UUID().uuidString).wav")
        guard (try? FileManager.default.copyItem(at: url, to: tmp)) != nil else { return }
        AudioCore.shared.voice(active: true)
        Ducker.shared.duck()
        readyURL = tmp
        readyText = ""
        pump()
    }

    /// `unprompted`: nobody asked for this (a briefing, "your agent is done"); Etiquette is stricter about it.
    func enqueue(_ text: String, unprompted: Bool = false) {
        if unprompted { self.unprompted = true }
        // The one gate for speech (Etiquette.swift): a call or a share that starts mid-answer stops the rest of it.
        if let why = Etiquette.speechBlock(unprompted: self.unprompted) {
            Etiquette.denied("speech", why)
            if isActive { stop() }
            return
        }
        Ducker.shared.duck()
        let spoken = SpeechText.prepare(text)
        guard !spoken.isEmpty else { return }
        AudioCore.shared.voice(active: true)   // echo cancelling settles while the sentence renders
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(",") { clauseEnds.insert(spoken) }
        queue.append(spoken)
        pump()
    }

    func duck() { fx.duck() }
    func unduck() { fx.unduck() }

    /// Set by an unprompted enqueue (or markUnprompted) until the queue drains or stops.
    private var unprompted = false
    /// What's about to be spoken wasn't asked for (the morning briefing goes through the normal answer path).
    func markUnprompted() { unprompted = true }

    /// A new answer starts: forget what the last one said.
    func resetTranscript() { spokenSoFar = []; currentText = ""; sentenceIndex = 0 }
    private var sentenceIndex = 0

    func stop() {
        let wasActive = isActive
        defer { if wasActive { onStopped?() } }
        generation += 1
        unprompted = false
        Ducker.shared.restore()
        queue.removeAll()
        clauseEnds.removeAll()
        rendering = false
        synth.stopSpeaking(at: .immediate)
        meterTimer?.invalidate()
        meterTimer = nil
        fx.stop()
        playing = false
        AudioCore.shared.voice(active: false)
        if let u = playingURL { try? FileManager.default.removeItem(at: u) }
        playingURL = nil
        if let u = readyURL { try? FileManager.default.removeItem(at: u) }
        readyURL = nil
    }

    // MARK: Pipeline

    private func pump() {
        if !playing, readyURL != nil, let why = Etiquette.speechBlock(unprompted: unprompted) {
            Etiquette.denied("speech", why)   // the situation changed between sentences
            stop()
            return
        }
        if !playing, let url = readyURL {
            readyURL = nil
            currentText = readyText
            if !readyText.isEmpty {
                spokenSoFar.append(readyText)
                Trace.mark("answer_audio")   // first chunk of the ANSWER (not an acknowledgement clip) starts playing
                // The Stage follows SENTENCES (Claude's beats), not chunks: an early first clause isn't a new beat.
                onSentence?(sentenceIndex)
                if let last = readyText.trimmingCharacters(in: .whitespaces).last, ".!?…".contains(last) { sentenceIndex += 1 }
            }
            play(url)
        }
        guard !rendering, readyURL == nil, !queue.isEmpty else { return }
        rendering = true
        let text = queue.removeFirst()
        let breath = clauseEnds.remove(text) != nil ? 0.06 : SpeechText.pause(after: text)
        let gen = generation
        let done: (URL?) -> Void = { [weak self] url in
            DispatchQueue.main.async {
                guard let self else { return }
                guard gen == self.generation else {
                    if let url { try? FileManager.default.removeItem(at: url) }
                    return
                }
                self.rendering = false
                if let url { self.readyURL = url; self.readyText = text } // render failed ⇒ skip sentence
                self.pump()
                if !self.isActive { self.unprompted = false; AudioCore.shared.voice(active: false); self.onIdle?() }
            }
        }
        if Config.voiceId.isEmpty || Config.voiceId.hasPrefix("kokoro:"), neural.isAvailable {
            neural.render(text, voice: NeuralVoice.voiceName, pause: breath) { [weak self] url in
                if let url { done(url); return }
                DispatchQueue.main.async { self?.renderSystem(text, pause: breath, completion: done) } // fall back
            }
        } else {
            renderSystem(text, pause: breath, completion: done)
        }
    }

    /// System voice: the chosen one, else the best-quality English voice installed.
    private func renderSystem(_ text: String, pause: TimeInterval, completion: @escaping (URL?) -> Void) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.systemVoice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
        utterance.postUtteranceDelay = pause
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wren-tts-\(UUID().uuidString).caf")
        var file: AVAudioFile?
        var wrote = false
        var finished = false
        synth.write(utterance) { buffer in
            guard !finished, let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength > 0 {
                if file == nil {
                    file = try? AVAudioFile(forWriting: url, settings: pcm.format.settings)
                }
                if file != nil {
                    try? file?.write(from: pcm)
                    wrote = true
                }
            } else {
                finished = true
                file = nil // zero-length buffer = render finished
                completion(wrote ? url : nil)
            }
        }
    }

    static var systemVoice: AVSpeechSynthesisVoice? {
        if !Config.voiceId.isEmpty, !Config.voiceId.hasPrefix("kokoro:"),
           let v = AVSpeechSynthesisVoice(identifier: Config.voiceId) { return v }
        let english = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix("en") && !$0.identifier.contains("eloquence")
                && !$0.identifier.contains("speech.synthesis.voice") // novelty voices
        }
        let pref = ["en-US", "en-GB", "en-IN", "en-AU"]
        return english.max { a, b in
            if a.quality.rawValue != b.quality.rawValue { return a.quality.rawValue < b.quality.rawValue }
            let ia = pref.firstIndex(of: a.language) ?? 9, ib = pref.firstIndex(of: b.language) ?? 9
            return ia > ib
        } ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    private func play(_ url: URL) {
        let wasPlaying = playing
        playingURL = url
        playing = true
        if !wasPlaying { onStart?() }
        let ok = fx.play(url, level: { [weak self] l in self?.onLevel?(l) }) { [weak self] in
            guard let self else { return }
            self.playing = false
            if let u = self.playingURL { try? FileManager.default.removeItem(at: u) }
            self.playingURL = nil
            self.pump()
            if !self.isActive { self.unprompted = false; self.fx.idle(); Ducker.shared.restore(); AudioCore.shared.voice(active: false); self.onIdle?() }
        }
        if !ok {
            playing = false
            try? FileManager.default.removeItem(at: url)
            playingURL = nil
            pump()
            if !isActive { unprompted = false; AudioCore.shared.voice(active: false); onIdle?() }
        }
    }
}

// MARK: - Voice FX (the "in the suit" sound)

/// Plays speech through a small chain: high-pass (clears boom), a presence lift around
/// 3 kHz (crisp, close), a touch of small-room reverb (space without echo). Metering comes
/// from the real output. The engine pauses as soon as speech stops, so it costs nothing idle.
final class VoiceFX: AudioCoreClient {
    static let shared = VoiceFX()
    /// The engine lives in AudioCore (shared with the mic, so echo cancellation knows what Wren says).
    private var engine: AVAudioEngine { AudioCore.shared.engine }
    private let node = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 4)
    private let comp = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private let reverb = AVAudioUnitReverb()
    private let converter = AVAudioMixerNode() // any voice format → standard stereo for the effects
    private var format: AVAudioFormat?
    private var chainReady = false
    private var generation = 0
    private var levelSink: ((CGFloat) -> Void)?
    private var pendingDone: (() -> Void)?
    private(set) var isPlaying = false
    private var duckTimer: Timer?

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "voiceFX") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "voiceFX") }
    }

    init() {
        let hp = eq.bands[0]
        hp.filterType = .highPass; hp.frequency = 110; hp.bypass = false
        let presence = eq.bands[1]
        presence.filterType = .parametric; presence.frequency = 3200; presence.bandwidth = 1.1; presence.gain = 3.5; presence.bypass = false
        let warmth = eq.bands[2]
        warmth.filterType = .lowShelf; warmth.frequency = 220; warmth.gain = -1.5; warmth.bypass = false
        let sibilance = eq.bands[3]                       // gentle de-ess: soften harsh "s"
        sibilance.filterType = .highShelf; sibilance.frequency = 7500; sibilance.gain = -2.5; sibilance.bypass = false
        presence.gain = 2.0                               // close, not bright
        reverb.loadFactoryPreset(.smallRoom)
        reverb.wetDryMix = 6
        // Light compression (about 2:1 feel) + make-up gain: even, intimate, consistent loudness.
        let au = comp.audioUnit
        AudioUnitSetParameter(au, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, -20, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 8, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.004, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.12, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_OverallGain, kAudioUnitScope_Global, 0, 4, 0)
        AudioCore.shared.register(self)
    }

    // AudioCoreClient: follow the engine across rebuilds (mic on/off, headphones in/out).
    func attach(to e: AVAudioEngine) {
        [node, converter, eq, comp, reverb].forEach { e.attach($0) }
        chainReady = false
        format = nil
    }

    func detach(from e: AVAudioEngine) {
        if format != nil { node.removeTap(onBus: 0) }
        generation += 1
        node.stop()
        [node, converter, eq, comp, reverb].forEach { if $0.engine === e { e.detach($0) } }
        chainReady = false
        format = nil
        if isPlaying { isPlaying = false; levelSink?(0) }
    }

    private func connect(_ f: AVAudioFormat) {
        if format != nil { node.removeTap(onBus: 0) }
        let wasRunning = engine.isRunning
        engine.stop()
        if !chainReady, let std = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) {
            engine.connect(converter, to: eq, format: std)
            engine.connect(eq, to: comp, format: std)
            engine.connect(comp, to: reverb, format: std)
            engine.connect(reverb, to: engine.mainMixerNode, format: std)
            chainReady = true
        }
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: converter, format: f)
        node.installTap(onBus: 0, bufferSize: 1024, format: f) { [weak self] buf, _ in
            guard let ch = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(buf.frameLength))
            let db = 20 * log10(max(rms, 1e-6))
            let level = CGFloat(max(0, min(1, (db + 45) / 45)))
            DispatchQueue.main.async { self?.levelSink?(level) }
        }
        format = f
        if wasRunning || AudioCore.shared.micOn { try? engine.start() }   // the mic shares this engine
    }

    /// Returns false if the file can't be played (caller skips the sentence).
    func play(_ url: URL, level: @escaping (CGFloat) -> Void, done: @escaping () -> Void) -> Bool {
        guard let file = try? AVAudioFile(forReading: url) else { return false }
        let f = file.processingFormat
        if format == nil || format! != f { connect(f) }
        let on = Self.enabled
        eq.bypass = !on; reverb.bypass = !on; comp.bypass = !on
        levelSink = level
        if !engine.isRunning {
            do { try engine.start() } catch { return false }
        }
        generation += 1
        let gen = generation
        isPlaying = true
        node.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.isPlaying = false
                done()
            }
        }
        node.play()
        return true
    }

    func stop() {
        generation += 1
        node.stop()
        isPlaying = false
        unduck(fast: true)
        levelSink?(0)
    }

    func idle() {
        levelSink?(0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.node.isPlaying, !AudioCore.shared.micOn else { return }  // never pause the mic
            self.engine.pause()
        }
    }

    // Ducking: you started talking over Wren — drop the voice at once, bring it back gently.

    func duck(to target: Float = 0.22) { ramp(to: target, over: 0.06) }
    func unduck(fast: Bool = false) { ramp(to: 1, over: fast ? 0 : 0.35) }
    var ducked: Bool { node.volume < 0.99 }

    private func ramp(to target: Float, over seconds: Double) {
        duckTimer?.invalidate()
        guard seconds > 0 else { node.volume = target; return }
        let start = node.volume, steps = max(1, Int(seconds / 0.015))
        var i = 0
        duckTimer = Timer.scheduledTimer(withTimeInterval: 0.015, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            i += 1
            self.node.volume = start + (target - start) * Float(i) / Float(steps)
            if i >= steps { t.invalidate() }
        }
    }
}

// MARK: - Earcons (synthesised, so they match the voice rather than the system)

enum Earcon: String {
    case listen, done, pop, error

    private var notes: [(Double, Double)] { // (frequency Hz, seconds)
        switch self {
        case .listen: return [(740, 0.07), (1110, 0.11)]
        case .done: return [(988, 0.07), (1319, 0.14)]
        case .pop: return [(880, 0.08)]
        case .error: return [(392, 0.1), (294, 0.16)]
        }
    }

    private var url: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Wren/earcons-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(rawValue + ".caf")
    }

    private func render() {
        let rate = 44100.0
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        let total = notes.reduce(0) { $0 + $1.1 } + 0.12
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(total * rate)),
              let ch = buf.floatChannelData?[0] else { return }
        var i = 0
        for (freq, dur) in notes {
            let n = Int(dur * rate)
            for k in 0..<n {
                let t = Double(k) / rate
                let attack = min(1, t / 0.006), release = exp(-t / (dur * 0.55))
                // sine + a quiet octave for a glassy, soft tone
                let v = sin(2 * .pi * freq * t) + 0.18 * sin(4 * .pi * freq * t)
                ch[i] = Float(0.16 * attack * release * v)
                i += 1
            }
        }
        while i < Int(buf.frameCapacity) { ch[i] = 0; i += 1 }
        buf.frameLength = buf.frameCapacity
        if let file = try? AVAudioFile(forWriting: url, settings: fmt.settings) { try? file.write(from: buf) }
    }

    func play() {
        if let why = Etiquette.chimeBlock() { Etiquette.denied("chime", why); return }
        if !FileManager.default.fileExists(atPath: url.path) { render() }
        NSSound(contentsOf: url, byReference: true)?.play()
    }
}

// MARK: - Neural voice (Kokoro, local)

/// Talks to the long-lived `wren-tts` worker over stdin/stdout, one JSON line each way.
/// Model loads once (~1 s) at launch; a sentence then renders in ~0.4–1.5 s on Apple silicon.
final class NeuralVoice {
    static let shared = NeuralVoice()
    static let voices: [(id: String, label: String)] = [
        ("wren", "Wren · British blend"), ("bm_george", "George · British"), ("af_heart", "Heart · warm, US"), ("af_bella", "Bella · bright, US"),
        ("af_nicole", "Nicole · soft, US"), ("am_michael", "Michael · calm, US"),
        ("am_fenrir", "Fenrir · deep, US"), ("bf_emma", "Emma · British"),
        ("bm_fable", "Fable · British"),
    ]
    static var voiceName: String {
        Config.voiceId.hasPrefix("kokoro:") ? String(Config.voiceId.dropFirst(7)) : "wren"
    }

    private let queue = DispatchQueue(label: "wren.neural")
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    private var failures = 0

    private init() {
        signal(SIGPIPE, SIG_IGN) // a crashed worker must not take the app down on write
    }

    private var scriptPath: String? {
        let p = NSString(string: "~/.local/bin/wren-tts").expandingTildeInPath
        let model = NSString(string: "~/.local/share/wren/kokoro/kokoro-v1.0.int8.onnx").expandingTildeInPath
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: p) && fm.fileExists(atPath: model) ? p : nil
    }

    var isAvailable: Bool { failures < 3 && scriptPath != nil }

    func warmUp() { queue.async { _ = self.ensureRunning() } }

    func render(_ text: String, voice: String, pause: TimeInterval, completion: @escaping (URL?) -> Void) {
        queue.async {
            guard self.ensureRunning() else { completion(nil); return }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("wren-neural-\(UUID().uuidString).wav")
            let req: [String: Any] = ["text": text, "out": url.path, "voice": voice,
                                      "speed": 1.0, "pause": pause]
            guard let data = try? JSONSerialization.data(withJSONObject: req) else { completion(nil); return }
            do {
                try self.input?.write(contentsOf: data + Data([0x0A]))
            } catch {
                self.restart(); completion(nil); return
            }
            if let reply = self.readLine(timeout: 20), reply.contains("\"ok\": true"),
               FileManager.default.fileExists(atPath: url.path) {
                self.failures = 0
                completion(url)
            } else {
                self.failures += 1
                try? FileManager.default.removeItem(at: url)
                self.restart()
                completion(nil)
            }
        }
    }

    // Worker lifecycle (all on `queue`) ---------------------------------------------

    private func ensureRunning() -> Bool {
        if let p = process, p.isRunning { return true }
        guard let path = scriptPath else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = []
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { failures += 1; return false }
        process = p
        input = inPipe.fileHandleForWriting
        output = outPipe.fileHandleForReading
        buffer = Data()
        guard let ready = readLine(timeout: 30), ready.contains("ready") else {
            failures += 1; restart(); return false
        }
        return true
    }

    private func restart() {
        process?.terminate()
        process = nil
        input = nil
        output = nil
    }

    /// Blocking line read with a deadline (the worker answers one line per request).
    private func readLine(timeout: TimeInterval) -> String? {
        guard let output else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        let fd = output.fileDescriptor
        while Date() < deadline {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.prefix(upTo: nl)
                buffer.removeSubrange(...nl)
                return String(decoding: line, as: UTF8.self)
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ms = Int32(max(1, deadline.timeIntervalSinceNow * 1000))
            guard poll(&pfd, 1, ms) > 0 else { return nil }
            let chunk = output.availableData
            if chunk.isEmpty { return nil } // worker exited
            buffer.append(chunk)
        }
        return nil
    }
}

// MARK: - Making text sound right out loud

enum SpeechText {
    /// Rewrites text for the ear: no markdown or links, ticket keys and symbols spoken naturally.
    /// ~/.wren/pronounce.txt: "word = how to say it", one per line (team names, jargon).
    static var pronunciations: [(String, String)] = {
        let path = NSString(string: "~/.wren/pronounce.txt").expandingTildeInPath
        if !FileManager.default.fileExists(atPath: path) {
            let starter = """
            # How Wren should say words: "word = spoken form". Case-insensitive, whole words.
            PRD = P R D
            PRDs = P R Ds
            Jira = Jeera
            OKR = O K R
            NFR = N F R
            KRA = K R A
            CXO = C X O
            ATS = A T S
            QBR = Q B R
            LOP = L O P
            POD = pod
            """
            try? starter.write(toFile: path, atomically: true, encoding: .utf8)
        }
        let txt = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return txt.split(separator: "\n").compactMap { line -> (String, String)? in
            let l = line.trimmingCharacters(in: .whitespaces)
            guard !l.hasPrefix("#"), let eq = l.firstIndex(of: "=") else { return nil }
            let k = l[..<eq].trimmingCharacters(in: .whitespaces), v = l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            return k.isEmpty || v.isEmpty ? nil : (k, v)
        }
    }()

    static func prepare(_ raw: String) -> String {
        var s = raw
        // Ticket keys: "ABC-412" → "A B C 412" (letters spelled, number read naturally).
        s = s.replacingOccurrences(of: #"\b([A-Z]{2,5})-(\d+)\b"#, with: "$1 $2", options: .regularExpression)
        if let re = try? NSRegularExpression(pattern: #"\b([A-Z]{2,4}) (\d+)\b"#) {
            let ns = s as NSString
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let letters = ns.substring(with: m.range(at: 1)).map(String.init).joined(separator: " ")
                s = (s as NSString).replacingCharacters(in: m.range(at: 1), with: letters)
            }
        }
        for (k, v) in pronunciations {
            s = s.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: k))\\b", with: v,
                                       options: [.regularExpression, .caseInsensitive])
        }
        let rules: [(String, String)] = [
            (#"\[([^\]]+)\]\([^)]+\)"#, "$1"),              // [label](url) → label
            (#"https?://\S+"#, "the link"),
            (#"`{1,3}([^`]*)`{1,3}"#, "$1"),
            (#"(\*\*|__|\*|_)(\S[^*_]*?)\1"#, "$2"),         // bold / italic
            (#"(?m)^\s*(#{1,6}|[-*•]|\d+[.)])\s+"#, ""),    // headings, bullets, numbered lists
            (#"\b([A-Z][A-Z0-9]{1,9})-(\d+)\b"#, "$1 $2"),   // XYZ-6445 → XYZ 6445
            (#"\be\.g\.,?"#, "for example,"),
            (#"\bi\.e\.,?"#, "that is,"),
            (#"\betc\."#, "and so on."),
            (#"\bvs\.?\b"#, "versus"),
            (#"\bw/o\b"#, "without"),
            (#"\bw/"#, "with "),
            (#"\s*&\s*"#, " and "),
            (#"\s*(→|->|=>)\s*"#, " to "),
            (#"~\s?(\d)"#, "about $1"),
            (#"\bETA\b"#, "E T A"),
            (#"\bPRs\b"#, "P Rs"),
            (#"\s+—\s+|\s+–\s+|—"#, ", "),                   // dashes → a breath
            (#"\s*\(([^)]{1,80})\)"#, ", $1,"),                 // asides → commas
            (#"\s?[\p{Extended_Pictographic}\x{FE0F}]"#, ""),   // emoji
            (#"\s*,\s*([,.!?])"#, "$1"),
            (#"[ \t]{2,}"#, " "),
        ]
        for (pattern, template) in rules {
            s = s.replacingOccurrences(of: pattern, with: template, options: [.regularExpression])
        }
        return s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
    }

    /// Silence after a chunk: a breath after a sentence, longer after a question or paragraph.
    static func pause(after text: String) -> TimeInterval {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return 0.2 }
        switch last {
        case "?": return 0.38
        case ":": return 0.3
        case ".", "!", "…": return text.count < 25 ? 0.22 : 0.3
        default: return 0.42 // no end mark ⇒ a line/paragraph break
        }
    }
}
