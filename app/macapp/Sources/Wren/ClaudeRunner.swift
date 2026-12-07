// ClaudeRunner — one long-lived, streaming Claude Code session.
//
// v1 started a new `claude -p` per question (pre-warmed, but each still paid connector start-up,
// a cold prompt cache and a ~3 s shutdown). v2 keeps ONE process with --input-format stream-json
// open across questions: each question is a user message on stdin, each `result` line ends that
// turn, and the process stays up for the next. The conversation, the prompt cache and the MCP
// connections all stay hot.
//
// Cancel sends the SDK's interrupt control request; if the turn hasn't ended 1.5 s later the
// process is killed and the next turn starts a fresh one with --continue (nothing is lost).
// The session is replaced after 2 h, 60 turns, a model/args change or "new conversation".
// If a session can't start, a turn falls back to a one-shot `claude -p` like v1.

import Foundation

final class ClaudeRunner {
    struct Outcome {
        let text: String
        let cancelled: Bool
        let failed: Bool
        /// Tools the permission layer refused this turn (tool name, short input), for voice approval.
        var denials: [(tool: String, detail: String)] = []
        /// Tokens and cost reported by Claude Code for this turn.
        var usage: Usage? = nil
        /// Claude Code couldn't sign in (expired OAuth, bad key, no credit): `text` is empty, not the error.
        var signInFailed = false
    }
    struct Usage { var input = 0, cacheRead = 0, cacheWrite = 0, output = 0, costUSD = 0.0 }

    private final class Session {
        let p: Process
        let input: FileHandle
        let out: Pipe
        let signature: String
        let born = Date()
        var turns = 0
        /// The model this session answers with now (`set_model` changes it per turn; ModelRouter.swift).
        var model: String?
        /// Claude Code's `total_cost_usd` is the running total for this process, not this turn.
        var costSoFar = 0.0
        var sink: ((Data) -> Void)?
        let sinkLock = NSLock()
        init(p: Process, input: FileHandle, out: Pipe, signature: String) {
            self.p = p; self.input = input; self.out = out; self.signature = signature
        }
        var alive: Bool { p.isRunning }
        func write(_ obj: [String: Any]) -> Bool {
            guard var d = try? JSONSerialization.data(withJSONObject: obj) else { return false }
            d.append(0x0A)
            do { try input.write(contentsOf: d); return true } catch { return false }
        }
    }

    private var session: Session?
    private var oneShot: Process?             // fallback path only
    private var cancelledFlag = false
    private var turnActive = false
    private var turnId = 0
    private let lock = NSLock()
    static let maxAge: TimeInterval = 2 * 3600
    static let maxTurns = 60
    /// A voice turn that hasn't finished in 5 minutes is stuck (it used to wait 30). Long work goes to wren-run.
    static let turnTimeout: TimeInterval = 300

    /// The `--model` value in the args (the app's answer model).
    static func baseModel(_ args: [String]) -> String? {
        if let i = args.firstIndex(of: "--model"), i + 1 < args.count { return args[i + 1] }
        return args.first { $0.hasPrefix("--model=") }.map { String($0.dropFirst(8)) }
    }

    private static func withModel(_ args: [String], _ model: String?) -> [String] {
        guard let model else { return args }
        var a = args.filter { !$0.hasPrefix("--model=") }
        if let i = a.firstIndex(of: "--model"), i + 1 < a.count { a[i + 1] = model } else { a += ["--model", model] }
        return a
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return turnActive }

    /// Call before run() for a new turn (a cancel tap after this still counts).
    func prepare() {
        lock.lock(); cancelledFlag = false; lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelledFlag = true
        let s = session, one = oneShot, active = turnActive, id = turnId
        lock.unlock()
        one?.terminate()
        guard active, let s else { return }
        _ = s.write(["type": "control_request", "request_id": "wren-\(UUID().uuidString.prefix(8))",
                     "request": ["subtype": "interrupt"]])
        // Interrupt not honoured quickly: kill it; the next turn resumes with --continue.
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillThisTurn = self.turnActive && self.turnId == id && self.session === s
            self.lock.unlock()
            if stillThisTurn, s.alive { wrenLog("claude: interrupt ignored, restarting session"); s.p.terminate() }
        }
    }

    // MARK: Session lifecycle

    private func signature(_ extraArgs: [String], _ systemPrompt: String) -> String {
        // The system prompt carries recent-memory lines that change every turn; the live session
        // already has that conversation, so only the stable part decides whether to restart.
        extraArgs.joined(separator: "\u{1}") + "\u{2}" + String(systemPrompt.prefix(4000))
    }

    private func makeProcess(claudePath: String, cwd: String, args: [String]) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var env = ProcessInfo.processInfo.environment
        withCompanyCertificate(&env)
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:"
            + (env["PATH"] ?? "/usr/bin:/bin")
        p.environment = env
        return p
    }

    /// Returns a live session, starting one if needed. Called off the main thread.
    private func ensureSession(continueSession: Bool, claudePath: String, cwd: String,
                               extraArgs: [String], systemPrompt: String) -> Session? {
        let sig = signature(extraArgs, systemPrompt)
        lock.lock()
        if let s = session, s.alive, s.signature == sig, s.turns < Self.maxTurns,
           Date().timeIntervalSince(s.born) < Self.maxAge {
            lock.unlock(); return s
        }
        let old = session
        session = nil
        lock.unlock()
        if let old, old.alive { old.p.terminate() }

        var args = ["-p", "--input-format", "stream-json",
                    "--append-system-prompt", systemPrompt,
                    "--output-format", "stream-json", "--include-partial-messages", "--verbose"]
        if continueSession { args.insert("--continue", at: 0) }
        args.append(contentsOf: extraArgs)
        let p = makeProcess(claudePath: claudePath, cwd: cwd, args: args)
        let out = Pipe(), err = Pipe(), input = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = input
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let line = String(decoding: d.prefix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("Error") { wrenLog("claude stderr: " + line) }
        }
        let s = Session(p: p, input: input.fileHandleForWriting, out: out, signature: sig)
        s.model = Self.baseModel(extraArgs)
        out.fileHandleForReading.readabilityHandler = { [weak s] h in
            let d = h.availableData
            guard let s else { return }
            s.sinkLock.lock(); let sink = s.sink; s.sinkLock.unlock()
            sink?(d.isEmpty ? Data() : d)
            if d.isEmpty { h.readabilityHandler = nil }   // EOF: the process is gone
        }
        p.terminationHandler = { [weak self, weak s] _ in
            guard let self, let s else { return }
            s.sinkLock.lock(); let sink = s.sink; s.sinkLock.unlock()
            sink?(Data())                                    // wake a waiting turn
            self.lock.lock(); if self.session === s { self.session = nil }; self.lock.unlock()
        }
        do { try p.run() } catch { wrenLog("claude: session failed to start (\(error.localizedDescription))"); return nil }
        lock.lock(); session = s; lock.unlock()
        wrenLog("claude: session started\(continueSession ? " (continuing)" : "")")
        return s
    }

    /// Start (or keep) the session now so the next question only waits for the model.
    func prewarm(continueSession: Bool, claudePath: String, cwd: String, extraArgs: [String], systemPrompt: String) {
        guard !isRunning else { return }
        _ = ensureSession(continueSession: continueSession, claudePath: claudePath, cwd: cwd,
                          extraArgs: extraArgs, systemPrompt: systemPrompt)
    }

    func discardWarm() {
        lock.lock(); let s = session; session = nil; lock.unlock()
        if let s, s.alive { s.input.closeFile(); s.p.terminate() }
    }

    /// Age of the live session (nil = none): used for logs and to retire it when you're away.
    var warmAge: TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        guard let s = session, s.alive else { return nil }
        return Date().timeIntervalSince(s.born)
    }

    // MARK: A turn

    /// Blocking — call on a background queue. `onDelta` fires with raw streamed text chunks.
    /// `model`: this turn only (an escalation to Opus); nil = the app's answer model from `--model`.
    func run(prompt: String, firstTurn: Bool, claudePath: String, cwd: String,
             extraArgs: [String], systemPrompt: String,
             model: String? = nil,
             extraAllowed: [String] = [],
             onTool: @escaping (String) -> Void = { _ in },
             onDelta: @escaping (String) -> Void) -> Outcome {
        // A voice-approved retry: just this turn may use the tools that were refused.
        if !extraAllowed.isEmpty {
            lock.lock(); turnActive = true; turnId += 1; lock.unlock()
            defer { lock.lock(); turnActive = false; lock.unlock() }
            return runOneShot(prompt: prompt, firstTurn: false, claudePath: claudePath, cwd: cwd,
                              extraArgs: Self.withModel(extraArgs, model) + ["--allowedTools", extraAllowed.joined(separator: " ")],
                              systemPrompt: systemPrompt, onTool: onTool, onDelta: onDelta)
        }
        if firstTurn {   // a new conversation never inherits a used session (a fresh pre-warmed one is fine)
            lock.lock(); let used = (session?.turns ?? 0) > 0; lock.unlock()
            if used { discardWarm() }
        }
        lock.lock(); turnActive = true; turnId += 1; let cancelledEarly = cancelledFlag; lock.unlock()
        defer { lock.lock(); turnActive = false; lock.unlock() }
        if cancelledEarly { return Outcome(text: "", cancelled: true, failed: false) }

        guard let s = ensureSession(continueSession: !firstTurn, claudePath: claudePath, cwd: cwd,
                                    extraArgs: extraArgs, systemPrompt: systemPrompt) else {
            return runOneShot(prompt: prompt, firstTurn: firstTurn, claudePath: claudePath, cwd: cwd,
                              extraArgs: Self.withModel(extraArgs, model), systemPrompt: systemPrompt, onTool: onTool, onDelta: onDelta)
        }

        // This turn's model: switch the live session (Claude Code handles stdin in order, so the switch lands
        // before the message). "default" doesn't switch back, so the way back names the base model.
        if let want = model ?? Self.baseModel(extraArgs), want != s.model {
            if s.write(["type": "control_request", "request_id": "wren-model-\(UUID().uuidString.prefix(6))",
                        "request": ["subtype": "set_model", "model": want]]) {
                wrenLog("claude: model → \(want) for this turn")
                s.model = want
            }
        }

        let parser = StreamParser(onTool: onTool, onDelta: onDelta)
        let finished = DispatchSemaphore(value: 0)
        var ended = false
        let endLock = NSLock()
        func end() { endLock.lock(); if !ended { ended = true; finished.signal() }; endLock.unlock() }
        s.sinkLock.lock()
        s.sink = { chunk in
            if chunk.isEmpty { end(); return }          // process gone
            if parser.feed(chunk) { end() }              // `result` line
        }
        s.sinkLock.unlock()
        s.turns += 1
        let sent = s.write(["type": "user", "message": ["role": "user", "content": prompt]])
        if !sent { end() }
        let ok = finished.wait(timeout: .now() + Self.turnTimeout) == .success
        if !ok { wrenLog("claude: turn timed out after \(Int(Self.turnTimeout)) s") }
        s.sinkLock.lock(); s.sink = nil; s.sinkLock.unlock()
        parser.flush()

        lock.lock(); let wasCancelled = cancelledFlag; lock.unlock()
        let died = !s.alive
        if !ok, s.alive { s.p.terminate() }
        let text = parser.result ?? parser.streamed
        if ModelRouter.signInFailure(text) {
            wrenLog("claude: sign-in failed (\(text.prefix(80)))")
            return Outcome(text: "", cancelled: false, failed: true, signInFailed: true)
        }
        // The session died before answering anything: retry once as a one-shot (not after a cancel).
        if !wasCancelled, text.isEmpty, (died || !sent) {
            wrenLog("claude: session ended mid-turn, retrying one-shot")
            return runOneShot(prompt: prompt, firstTurn: false, claudePath: claudePath, cwd: cwd,
                              extraArgs: Self.withModel(extraArgs, model), systemPrompt: systemPrompt, onTool: onTool, onDelta: onDelta)
        }
        // The session's result line reports cumulative cost: charge this turn only the increase
        // (adding the running total every turn inflated daily spend about 7×, e.g. $14.82 for ~$2 on 2026-11-22).
        var usage = parser.usage
        if let total = usage?.costUSD {
            usage?.costUSD = max(0, total - s.costSoFar)
            s.costSoFar = max(s.costSoFar, total)
        }
        return Outcome(text: text, cancelled: wasCancelled, failed: !wasCancelled && (parser.isError || !ok) && text.isEmpty,
                       denials: parser.denials, usage: usage)
    }

    /// v1 path: a single `claude -p` process for this turn.
    private func runOneShot(prompt: String, firstTurn: Bool, claudePath: String, cwd: String,
                            extraArgs: [String], systemPrompt: String,
                            onTool: @escaping (String) -> Void, onDelta: @escaping (String) -> Void) -> Outcome {
        var args = ["-p", prompt, "--append-system-prompt", systemPrompt,
                    "--output-format", "stream-json", "--include-partial-messages", "--verbose"]
        if !firstTurn { args.insert("--continue", at: 0) }
        args.append(contentsOf: extraArgs)
        let p = makeProcess(claudePath: claudePath, cwd: cwd, args: args)
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        let parser = StreamParser(onTool: onTool, onDelta: onDelta)
        let finished = DispatchSemaphore(value: 0)
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            if parser.feed(d) { finished.signal() }
        }
        err.fileHandleForReading.readabilityHandler = { _ = $0.availableData }
        p.terminationHandler = { _ in finished.signal() }
        do { try p.run() } catch {
            return Outcome(text: "Could not start the claude CLI: \(error.localizedDescription)", cancelled: false, failed: true)
        }
        lock.lock(); oneShot = p; let c = cancelledFlag; lock.unlock()
        if c { p.terminate() }
        let ok = finished.wait(timeout: .now() + Self.turnTimeout) == .success
        if p.isRunning {   // result arrived; let the CLI shut down in the background
            DispatchQueue.global(qos: .utility).async { p.waitUntilExit()
                out.fileHandleForReading.readabilityHandler = nil; err.fileHandleForReading.readabilityHandler = nil }
            if !ok { p.terminate() }
        } else {
            out.fileHandleForReading.readabilityHandler = nil
            if let rest = try? out.fileHandleForReading.readToEnd() { _ = parser.feed(rest) }
        }
        parser.flush()
        lock.lock(); oneShot = nil; let wasCancelled = cancelledFlag; lock.unlock()
        let text = parser.result ?? parser.streamed
        if ModelRouter.signInFailure(text) {
            wrenLog("claude: sign-in failed (\(text.prefix(80)))")
            return Outcome(text: "", cancelled: false, failed: true, signInFailed: true)
        }
        let failed = !wasCancelled && text.isEmpty && (!p.isRunning ? p.terminationStatus != 0 : !ok)
        return Outcome(text: text, cancelled: wasCancelled, failed: failed, denials: parser.denials, usage: parser.usage)
    }
}

/// Parses stream-json lines: text deltas, tool starts and the `result` line.
private final class StreamParser {
    private var buffer = Data()
    private let lock = NSLock()
    private let onTool: (String) -> Void
    private let onDelta: (String) -> Void
    private(set) var streamed = ""
    private(set) var result: String?
    private(set) var isError = false
    private(set) var denials: [(tool: String, detail: String)] = []
    private(set) var usage: ClaudeRunner.Usage?

    init(onTool: @escaping (String) -> Void, onDelta: @escaping (String) -> Void) {
        self.onTool = onTool; self.onDelta = onDelta
    }

    /// Returns true when this chunk completed the turn (a `result` line).
    func feed(_ chunk: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        buffer.append(chunk)
        var done = false
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.prefix(upTo: nl)
            buffer.removeSubrange(...nl)
            if handle(line) { done = true }
        }
        return done
    }

    func flush() {
        lock.lock(); defer { lock.unlock() }
        if !buffer.isEmpty { _ = handle(buffer); buffer.removeAll() }
    }

    private func handle(_ line: Data) -> Bool {
        guard !line.isEmpty, let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
        switch obj["type"] as? String {
        case "stream_event":
            guard let event = obj["event"] as? [String: Any] else { return false }
            if event["type"] as? String == "content_block_delta",
               let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
               let text = delta["text"] as? String {
                streamed += text
                onDelta(text)
            } else if event["type"] as? String == "content_block_start",
                      let block = event["content_block"] as? [String: Any] {
                // A new block after earlier text: break the line so a spoken lead-in is said now.
                if !streamed.isEmpty, !streamed.hasSuffix("\n") { streamed += "\n"; onDelta("\n") }
                if block["type"] as? String == "tool_use", let name = block["name"] as? String { onTool(name) }
            }
            return false
        case "result":
            result = obj["result"] as? String
            isError = (obj["is_error"] as? Bool) ?? false
            if let u = obj["usage"] as? [String: Any] {
                var x = ClaudeRunner.Usage()
                x.input = u["input_tokens"] as? Int ?? 0
                x.cacheRead = u["cache_read_input_tokens"] as? Int ?? 0
                x.cacheWrite = u["cache_creation_input_tokens"] as? Int ?? 0
                x.output = u["output_tokens"] as? Int ?? 0
                x.costUSD = obj["total_cost_usd"] as? Double ?? 0
                usage = x
            }
            for d in (obj["permission_denials"] as? [[String: Any]]) ?? [] {
                guard let name = d["tool_name"] as? String else { continue }
                let input = d["tool_input"] as? [String: Any]
                let detail = (input?["command"] as? String) ?? (input?["file_path"] as? String) ?? (input?["url"] as? String) ?? ""
                denials.append((name, String(detail.prefix(160))))
            }
            return true
        default:
            return false
        }
    }
}
