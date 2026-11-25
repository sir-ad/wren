// DictationEngine: which speech recogniser turns a finished phrase into text, and how fast.
//
// parakeet (default): NVIDIA Parakeet TDT v3 on the Neural Engine via FluidAudio (Apache-2.0; model CC-BY-4.0,
//   downloaded once from huggingface.co/FluidInference). Measured on this M2: about 60 ms for a 4–8 s phrase,
//   against 0.8–1.6 s for the resident whisper.cpp server. Punctuated, English and 24 other languages.
// whisper: the resident whisper.cpp large-v3-turbo server (WhisperServer.swift). The fallback while Parakeet is
//   loading (the very first load compiles the model for the Neural Engine, about 80 s; later loads take 0.5 s),
//   if it can't be downloaded, or when the setting says so.
//
// Setting: dictation.engine = parakeet | whisper.

import Foundation
import FluidAudio

enum DictationEngine {
    enum Kind: String { case parakeet, whisper }

    static var preferred: Kind {
        Kind(rawValue: UserDefaults.standard.string(forKey: "dictation.engine") ?? "") ?? .parakeet
    }

    /// The engine a phrase will use right now (Parakeet only once it has loaded).
    static var active: Kind {
        if preferred == .parakeet, ParakeetEngine.shared.ready { return .parakeet }
        return .whisper
    }

    /// Begin loading what the next dictation needs. Cheap to call on every key-down.
    static func warmUp() {
        if preferred == .parakeet { ParakeetEngine.shared.warmUp(); DictationBoost.shared.warmUp() }
        WhisperServer.shared.warmUp()      // the fallback, and the tail if Parakeet isn't ready
    }

    /// Blocking. `prompt` only reaches Whisper (Parakeet has no text prompt; the booster and dictionary pass cover names).
    static func transcribe(samples: [Int16], prompt: String) -> (text: String?, engine: Kind) {
        let h = hear(samples: samples, prompt: prompt)
        return (h?.text, h?.engine ?? .whisper)
    }

    /// Like `transcribe`, with what the hybrid fallback and the logs need (confidence, what the booster did, timings).
    static func hear(samples: [Int16], prompt: String) -> Heard? {
        if active == .parakeet, let h = ParakeetEngine.shared.transcribe(samples) { return h }
        guard let t = WhisperServer.shared.transcribe(samples: samples, prompt: prompt, english: true) else { return nil }
        return Heard(text: t, engine: .whisper)
    }

    struct Heard {
        var text: String
        var engine: Kind
        var confidence: Float?           // Parakeet only: mean token confidence of the phrase
        var shaky: [String] = []         // Parakeet only: words it was unsure of
        var applied: [String] = []       // terms the booster put in
        var asrMs = 0, boostMs = 0
    }
}

final class ParakeetEngine: @unchecked Sendable {
    static let shared = ParakeetEngine()
    private let lock = NSLock()
    private var manager: AsrManager?
    private var loading = false
    private var failedAt: Date?
    var ready: Bool { lock.lock(); defer { lock.unlock() }; return manager != nil }

    func warmUp() {
        lock.lock()
        if manager != nil || loading || (failedAt.map { Date().timeIntervalSince($0) < 300 } ?? false) { lock.unlock(); return }
        loading = true
        lock.unlock()
        Task.detached(priority: .utility) { [self] in
            let t0 = Date()
            do {
                let models = try await AsrModels.downloadAndLoad(version: .v3)
                let m = AsrManager(config: .default)
                try await m.loadModels(models)
                finish(manager: m, error: nil)
                jarvisLog(String(format: "dictation: Parakeet v3 ready in %.1f s", Date().timeIntervalSince(t0)))
            } catch {
                finish(manager: nil, error: error)
                jarvisLog("dictation: Parakeet unavailable (\(error)); whisper stays the engine")
            }
        }
    }

    private func finish(manager m: AsrManager?, error: Error?) {
        lock.lock(); defer { lock.unlock() }
        loading = false
        if let m { manager = m } else { failedAt = Date() }
    }

    /// Blocking (call it off the main thread). nil = not loaded or failed.
    func transcribe(_ samples: [Int16]) -> DictationEngine.Heard? {
        lock.lock(); let m = manager; lock.unlock()
        guard let m, !samples.isEmpty else { return nil }
        let floats = samples.map { Float($0) / 32768 }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                let t0 = Date()
                var state = TdtDecoderState.make(decoderLayers: await m.decoderLayerCount)
                let r = try await m.transcribe(floats, decoderState: &state)
                var h = DictationEngine.Heard(text: r.text, engine: .parakeet, confidence: r.confidence)
                h.asrMs = Int(Date().timeIntervalSince(t0) * 1000)
                h.shaky = Self.shakyWords(r.tokenTimings ?? [])
                if DictationBoost.enabled, let b = await DictationBoost.shared.rescore(text: r.text, timings: r.tokenTimings ?? [], samples: floats) {
                    h.text = b.text; h.applied = b.applied
                }
                h.boostMs = Int(Date().timeIntervalSince(t0) * 1000) - h.asrMs
                box.heard = h
            } catch { jarvisLog("dictation: Parakeet failed (\(error))") }
            sem.signal()
        }
        guard sem.wait(timeout: .now() + 8) == .success else { jarvisLog("dictation: Parakeet timed out"); return nil }
        guard var h = box.heard else { return nil }
        h.text = h.text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return h
    }

    /// Words whose token confidences (mean) fall under `dictation.shakyBelow` (default 0.55): where Parakeet was guessing.
    static func shakyWords(_ timings: [TokenTiming]) -> [String] {
        let bar = Float(UserDefaults.standard.object(forKey: "dictation.shakyBelow") != nil ? UserDefaults.standard.double(forKey: "dictation.shakyBelow") : 0.55)
        var words: [(String, [Float])] = []
        for t in timings {
            let starts = t.token.hasPrefix("▁") || t.token.hasPrefix(" ") || words.isEmpty
            let piece = t.token.replacingOccurrences(of: "▁", with: "").trimmingCharacters(in: .whitespaces)
            if starts { words.append((piece, [t.confidence])) } else { words[words.count - 1].0 += piece; words[words.count - 1].1.append(t.confidence) }
        }
        return words.compactMap { w, c in
            guard w.contains(where: \.isLetter), !c.isEmpty else { return nil }
            return c.reduce(0, +) / Float(c.count) < bar ? w : nil
        }
    }

    private final class Box: @unchecked Sendable { var heard: DictationEngine.Heard? }
}
