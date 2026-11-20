// Listener — hands-free Jarvis: "Hey Jarvis", follow-ups without a key, and
// interrupting it by name. Talks to the `jarvis-listen` worker (openWakeWord +
// Silero VAD) over stdin/stdout. The worker releases the microphone whenever it's
// paused: in calls, during screen shares, while dictating, or when switched off.

import AVFoundation
import Foundation

final class Listener {
    enum Event { case wake, level(CGFloat), utterance(URL), nothing, error(String) }

    var onEvent: (Event) -> Void = { _ in }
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
        let p = NSString(string: "~/.local/bin/jarvis-listen").expandingTildeInPath
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    func start() {
        guard Self.enabled, process == nil, let path else { return }
        stopping = false
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["--pipe"]     // the app owns the mic; the worker only listens to frames
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        p.qualityOfService = .utility
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in self?.read(h.availableData) }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.process = nil
                // Crashed or killed: come back (with backoff), unless we stopped it on purpose.
                guard !self.stopping, Self.enabled, self.restarts < 5 else { return }
                self.restarts += 1
                let wasPaused = self.paused
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(self.restarts * 3)) {
                    self.start()
                    if wasPaused { self.paused = false; self.setPaused(true) }
                }
            }
        }
        do { try p.run() } catch { jarvisLog("listener: couldn't start (\(error.localizedDescription))"); return }
        process = p
        input = inPipe.fileHandleForWriting
        paused = false
        startMic()
        jarvisLog("listener: listening for \"Hey Jarvis\"")
    }

    // Microphone (in-app, so it uses ClaudeVoice's own permission) ------------------

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var pending = [Int16]()
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private let writeQueue = DispatchQueue(label: "jarvis.listener.write")

    private func startMic() {
        guard !engine.isRunning else { return }
        let input = engine.inputNode
        let hw = input.outputFormat(forBus: 0)
        guard hw.sampleRate > 0 else { jarvisLog("listener: no input device"); return }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: hw) { [weak self] buf, _ in self?.convert(buf) }
        do { try engine.start(); jarvisLog("listener: mic started (\(hw.sampleRate) Hz, \(hw.channelCount) ch)") }
        catch { jarvisLog("listener: mic failed (\(error.localizedDescription))") }
    }

    private func stopMic() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        pending.removeAll()
    }

    private var sentFrames = 0
    private var loggedFirst = false

    private var phase: Double = 0          // resampler position carried across buffers
    private var lastSample: Float = 0

    /// Mic buffer (any rate, float) → 16 kHz int16. Box-averages each output step (a cheap
    /// anti-alias filter) and carries the fractional position across buffers, so the output
    /// rate is exact. (AVAudioConverter with a one-shot input block held back ~3/4 of it.)
    private func convert(_ buf: AVAudioPCMBuffer) {
        if !loggedFirst { loggedFirst = true; jarvisLog("listener: mic audio flowing (\(buf.format.sampleRate) Hz)") }
        guard let src = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
        let n = Int(buf.frameLength)
        let step = buf.format.sampleRate / 16000.0       // 3.0 at 48 kHz
        var samples: [Int16] = []
        samples.reserveCapacity(Int(Double(n) / step) + 2)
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
        writeQueue.async {
            self.pending += samples
            while self.pending.count >= 1280 {
                let frame = Array(self.pending.prefix(1280))
                self.pending.removeFirst(1280)
                var msg = Data([0x41]) // "A"
                frame.withUnsafeBufferPointer { msg.append(Data(buffer: $0)) }
                do { try self.input?.write(contentsOf: msg) } catch {
                    if self.sentFrames % 100 == 0 { jarvisLog("listener: write failed (\(error.localizedDescription))") }
                }
                self.sentFrames += 1
                if self.sentFrames == 50 { jarvisLog("listener: 50 frames sent to the worker") }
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
        jarvisLog("listener: \(p ? "paused" : "resumed")")
        paused = p
        if p { stopMic() } else { startMic() }   // paused = the mic is really released
        send(p ? "pause" : "resume")
    }

    /// Open the follow-up window (speech counts without the wake word for ~8 s).
    func follow() { if !paused { send("follow") } }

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
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let kind = parts.first else { continue }
            let arg = parts.count > 1 ? parts[1] : ""
            let ev: Event?
            switch kind {
            case "wake": ev = .wake
            case "level": ev = .level(CGFloat(Double(arg) ?? 0))
            case "utterance": ev = .utterance(URL(fileURLWithPath: arg))
            case "nothing": ev = .nothing
            case "error": ev = .error(arg)
            default: ev = nil
            }
            if let ev { DispatchQueue.main.async { self.onEvent(ev) } }
        }
    }
}
