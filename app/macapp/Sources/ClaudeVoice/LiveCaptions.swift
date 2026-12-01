// LiveCaptions — your words in the notch while you're still speaking (Apple SpeechAnalyzer,
// on-device, macOS 26+).
//
// Whisper large-v3-turbo stays the transcript of record (it's better with Indian English, Hinglish
// and team names); these captions are what you see as you talk, and the fallback if Whisper fails.
// The same 16 kHz frames the ears get are streamed in; nothing leaves the Mac. Both transcripts
// are logged side by side so we can see whether the fast one is good enough to use directly.

import AVFoundation
import Foundation
import Speech

final class LiveCaptions {
    static let shared = LiveCaptions()

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "liveCaptions") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "liveCaptions") }
    }

    /// Partial text as it changes (main thread).
    var onText: ((String) -> Void)?
    /// Extra words to bias recognition toward (the wake spotter adds "Jarvis").
    var extraVocab: [String] = []
    /// The wake spotter runs even when on-screen captions are turned off.
    var ignoresSetting = false
    private(set) var ready = false
    private(set) var active = false
    private(set) var lastFinal = ""
    private var startedAt = Date()
    private let lock = NSLock()
    private var cont: Any?          // AsyncStream<AnalyzerInput>.Continuation (macOS 26)
    private var converter: AVAudioConverter?
    private var target: AVAudioFormat?
    private var locale: Locale?
    private var preparing = false
    private let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

    /// Find the locale and make sure the on-device model is installed (downloads once, in the background).
    func prepare() {
        guard Self.enabled || ignoresSetting, !ready, !preparing else { return }
        preparing = true
        if #available(macOS 26.0, *) {
            Task.detached { await self.setUp() }
        }
    }

    @available(macOS 26.0, *)
    private func setUp() async {
        defer { preparing = false }
        var loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-IN"))
        if loc == nil { loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-GB")) }
        if loc == nil { loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let loc else { jarvisLog("captions: no supported English locale"); return }
        let probe = SpeechTranscriber(locale: loc, preset: .progressiveTranscription)
        do {
            if let req = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                jarvisLog("captions: installing the on-device speech model (\(loc.identifier))")
                try await req.downloadAndInstall()
            }
        } catch {
            jarvisLog("captions: speech model unavailable (\(error.localizedDescription))")
            return
        }
        let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe])
        install(locale: loc, format: fmt)
        jarvisLog("captions: ready (\(loc.identifier), \(fmt.map { "\(Int($0.sampleRate)) Hz" } ?? "native"))")
    }

    private func install(locale loc: Locale, format fmt: AVAudioFormat?) {
        lock.lock(); defer { lock.unlock() }
        locale = loc
        target = fmt
        if let fmt, fmt != source { converter = AVAudioConverter(from: source, to: fmt) } else { converter = nil }
        ready = true
    }

    /// Which begin() a result belongs to: an older session finalizing late must not overwrite a newer one.
    private var generation = 0
    private func store(final text: String, generation g: Int) {
        lock.lock(); if g == generation { lastFinal = text }; lock.unlock()
    }

    /// A new utterance: start streaming.
    func begin() {
        guard Self.enabled || ignoresSetting else { return }
        guard ready, let locale else { prepare(); return }
        guard #available(macOS 26.0, *) else { return }
        cancel()
        let (stream, c) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(400))
        lock.lock(); cont = c; active = true; lastFinal = ""; startedAt = Date(); generation += 1; let gen = generation; lock.unlock()
        let vocab = extraVocab + Self.vocabulary()
        Task.detached { [weak self] in
            guard let self else { return }
            let t = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            let analyzer = SpeechAnalyzer(modules: [t])
            if !vocab.isEmpty {
                let ctx = AnalysisContext()
                ctx.contextualStrings[.general] = vocab
                try? await analyzer.setContext(ctx)
            }
            let reader = Task { () -> String in
                var finalized = ""
                do {
                    for try await r in t.results {
                        let s = String(r.text.characters)
                        let shown: String
                        if r.isFinal { finalized += s; shown = finalized } else { shown = finalized + s }
                        let line = shown.trimmingCharacters(in: .whitespaces)
                        DispatchQueue.main.async { self.onText?(line) }
                    }
                } catch { jarvisLog("captions: results ended (\(error.localizedDescription))") }
                return finalized.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            do {
                _ = try await analyzer.analyzeSequence(stream)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                jarvisLog("captions: analysis failed (\(error.localizedDescription))")
                await analyzer.cancelAndFinishNow()
            }
            let text = await reader.value
            self.store(final: text, generation: gen)
        }
    }

    /// 16 kHz mono samples from the ears (any thread).
    func feed(_ samples: [Int16]) {
        lock.lock()
        guard active, let anyCont = cont else { lock.unlock(); return }
        let conv = converter, target = self.target
        lock.unlock()
        guard #available(macOS 26.0, *), let cont = anyCont as? AsyncStream<AnalyzerInput>.Continuation, !samples.isEmpty,
              let buf = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in buf.int16ChannelData![0].update(from: src.baseAddress!, count: samples.count) }
        var out = buf
        if let conv, let target {
            let cap = AVAudioFrameCount(Double(samples.count) * target.sampleRate / 16000 + 16)
            guard let o = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
            var fed = false
            var err: NSError?
            conv.convert(to: o, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true; status.pointee = .haveData; return buf
            }
            guard err == nil, o.frameLength > 0 else { return }
            out = o
        }
        cont.yield(AnalyzerInput(buffer: out))
    }

    /// The utterance is over. Captions finalize in the background (`lastFinal`).
    func end() {
        lock.lock(); let c = cont; cont = nil; active = false; lock.unlock()
        if #available(macOS 26.0, *), let c = c as? AsyncStream<AnalyzerInput>.Continuation { c.finish() }
    }

    func cancel() { end() }

    /// Waits briefly for the final caption text (used only when Whisper fails, and for the comparison log).
    /// Read once: follow-up and attention utterances never start captions, so a kept text was the PREVIOUS
    /// utterance ("Turn the volume down." showed against 14 different Whisper results), and the Whisper-failed
    /// fallback would have run that old command again.
    func finalText(wait: TimeInterval) -> String {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            lock.lock()
            let t = lastFinal
            if !t.isEmpty || Date() >= deadline { lastFinal = ""; lock.unlock(); return t }
            lock.unlock()
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Names and jargon from ~/.jarvis/vocabulary.txt, so captions spell them right.
    static func vocabulary() -> [String] {
        let txt = (try? String(contentsOfFile: Vocabulary.file, encoding: .utf8)) ?? ""
        var out: [String] = []
        for line in txt.split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            for part in l.split(separator: ",") {
                let w = part.trimmingCharacters(in: .whitespaces)
                if !w.isEmpty && w.count < 40 { out.append(w) }
            }
            if out.count >= 100 { break }
        }
        return Array(out.prefix(100))
    }
}
