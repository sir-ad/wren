// TurnSTT: Parakeet first for spoken turns, Whisper when Parakeet isn't sure.
//
// Why: speech-to-text was the biggest piece of a turn before Claude. Measured on the Jarvis log (Nov 19 – Dec 1,
// 55 voice turns): p50 1.4 s, p90 4.6 s on the resident whisper.cpp large-v3-turbo server with language
// auto-detect. Parakeet, already loaded for dictation, takes about 60 ms for a phrase (DictationEngine.swift).
//
// Parakeet has no Hindi and takes no vocabulary prompt, so its text is used only when it is sure of it:
//   - no word under `dictation.shakyBelow` (the same bar dictation uses for its Whisper second opinion),
//   - mean token confidence at least `turn.parakeetMin` (default 0.85),
//   - Latin script only,
//   - the vocabulary booster changed nothing (it once turned "Priya" into "PRD" at 0.98: names go to Whisper, which gets
//     the vocabulary as a prompt),
//   - and the previous Whisper turn wasn't Hindi (a Hindi conversation stays on Whisper).
// Anything else goes to Whisper exactly as before; the miss costs about 60–150 ms.
//
// Setting: turn.fastSTT (on/off). Each turn logs which engine answered, so the choice can be checked in wren.log.

import Foundation

enum TurnSTT {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "turn.fastSTT") as? Bool ?? true }

    static var minConfidence: Float {
        let d = UserDefaults.standard
        return d.object(forKey: "turn.parakeetMin") != nil ? Float(d.double(forKey: "turn.parakeetMin")) : 0.85
    }

    /// Begin loading Parakeet if it isn't up yet. Cheap to call on every key-down.
    static func warmUp() {
        if enabled, DictationEngine.preferred == .parakeet { ParakeetEngine.shared.warmUp() }
    }

    /// Parakeet's text for a turn's recording, or nil (the caller uses Whisper). Blocking; call off the main thread.
    static func fast(_ wav: URL) -> String? {
        guard enabled, DictationEngine.preferred == .parakeet, ParakeetEngine.shared.ready else { return nil }
        if WhisperServer.vernacular, WhisperServer.shared.lastLanguage == "hi" {
            wrenLog("stt: whisper (last turn was Hindi)"); return nil
        }
        guard let samples = pcm16(wav), let v = judge(samples) else { return nil }
        wrenLog(String(format: "stt: %@ · parakeet %d ms · conf %.2f · %d shaky · %d boosted",
                       v.ok ? "parakeet" : "whisper (parakeet unsure)", v.ms, v.confidence, v.shaky, v.boosted.count))
        return v.ok ? v.text : nil
    }

    struct Verdict { var text: String; var ok: Bool; var confidence: Float; var shaky: Int; var boosted: [String]; var ms: Int }

    /// Parakeet's reading of a turn and whether it is sure enough to skip Whisper. nil: too short, or Parakeet failed.
    static func judge(_ samples: [Int16]) -> Verdict? {
        guard samples.count >= 16_000 / 4, let h = ParakeetEngine.shared.transcribe(samples) else { return nil }   // under 0.25 s: Whisper judges
        let text = h.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let conf = h.confidence ?? 0
        let latin = !text.unicodeScalars.contains { $0.value > 0x024F && !(0x2000...0x206F).contains($0.value) }
        let ok = !text.isEmpty && latin && h.shaky.isEmpty && h.applied.isEmpty && conf >= minConfidence
        return Verdict(text: text, ok: ok, confidence: conf, shaky: h.shaky.count, boosted: h.applied, ms: h.asrMs + h.boostMs)
    }

    /// `Wren --turn-stt-check a.wav b.wav …`: prints Parakeet's text, its confidence and the verdict for each clip,
    /// next to Whisper's (auto-detect, as a turn uses it). For tuning `turn.parakeetMin`. Exits when done.
    static func check(_ paths: [String]) -> Never {
        ParakeetEngine.shared.warmUp(); DictationBoost.shared.warmUp()
        let w0 = Date()
        while !ParakeetEngine.shared.ready, Date().timeIntervalSince(w0) < 240 { Thread.sleep(forTimeInterval: 0.25) }
        let whisperUp = WhisperServer.shared.ensureRunning(wait: 30)
        print("parakeet \(ParakeetEngine.shared.ready ? "ready" : "not ready") · whisper \(whisperUp ? "up" : "down") · min confidence \(minConfidence)")
        for path in paths {
            let url = URL(fileURLWithPath: path)
            guard let s = pcm16(url) else { print("\(url.lastPathComponent): not a 16 kHz mono 16-bit WAV"); continue }
            let v = judge(s)
            let t0 = Date()
            let w = whisperUp ? (WhisperServer.shared.transcribe(samples: s, prompt: Vocabulary.whisperPrompt()) ?? "") : ""
            let wms = Int(Date().timeIntervalSince(t0) * 1000)
            print(String(format: "%@ · %@ · conf %.2f · %d shaky · %d boosted · %d ms\n  parakeet: %@\n  whisper:  %@ (%d ms)",
                         url.lastPathComponent, v.map { $0.ok ? "PARAKEET" : "whisper" } ?? "whisper (no parakeet)",
                         v?.confidence ?? 0, v?.shaky ?? 0, v?.boosted.count ?? 0, v?.ms ?? 0, v?.text ?? "", w, wms))
        }
        exit(0)
    }

    /// The 16-bit mono samples of a WAV file (any header layout: AVAudioRecorder can add chunks before `data`).
    static func pcm16(_ url: URL) -> [Int16]? {
        guard let d = try? Data(contentsOf: url), d.count > 12,
              d.prefix(4) == Data("RIFF".utf8), d.subdata(in: 8..<12) == Data("WAVE".utf8) else { return nil }
        func u32(_ at: Int) -> Int { d.subdata(in: at..<at + 4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) } }
        func u16(_ at: Int) -> Int { d.subdata(in: at..<at + 2).withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(as: UInt16.self))) } }
        var i = 12
        var mono16k = false
        while i + 8 <= d.count {
            let id = String(decoding: d.subdata(in: i..<i + 4), as: UTF8.self), size = u32(i + 4), body = i + 8
            if id == "fmt ", body + 16 <= d.count {
                // PCM, 1 channel, 16 kHz, 16-bit: the only layout Parakeet's input path here expects.
                mono16k = u16(body) == 1 && u16(body + 2) == 1 && u32(body + 4) == 16_000 && u16(body + 14) == 16
            } else if id == "data" {
                guard mono16k else { return nil }
                let end = min(d.count, body + size) & ~1
                guard end > body else { return nil }
                return d.subdata(in: body..<end).withUnsafeBytes { raw in
                    raw.bindMemory(to: Int16.self).map { Int16(littleEndian: $0) }
                }
            }
            i = body + size + (size & 1)
        }
        return nil
    }
}
