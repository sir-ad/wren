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
        if preferred == .parakeet { ParakeetEngine.shared.warmUp() }
        WhisperServer.shared.warmUp()      // the fallback, and the tail if Parakeet isn't ready
    }

    /// Blocking. `prompt` only reaches Whisper (Parakeet has no text prompt; the dictionary pass covers names).
    static func transcribe(samples: [Int16], prompt: String) -> (text: String?, engine: Kind) {
        if active == .parakeet, let t = ParakeetEngine.shared.transcribe(samples) { return (t, .parakeet) }
        return (WhisperServer.shared.transcribe(samples: samples, prompt: prompt, english: true), .whisper)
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
    func transcribe(_ samples: [Int16]) -> String? {
        lock.lock(); let m = manager; lock.unlock()
        guard let m, !samples.isEmpty else { return nil }
        let floats = samples.map { Float($0) / 32768 }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                var state = TdtDecoderState.make(decoderLayers: await m.decoderLayerCount)
                box.text = try await m.transcribe(floats, decoderState: &state).text
            } catch { jarvisLog("dictation: Parakeet failed (\(error))") }
            sem.signal()
        }
        guard sem.wait(timeout: .now() + 8) == .success else { jarvisLog("dictation: Parakeet timed out"); return nil }
        guard let t = box.text else { return nil }
        return t.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private final class Box: @unchecked Sendable { var text: String? }
}
