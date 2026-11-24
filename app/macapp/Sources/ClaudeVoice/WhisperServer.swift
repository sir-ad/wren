// WhisperServer — accurate speech-to-text that stays loaded.
// whisper.cpp's `whisper-server` with large-v3-turbo (quantized): much better with accents,
// names and noise than the small "base" model, and because the model stays in memory a short
// dictation transcribes in about a second. Loaded at launch and unlock and kept through the
// working day (the first question after a break used to pay a reload); unloads after 4 idle hours. If it isn't available, the app falls back to whisper-cli + base.

import Foundation

final class WhisperServer {
    static let shared = WhisperServer()
    private let port = 8792
    private var process: Process?
    private var idle: Timer?
    private var stopping = false
    private let lock = NSLock()

    var model: String? {
        let p = Config.modelsDir + "/ggml-large-v3-turbo-q5_0.bin"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }
    var binary: String? {
        ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    var isAvailable: Bool { model != nil && binary != nil }

    private init() {
        _ = runProcess("/usr/bin/pkill", ["-f", "whisper-server.*--port \(port)"], timeout: 5) // leftovers from a crash
    }

    func warmUp() { DispatchQueue.global(qos: .userInitiated).async { _ = self.ensureRunning(wait: 0) } }

    private func healthy() -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!); req.timeoutInterval = 0.4
        let sem = DispatchSemaphore(value: 0); var ok = false
        URLSession.shared.dataTask(with: req) { _, r, _ in ok = (r as? HTTPURLResponse) != nil; sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 0.8)
        return ok
    }

    @discardableResult
    func ensureRunning(wait: TimeInterval) -> Bool {
        // A server already answering on the port (another Jarvis instance, or one we lost track of) is used
        // as it is. Spawning a second one fails on the busy port and, on a log of a dev day, looped: 116
        // "loading" lines in a day, one every 10–30 s, with no speech involved.
        let alreadyUp = process?.isRunning != true && healthy()
        lock.lock()
        if !alreadyUp, process?.isRunning != true, let bin = binary, let model {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["-m", model, "--host", "127.0.0.1", "--port", String(port), "-l", "en", "-t", "4", "-sns"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            p.terminationHandler = { [weak self] done in
                // Say why it stopped, so a reload loop can be diagnosed from the log (it was silent).
                guard self?.stopping != true else { return }
                let how = done.terminationReason == .uncaughtSignal ? "signal \(done.terminationStatus)" : "exit \(done.terminationStatus)"
                jarvisLog("whisper: server stopped on its own (\(how))")
            }
            stopping = false
            if (try? p.run()) != nil { process = p; Energy.loaded("whisper"); jarvisLog("whisper: loading large-v3-turbo") }
        }
        lock.unlock()
        touch()
        let deadline = Date().addingTimeInterval(wait)
        repeat {
            if healthy() { return true }
            if wait > 0 { Thread.sleep(forTimeInterval: 0.2) }
        } while Date() < deadline
        return false
    }

    private func touch() {
        DispatchQueue.main.async {
            self.idle?.invalidate()
            self.idle = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: false) { [weak self] _ in self?.stop() }
        }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopping = true
        process?.terminate(); process = nil
    }

    /// Speak Hindi or Hinglish as well as English: auto-detect, limited to English/Hindi. Measured: forcing
    /// English turned "मुझे आज की खबरें बताओ" (tell me today's news) into "Please tell me today's story";
    /// auto-detect kept it, and left English and Indian-English speech exactly as before.
    static var vernacular: Bool {
        get { UserDefaults.standard.object(forKey: "vernacular") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "vernacular") }
    }
    private(set) var lastLanguage = "en"

    /// Blocking. nil = not available or failed (caller falls back).
    /// `english`: skip language detection (dictation: ~0.7 s faster; Hinglish with English words still comes out
    /// in Latin script, but pure Hindi doesn't, so voice commands keep auto-detect).
    func transcribe(_ wav: URL, prompt: String, english: Bool = false) -> String? {
        guard let data = try? Data(contentsOf: wav) else { return nil }
        return transcribe(data: data, prompt: prompt, english: english)
    }

    func transcribe(samples: [Int16], prompt: String, english: Bool = false) -> String? {
        transcribe(data: Self.wav(samples), prompt: prompt, english: english)
    }

    /// Speed: Whisper always encodes a 30 s window; clips under ~14 s are encoded as a 15 s window instead
    /// (`audio_ctx` 750). Measured on this M2: 3.0 s → 0.8 s for a 7 s clip, same text. Shorter windows than
    /// that started inventing words, so it's 750 or the full window.
    /// With the short window the end-of-speech timestamp is unreliable, and whisper.cpp seeks back to it and
    /// decodes the same audio again: whole sentences came out twice (6 of 39 test clips). `no_timestamps`
    /// decodes the window once: 0 of 39, same speed, same words.
    private func transcribe(data: Data, prompt: String, english: Bool) -> String? {
        guard isAvailable, ensureRunning(wait: 6) else { return nil }
        touch()
        func clean(_ s: String) -> String { s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ") }
        let seconds = Double(max(0, data.count - 44)) / 32000
        let ctx = seconds <= 14 ? "750" : "0"
        let once = ctx == "750" ? "true" : ""      // empty fields aren't sent
        if Self.vernacular && !english {
            if let d = post(data, ["response_format": "json", "temperature": "0.0", "prompt": prompt, "language": "auto", "audio_ctx": ctx,
                                   "no_timestamps": once]),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                let text = clean(j["text"] as? String ?? "")
                // English or Hindi only: anything in another script is a mis-detection, and English it is.
                let devanagari = text.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
                let foreign = text.unicodeScalars.contains { $0.value > 0x024F && !(0x0900...0x097F).contains($0.value) && !(0x2000...0x206F).contains($0.value) }
                if !foreign {
                    lastLanguage = devanagari ? "hi" : "en"
                    return text
                }
            }
        }
        lastLanguage = "en"
        guard let d = post(data, ["response_format": "text", "temperature": "0.0", "prompt": prompt, "language": "en", "audio_ctx": ctx,
                                 "no_timestamps": once]) else { return nil }
        return clean(String(decoding: d, as: UTF8.self))
    }

    /// 16 kHz mono int16 → WAV bytes.
    static func wav(_ s: [Int16]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let bytes = UInt32(s.count * 2)
        d.append(Data("RIFF".utf8)); u32(36 + bytes); d.append(Data("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(bytes)
        s.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
        return d
    }

    /// Meetings are Hinglish: forcing English makes Whisper paraphrase Hindi into fluent nonsense.
    /// Auto-detect (English or Hindi, Hindi keeps English terms in Latin script); any other language
    /// detected is a mis-detection, so retry as Hindi. Low-confidence and no-speech segments are dropped.
    func transcribeMeeting(_ wav: URL) -> String? {
        guard isAvailable, ensureRunning(wait: 6), let data = try? Data(contentsOf: wav) else { return nil }
        touch()
        func run(_ lang: String) -> (lang: String, text: String)? {
            guard let d = post(data, ["response_format": "verbose_json", "temperature": "0.0", "language": lang]),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
            let segs = (j["segments"] as? [[String: Any]]) ?? []
            let kept = segs.filter {
                ($0["avg_logprob"] as? Double ?? 0) > -0.9 && ($0["no_speech_prob"] as? Double ?? 0) < 0.6
            }.compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespaces) }
            let text = (segs.isEmpty ? (j["text"] as? String ?? "") : kept.joined(separator: " "))
                .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            return ((j["language"] as? String ?? "").lowercased(), text)
        }
        guard let first = run("auto") else { return nil }
        if ["english", "hindi", "en", "hi"].contains(first.lang) { return first.text }
        return run("hi")?.text
    }

    private func post(_ wav: Data, _ fields: [String: String]) -> Data? {
        let boundary = "jarvis-\(UUID().uuidString)"
        var body = Data()
        for (k, v) in fields where !v.isEmpty {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".utf8)
        }
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        body += wav
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        req.timeoutInterval = 60
        let sem = DispatchSemaphore(value: 0); var out: Data?
        URLSession.shared.dataTask(with: req) { d, r, _ in
            if (r as? HTTPURLResponse)?.statusCode == 200 { out = d }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 65)
        return out
    }
}
