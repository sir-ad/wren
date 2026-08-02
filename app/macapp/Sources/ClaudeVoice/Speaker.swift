// Speaker — text-to-speech with real audio levels.
//
// AVSpeechSynthesizer.speak() exposes no amplitude, so the HUD couldn't truly
// react to the voice. Instead we render the utterance offline to a file
// (write(_:toBufferCallback:) — much faster than realtime), then play it with
// AVAudioPlayer metering enabled and stream normalized levels to `onLevel`
// at 30fps. Falls back to plain speak() if rendering fails.

import AVFoundation

final class Speaker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    var onLevel: ((CGFloat) -> Void)?
    var onFinish: (() -> Void)?

    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var meterTimer: Timer?
    private var fileURL: URL?
    // The synth delegate also fires for write()-rendering; only the direct
    // speak() fallback path may treat those callbacks as real speech events.
    private var usingFallback = false

    override init() {
        super.init()
        synth.delegate = self
    }

    var isSpeaking: Bool {
        player?.isPlaying == true || synth.isSpeaking
    }

    func speak(_ text: String) {
        stop(notify: false)
        let utterance = AVSpeechUtterance(string: text)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("claudevoice-tts-\(UUID().uuidString).caf")
        var file: AVAudioFile?
        synth.write(utterance) { [weak self] buffer in
            guard let self else { return }
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength > 0 {
                if file == nil {
                    file = try? AVAudioFile(forWriting: url, settings: pcm.format.settings)
                }
                try? file?.write(from: pcm)
                return
            }
            // Zero-length buffer = rendering finished.
            let rendered = file != nil
            file = nil
            DispatchQueue.main.async {
                if rendered {
                    self.play(url)
                } else {
                    // Rendering produced nothing — speak directly (no levels).
                    self.usingFallback = true
                    self.synth.speak(AVSpeechUtterance(string: text))
                }
            }
        }
    }

    func stop() { stop(notify: true) }

    private func stop(notify: Bool) {
        usingFallback = false // silence delegate callbacks from the cancel below
        synth.stopSpeaking(at: .immediate)
        meterTimer?.invalidate()
        meterTimer = nil
        if let p = player {
            p.stop()
            player = nil
            cleanupFile()
            if notify { onFinish?() }
        }
    }

    private func play(_ url: URL) {
        fileURL = url
        guard let p = try? AVAudioPlayer(contentsOf: url) else {
            cleanupFile()
            onFinish?()
            return
        }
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

    private func cleanupFile() {
        if let u = fileURL {
            try? FileManager.default.removeItem(at: u)
            fileURL = nil
        }
    }

    // MARK: AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        meterTimer?.invalidate()
        meterTimer = nil
        self.player = nil
        cleanupFile()
        onFinish?()
    }

    // MARK: AVSpeechSynthesizerDelegate (fallback path only)

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard usingFallback else { return } // write()-render completion, not speech
        usingFallback = false
        onFinish?()
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard usingFallback else { return }
        usingFallback = false
        onFinish?()
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer,
                           willSpeakRangeOfSpeechString characterRange: NSRange,
                           utterance: AVSpeechUtterance) {
        guard usingFallback else { return }
        onLevel?(0.8) // crude per-word bump when metering isn't available
    }
}
