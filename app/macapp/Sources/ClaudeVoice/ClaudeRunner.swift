// ClaudeRunner — cancellable, streaming `claude -p` invocation.
//
// Uses --output-format stream-json --include-partial-messages so assistant
// text arrives as deltas while Claude works; the app speaks sentences as
// they complete instead of waiting for the full reply. cancel() terminates
// the CLI process mid-turn (tap the hotkey while it's thinking).

import Foundation

final class ClaudeRunner {
    struct Outcome {
        let text: String
        let cancelled: Bool
        let failed: Bool
    }

    private var process: Process?
    private var cancelledFlag = false
    private let lock = NSLock()

    var isRunning: Bool { process?.isRunning == true }

    /// Call before run() for a new turn (a cancel tap after this still counts).
    func prepare() {
        lock.lock(); cancelledFlag = false; lock.unlock()
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelledFlag = true
        process?.terminate()
    }

    // MARK: Pre-started process
    //
    // Starting the CLI and connecting its connectors takes ~3 s. Right after a turn (and at
    // launch/unlock) we start the NEXT turn's process with --input-format stream-json; it waits on
    // stdin, so the next question only pays for the model itself. Replaced after 30 min.

    private struct Warm { let p: Process; let out: Pipe; let err: Pipe; let input: Pipe; let cont: Bool; let born: Date }
    private var warm: Warm?

    func prewarm(continueSession: Bool, claudePath: String, cwd: String, extraArgs: [String], systemPrompt: String) {
        discardWarm()
        var args = ["-p", "--input-format", "stream-json",
                    "--append-system-prompt", systemPrompt,
                    "--output-format", "stream-json", "--include-partial-messages", "--verbose"]
        if continueSession { args.insert("--continue", at: 0) }
        args.append(contentsOf: extraArgs)
        let p = makeProcess(claudePath: claudePath, cwd: cwd, args: args)
        let out = Pipe(), err = Pipe(), input = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = input
        err.fileHandleForReading.readabilityHandler = { _ = $0.availableData }
        do { try p.run() } catch { return }
        lock.lock(); warm = Warm(p: p, out: out, err: err, input: input, cont: continueSession, born: Date()); lock.unlock()
    }

    func discardWarm() {
        lock.lock(); let w = warm; warm = nil; lock.unlock()
        if let w, w.p.isRunning { w.p.terminate() }
    }

    var warmAge: TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        return warm.map { Date().timeIntervalSince($0.born) }
    }

    private func takeWarm(continueSession: Bool) -> Warm? {
        lock.lock(); defer { lock.unlock() }
        guard let w = warm else { return nil }
        warm = nil
        guard w.p.isRunning, w.cont == continueSession, Date().timeIntervalSince(w.born) < 1800 else {
            if w.p.isRunning { w.p.terminate() }
            return nil
        }
        return w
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

    /// Blocking — call on a background queue. `onDelta` fires on that queue
    /// with raw streamed text chunks of the assistant's reply.
    func run(prompt: String, firstTurn: Bool, claudePath: String, cwd: String,
             extraArgs: [String], systemPrompt: String,
             onTool: @escaping (String) -> Void = { _ in },
             onDelta: @escaping (String) -> Void) -> Outcome {
        let p: Process
        let outPipe: Pipe, errPipe: Pipe
        var send: (() -> Void)?
        if let w = takeWarm(continueSession: !firstTurn) {
            p = w.p; outPipe = w.out; errPipe = w.err
            send = {
                let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": prompt]]
                if var d = try? JSONSerialization.data(withJSONObject: msg) {
                    d.append(0x0A)
                    try? w.input.fileHandleForWriting.write(contentsOf: d)
                }
                try? w.input.fileHandleForWriting.close()
            }
        } else {
            var args = ["-p", prompt,
                        "--append-system-prompt", systemPrompt,
                        "--output-format", "stream-json",
                        "--include-partial-messages", "--verbose"]
            if !firstTurn { args.insert("--continue", at: 0) }
            args.append(contentsOf: extraArgs)
            p = makeProcess(claudePath: claudePath, cwd: cwd, args: args)
            outPipe = Pipe(); errPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = errPipe
        }

        var lineBuffer = Data()
        var streamed = ""
        var resultText: String?
        let dataLock = NSLock()
        let finished = DispatchSemaphore(value: 0)   // the result line, or the process exiting

        let handleChunk: (Data) -> Void = { chunk in
            guard !chunk.isEmpty else { return }
            dataLock.lock()
            lineBuffer.append(chunk)
            while let nl = lineBuffer.firstIndex(of: 0x0A) {
                let line = lineBuffer.prefix(upTo: nl)
                lineBuffer.removeSubrange(...nl)
                guard !line.isEmpty,
                      let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
                else { continue }
                switch obj["type"] as? String {
                case "stream_event":
                    if let event = obj["event"] as? [String: Any],
                       event["type"] as? String == "content_block_delta",
                       let delta = event["delta"] as? [String: Any],
                       delta["type"] as? String == "text_delta",
                       let text = delta["text"] as? String {
                        streamed += text
                        onDelta(text)
                    } else if let event = obj["event"] as? [String: Any],
                              event["type"] as? String == "content_block_start",
                              let block = event["content_block"] as? [String: Any] {
                        // A new block after earlier text: break the line so a spoken lead-in
                        // ("Let me check Jira.") is said now and doesn't run into the answer.
                        if !streamed.isEmpty, !streamed.hasSuffix("\n") {
                            streamed += "\n"
                            onDelta("\n")
                        }
                        if block["type"] as? String == "tool_use", let name = block["name"] as? String {
                            onTool(name)
                        }
                    }
                case "result":
                    resultText = obj["result"] as? String
                    finished.signal()
                default:
                    break
                }
            }
            dataLock.unlock()
        }
        outPipe.fileHandleForReading.readabilityHandler = { handleChunk($0.availableData) }
        errPipe.fileHandleForReading.readabilityHandler = { _ = $0.availableData }

        p.terminationHandler = { _ in finished.signal() }
        if let send { send() } else {
            do { try p.run() } catch {
                return Outcome(text: "Could not start the claude CLI: \(error.localizedDescription)",
                               cancelled: false, failed: true)
            }
        }
        lock.lock()
        process = p
        let cancelledEarly = cancelledFlag
        lock.unlock()
        if cancelledEarly { p.terminate() } // tapped before the process existed

        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1800, execute: killer)
        // Finish the turn at Claude's result line: the CLI then takes ~3 s to shut down, which
        // would hold up the follow-up mic. It exits on its own in the background.
        finished.wait()
        let exitedEarly = !p.isRunning
        if exitedEarly {
            killer.cancel()
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            // Drain what's left (the last sentence can arrive late), then flush a final line.
            if let rest = try? outPipe.fileHandleForReading.readToEnd() { handleChunk(rest) }
        } else {
            DispatchQueue.global(qos: .utility).async {
                p.waitUntilExit()
                killer.cancel()
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
            }
        }
        handleChunk(Data([0x0A]))

        lock.lock()
        process = nil
        let wasCancelled = cancelledFlag
        lock.unlock()

        dataLock.lock()
        let text = resultText ?? streamed
        dataLock.unlock()

        return Outcome(
            text: text,
            cancelled: wasCancelled,
            failed: !wasCancelled && (exitedEarly ? p.terminationStatus != 0 : false) && text.isEmpty
        )
    }
}
