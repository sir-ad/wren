// Speaker — queued text-to-speech with real audio levels.
//
// Sentences are enqueued as they stream in from Claude; each is rendered
// offline (AVSpeechSynthesizer.write — no amplitude when speaking live),
// then played with AVAudioPlayer metering so the HUD rides the actual
// waveform. The next sentence renders while the current one plays, so
// speech is continuous. All methods are main-thread.

import AVFoundation

final class Speaker: NSObject, AVAudioPlayerDelegate {
    var onLevel: ((CGFloat) -> Void)?
    var onIdle: (() -> Void)?   // queue fully drained

    private let synth = AVSpeechSynthesizer()
    private var queue: [String] = []
    private var rendering = false
    private var readyURL: URL?
    private var player: AVAudioPlayer?
    private var playingURL: URL?
    private var meterTimer: Timer?
    private var generation = 0

    var isActive: Bool {
        player != nil || rendering || readyURL != nil || !queue.isEmpty
    }

    func enqueue(_ text: String) {
        queue.append(text)
        pump()
    }

    func stop() {
        generation += 1
        queue.removeAll()
        rendering = false
        synth.stopSpeaking(at: .immediate)
        meterTimer?.invalidate()
        meterTimer = nil
        player?.stop()
        player = nil
        if let u = playingURL { try? FileManager.default.removeItem(at: u) }
        playingURL = nil
        if let u = readyURL { try? FileManager.default.removeItem(at: u) }
        readyURL = nil
    }

    // MARK: Pipeline

    private func pump() {
        if player == nil, let url = readyURL {
            readyURL = nil
            play(url)
        }
        guard !rendering, readyURL == nil, !queue.isEmpty else { return }
        rendering = true
        let text = queue.removeFirst()
        let gen = generation
        render(text) { [weak self] url in
            DispatchQueue.main.async {
                guard let self else { return }
                guard gen == self.generation else {
                    if let url { try? FileManager.default.removeItem(at: url) }
                    return
                }
                self.rendering = false
                if let url { self.readyURL = url } // render failed ⇒ skip sentence
                self.pump()
                if !self.isActive { self.onIdle?() }
            }
        }
    }

    private func render(_ text: String, completion: @escaping (URL?) -> Void) {
        let utterance = AVSpeechUtterance(string: text)
        if !Config.voiceId.isEmpty,
           let voice = AVSpeechSynthesisVoice(identifier: Config.voiceId) {
            utterance.voice = voice
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("claudevoice-tts-\(UUID().uuidString).caf")
        var file: AVAudioFile?
        var wrote = false
        synth.write(utterance) { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength > 0 {
                if file == nil {
                    file = try? AVAudioFile(forWriting: url, settings: pcm.format.settings)
                }
                if file != nil {
                    try? file?.write(from: pcm)
                    wrote = true
                }
            } else {
                file = nil // zero-length buffer = render finished
                completion(wrote ? url : nil)
            }
        }
    }

    private func play(_ url: URL) {
        guard let p = try? AVAudioPlayer(contentsOf: url) else {
            try? FileManager.default.removeItem(at: url)
            pump()
            if !isActive { onIdle?() }
            return
        }
        playingURL = url
        p.isMeteringEnabled = true
        p.delegate = self
        player = p
        p.play()
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self, let p = self.player, p.isPlaying else { return }
            p.updateMeters()
            let db = p.averagePower(forChannel: 0) // speech ≈ -45…0 dB
            self.onLevel?(CGFloat(max(0, min(1, (db + 45) / 45))))
        }
        RunLoop.main.add(t, forMode: .common)
        meterTimer = t
    }

    // MARK: AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        meterTimer?.invalidate()
        meterTimer = nil
        self.player = nil
        if let u = playingURL { try? FileManager.default.removeItem(at: u) }
        playingURL = nil
        pump()
        if !isActive { onIdle?() }
    }
}
