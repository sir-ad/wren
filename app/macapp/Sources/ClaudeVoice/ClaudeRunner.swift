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

    /// Blocking — call on a background queue. `onDelta` fires on that queue
    /// with raw streamed text chunks of the assistant's reply.
    func run(prompt: String, firstTurn: Bool, claudePath: String, cwd: String,
             extraArgs: [String], systemPrompt: String,
             onTool: @escaping (String) -> Void = { _ in },
             onDelta: @escaping (String) -> Void) -> Outcome {
        var args = ["-p", prompt,
                    "--append-system-prompt", systemPrompt,
                    "--output-format", "stream-json",
                    "--include-partial-messages", "--verbose"]
        if !firstTurn { args.insert("--continue", at: 0) }
        args.append(contentsOf: extraArgs)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var env = ProcessInfo.processInfo.environment
        withCompanyCertificate(&env)
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:"
            + (env["PATH"] ?? "/usr/bin:/bin")
        p.environment = env

        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        var lineBuffer = Data()
        var streamed = ""
        var resultText: String?
        let dataLock = NSLock()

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
                              let block = event["content_block"] as? [String: Any],
                              block["type"] as? String == "tool_use",
                              let name = block["name"] as? String {
                        onTool(name)
                    }
                case "result":
                    resultText = obj["result"] as? String
                default:
                    break
                }
            }
            dataLock.unlock()
        }
        outPipe.fileHandleForReading.readabilityHandler = { handleChunk($0.availableData) }
        errPipe.fileHandleForReading.readabilityHandler = { _ = $0.availableData }

        do { try p.run() } catch {
            return Outcome(text: "Could not start the claude CLI: \(error.localizedDescription)",
                           cancelled: false, failed: true)
        }
        lock.lock()
        process = p
        let cancelledEarly = cancelledFlag
        lock.unlock()
        if cancelledEarly { p.terminate() } // tapped before the process existed

        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1800, execute: killer)
        p.waitUntilExit()
        killer.cancel()
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        // Drain what's left (the last sentence and the result line can arrive late),
        // then flush a final line that had no trailing newline.
        if let rest = try? outPipe.fileHandleForReading.readToEnd() { handleChunk(rest) }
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
            failed: !wasCancelled && p.terminationStatus != 0 && text.isEmpty
        )
    }
}
