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
        lock.lock()
        if process?.isRunning != true, let bin = binary, let model {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["-m", model, "--host", "127.0.0.1", "--port", String(port), "-l", "en", "-t", "4", "-sns"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil { process = p; jarvisLog("whisper: loading large-v3-turbo") }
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
    func transcribe(_ wav: URL, prompt: String) -> String? {
        guard isAvailable, ensureRunning(wait: 6), let data = try? Data(contentsOf: wav) else { return nil }
        touch()
        func clean(_ s: String) -> String { s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ") }
        if Self.vernacular {
            if let d = post(data, ["response_format": "verbose_json", "temperature": "0.0", "prompt": prompt, "language": "auto"]),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                let lang = (j["language"] as? String ?? "").lowercased()
                if ["english", "en", "hindi", "hi"].contains(lang) {
                    lastLanguage = lang.hasPrefix("hi") ? "hi" : "en"
                    return clean(j["text"] as? String ?? "")
                }
                // Anything else is a mis-detection: English it is.
            }
        }
        lastLanguage = "en"
        guard let d = post(data, ["response_format": "text", "temperature": "0.0", "prompt": prompt, "language": "en"]) else { return nil }
        return clean(String(decoding: d, as: UTF8.self))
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
