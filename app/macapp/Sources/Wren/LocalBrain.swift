// LocalBrain — Wren's on-device model (Qwen via llama.cpp's llama-server).
//
// Why: some requests don't need the cloud. Small talk, rewriting or summarising the text
// you selected, quick maths and the time are faster and more private on the Mac. It's
// also the fallback when Claude can't be reached. Everything that needs live data or
// tools (calendar, Jira, mail, the web, operating the Mac) still goes to Claude.
//
// Cost control: the server starts when you begin talking (the model loads in ~8 s on an
// M2, while you're still speaking) and stops after 10 idle minutes to give back ~3 GB.

import Foundation

final class LocalBrain {
    static let shared = LocalBrain()

    private let port = 8791
    private var process: Process?
    private var idleTimer: Timer?
    private var cancelled = false
    private let lock = NSLock()

    private init() {
        // A previous Wren that crashed or was killed can leave its server behind (~3 GB).
        _ = runProcess("/usr/bin/pkill", ["-f", "llama-server.*--port \(port)"], timeout: 5)
    }

    var serverPath: String? {
        ["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server",
         NSString(string: "~/.local/bin/llama-server").expandingTildeInPath]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Prefer a model you dropped into ~/.wren/models, else Meetily's downloaded Qwen.
    var modelPath: String? {
        let fm = FileManager.default
        let mine = NSString(string: "~/.wren/models").expandingTildeInPath
        if let f = (try? fm.contentsOfDirectory(atPath: mine))?.filter({ $0.hasSuffix(".gguf") }).sorted().first {
            return mine + "/" + f
        }
        let meetily = NSString(string: "~/Library/Application Support/com.meetily.ai/models/summary").expandingTildeInPath
        let candidates = ["Qwen3.5-4B-Q4_K_M.gguf", "Qwen3.5-2B-Q4_K_M.gguf"].map { meetily + "/" + $0 }
        return candidates.first {
            // ignore a truncated download (the 4B is ~2.7 GB)
            ((try? fm.attributesOfItem(atPath: $0)[.size] as? Int) ?? 0) > 1_000_000_000
        }
    }

    var isAvailable: Bool { serverPath != nil && modelPath != nil }
    /// Already loaded and answering (no multi-second model load ahead).
    var isWarm: Bool { process?.isRunning == true && healthy() }
    var modelName: String { (modelPath as NSString?)?.lastPathComponent.replacingOccurrences(of: "-Q4_K_M.gguf", with: "") ?? "local" }

    // MARK: Lifecycle

    /// Start loading in the background (call when the user starts talking).
    func warmUp() {
        DispatchQueue.global(qos: .utility).async { _ = self.ensureRunning(wait: 0) }
    }

    private func healthy() -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        var req = URLRequest(url: url); req.timeoutInterval = 0.5
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        URLSession.shared.dataTask(with: req) { d, r, _ in
            ok = (r as? HTTPURLResponse)?.statusCode == 200 && String(decoding: d ?? Data(), as: UTF8.self).contains("ok")
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 1)
        return ok
    }

    /// Ensures the server is up; waits up to `wait` seconds for it to become healthy.
    @discardableResult
    func ensureRunning(wait: TimeInterval) -> Bool {
        lock.lock()
        if process == nil || process?.isRunning == false, let bin = serverPath, let model = modelPath {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["-m", model, "--host", "127.0.0.1", "--port", String(port),
                           "-ngl", "99", "-c", "8192", "-np", "1", "--jinja"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.qualityOfService = .userInitiated
            do { try p.run(); process = p; Energy.loaded("brain"); wrenLog("local brain: loading \(modelName)") } catch { process = nil }
        }
        lock.unlock()
        touch()
        let deadline = Date().addingTimeInterval(wait)
        repeat {
            if healthy() { return true }
            if wait > 0 { Thread.sleep(forTimeInterval: 0.25) }
        } while Date() < deadline
        return false
    }

    /// Unload after 10 quiet minutes.
    private func touch() {
        DispatchQueue.main.async {
            self.idleTimer?.invalidate()
            self.idleTimer = Timer.scheduledTimer(withTimeInterval: 1200, repeats: false) { [weak self] _ in self?.stop() }
        }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        if process?.isRunning == true { wrenLog("local brain: unloading (idle)") }
        process?.terminate()
        process = nil
    }

    func cancel() { cancelled = true }

    // MARK: Chat

    /// Streams a reply. Blocking; call off the main thread. Returns the full text, or nil on failure.
    func chat(system: String, user: String, maxTokens: Int = 400, temperature: Double = 0.4,
              onDelta: @escaping (String) -> Void) -> String? {
        cancelled = false
        guard ensureRunning(wait: 12),
              let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions") else { return nil }
        touch()
        let body: [String: Any] = [
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "max_tokens": maxTokens, "temperature": temperature, "stream": true,
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 60

        let sem = DispatchSemaphore(value: 0)
        var full = ""
        var failed = false
        let task = Task {
            defer { sem.signal() }
            do {
                let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { failed = true; return }
                for try await line in bytes.lines {
                    if self.cancelled { break }
                    guard line.hasPrefix("data: ") else { continue }
                    let payload = line.dropFirst(6)
                    if payload == "[DONE]" { break }
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                          let choice = (obj["choices"] as? [[String: Any]])?.first,
                          let delta = choice["delta"] as? [String: Any],
                          let text = delta["content"] as? String, !text.isEmpty else { continue }
                    full += text
                    onDelta(text)
                }
            } catch { failed = true }
        }
        _ = sem.wait(timeout: .now() + 90)
        task.cancel()
        touch()
        return failed ? nil : full
    }

    /// One-shot, non-streaming convenience (dictation polish).
    func complete(system: String, user: String, maxTokens: Int = 600, timeout: TimeInterval = 8) -> String? {
        guard healthy() || ensureRunning(wait: min(timeout, 10)) else { return nil }
        let out = chat(system: system, user: user, maxTokens: maxTokens, temperature: 0.2) { _ in }
        return out?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Routing

enum Route: Equatable {
    case local(String)   // reason, shown in logs
    case claude
}

enum Router {
    /// Conservative: only requests the on-device model is genuinely good at go local.
    static func route(_ text: String, context: WorkContext, inMeeting: Bool) -> Route {
        guard LocalBrain.shared.isAvailable else { return .claude }
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }

        // Explicit request.
        if has(#"\b(on[- ]device|locally|offline|without (the )?(cloud|internet))\b"#) { return .local("asked") }
        if has(#"\b(use claude|think hard|deep(ly)?|research)\b"#) { return .claude }

        // Anything that needs live data, tools or the computer → Claude.
        let needsTools = #"\b(calendar|meeting|schedule|agenda|jira|ticket|story|epic|sprint|bug|confluence|page|mail|email|inbox|teams|chat|message|slack|doc|document|file|folder|search|google|web|internet|online|news|latest|current|weather|price|stock|open|click|type|send|draft|reply|create|book|remind|tomorrow|yesterday|next week|team|project|customer|roadmap|prd|card|debrief|meetily|screen|app|window|who is|who's|when is|where is|status)\b"#
        if has(needsTools) { return .claude }

        // Small talk.
        if has(#"^(tell me a joke|are you there)\b"#), t.count < 80 { return .local("small talk") }

        // Transforming a short passage of prose you selected. Not "explain", not code and not long passages:
        // that's where a 4B model answers confidently and wrongly (ModelRouter sends those to Opus instead).
        if let sel = context.selection, !sel.isEmpty, sel.count <= 600, !ModelRouter.looksLikeCode(sel),
           has(#"\b(rewrite|rephrase|reword|summari[sz]e|shorten|condense|expand|translate|proofread|fix (the )?(grammar|spelling|tone)|make (it|this|that) (more )?(formal|casual|polite|concise|friendly|clearer|shorter)|tl;?dr|simplify|bullet)\b"#) {
            return .local("selected text")
        }

        // Arithmetic ("what's 18% of 2400", "calculate 12 times 7.5"), time and date.
        if isMaths(t) { return .local("maths") }
        if has(#"^(what('s| is) the )?(time|date|day)( is it| today)?\??$"#) || has(#"^what (time|day) is it"#) {
            return .local("time")
        }
        return .claude
    }

    private static let mathsWords: Set<String> = [
        "what", "what's", "whats", "is", "calculate", "compute", "how", "much", "of", "percent", "plus",
        "minus", "times", "multiplied", "divided", "by", "over", "squared", "square", "root", "the", "x",
    ]

    static func isMaths(_ t: String) -> Bool {
        guard t.rangeOfCharacter(from: .decimalDigits) != nil else { return false }
        let tokens = t.replacingOccurrences(of: "?", with: " ")
            .components(separatedBy: CharacterSet.whitespaces).filter { !$0.isEmpty }
        return tokens.allSatisfy { tok in
            mathsWords.contains(tok) || tok.allSatisfy { "0123456789.,+-*/×÷%()^".contains($0) }
        }
    }

    static let escalate = "ESCALATE"

    static func systemPrompt(ambient: String, brief: String) -> String {
        """
        You are Wren, the user's chief of staff: calm, precise, plain modern English, light dry wit. \
        Never theatrical: never say "sir", "at your service" or "it is I". You are running ON-DEVICE with no tools and no \
        internet. Your reply will be read aloud, so write plain spoken prose: one to three short \
        sentences, no markdown, no lists, no emoji.
        If the request needs anything you can't see below (calendar beyond today, Jira, mail, chats, \
        documents, the web, or doing something on the computer), your ENTIRE reply must be the single \
        word \(escalate). No explanation, no apology: another system will take over.
        When rewriting or summarising text, output just the result; it may be longer than three sentences.
        \(ambient)
        \(brief.isEmpty ? "" : "\nBackground (reference only):\n" + String(brief.prefix(2500)))
        """
    }
}
