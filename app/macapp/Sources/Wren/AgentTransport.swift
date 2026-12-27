// AgentTransport: model- and coding-tool-agnostic streaming transport abstraction (P1).
//
// Decouples Wren from hardcoded `claude -p` so any model (Anthropic, OpenAI, OpenRouter, Gemini,
// Ollama, LM Studio, vLLM) or coding CLI (Claude Code, Codex, OpenCode, Gemini CLI) can run on top
// of Wren's ControlEngine, SafetyGate, and Knowledge Graph.

import Foundation

enum TransportEvent {
    case textDelta(String)
    case toolCall(id: String, name: String, argumentsJSON: String)
    case done(fullText: String, inputTokens: Int, outputTokens: Int)
    case failed(String)
}

struct TransportMessage: Codable {
    let role: String   // "system" | "user" | "assistant" | "tool"
    let content: String
}

protocol AgentTransport: AnyObject {
    var id: String { get }
    var displayName: String { get }
    func send(messages: [TransportMessage], model: String?, maxTokens: Int, onEvent: @escaping (TransportEvent) -> Void)
    func cancel()
}

/// Incremental SSE delegate that delivers OpenAI-compatible `textDelta` chunks as bytes arrive.
private final class StreamingSSEDelegate: NSObject, URLSessionDataDelegate {
    private let displayName: String
    private let onEvent: (TransportEvent) -> Void
    private let onFinish: () -> Void
    private var lineBuffer = ""
    private var fullText = ""
    private var statusCode = 200
    private var finished = false

    init(displayName: String, onEvent: @escaping (TransportEvent) -> Void, onFinish: @escaping () -> Void) {
        self.displayName = displayName
        self.onEvent = onEvent
        self.onFinish = onFinish
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse { statusCode = http.statusCode }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard statusCode < 400, let chunk = String(data: data, encoding: .utf8) else { return }
        lineBuffer += chunk
        while let nl = lineBuffer.firstIndex(of: "\n") {
            let line = String(lineBuffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
            lineBuffer.removeSubrange(...nl)
            processLine(line)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer {
            session.finishTasksAndInvalidate()
            onFinish()
        }
        guard !finished else { return }
        finished = true
        if let error {
            onEvent(.failed(error.localizedDescription))
            return
        }
        if statusCode >= 400 {
            onEvent(.failed("\(displayName) returned HTTP \(statusCode)."))
            return
        }
        if !lineBuffer.isEmpty {
            processLine(lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines))
            lineBuffer = ""
        }
        onEvent(.done(fullText: fullText, inputTokens: 0, outputTokens: 0))
    }

    private func processLine(_ s: String) {
        guard s.hasPrefix("data:") else { return }
        let payload = s.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return }
        guard let d = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let delta = choices.first?["delta"] as? [String: Any],
              let piece = delta["content"] as? String, !piece.isEmpty else { return }
        fullText += piece
        onEvent(.textDelta(piece))
    }
}

/// Thin HTTP streaming client for any OpenAI-compatible Chat Completions endpoint
/// (OpenAI, OpenRouter, Ollama, LM Studio, vLLM, Groq, DeepSeek). Zero vendor SDKs.
final class OpenAICompatibleTransport: AgentTransport {
    let id: String
    let displayName: String
    let endpoint: URL
    private let apiKey: () -> String?
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private let lock = NSLock()

    init(id: String, displayName: String, endpoint: URL, apiKey: @escaping () -> String? = { nil }) {
        self.id = id
        self.displayName = displayName
        self.endpoint = endpoint
        self.apiKey = apiKey
    }

    func send(messages: [TransportMessage], model: String?, maxTokens: Int, onEvent: @escaping (TransportEvent) -> Void) {
        cancel()
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = apiKey(), !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = [
            "model": model ?? "default",
            "max_tokens": maxTokens,
            "stream": true,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let delegate = StreamingSSEDelegate(displayName: displayName, onEvent: onEvent) { [weak self] in
            self?.lock.lock()
            self?.task = nil
            self?.session = nil
            self?.lock.unlock()
        }
        let s = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        let t = s.dataTask(with: req)
        lock.lock()
        session = s
        task = t
        lock.unlock()
        t.resume()
    }

    func cancel() {
        lock.lock()
        let t = task
        let s = session
        task = nil
        session = nil
        lock.unlock()
        t?.cancel()
        s?.invalidateAndCancel()
    }
}

/// Metadata registry describing supported coding-agent CLIs that can plug into Wren via `wren-mcp`.
struct CLITransportSpec {
    let id: String
    let displayName: String
    let executable: String
    let mcpSetupHint: String

    static let supported: [CLITransportSpec] = [
        CLITransportSpec(id: "claude", displayName: "Claude Code", executable: "claude",
                         mcpSetupHint: "claude mcp add wren -- ~/.local/bin/wren-mcp"),
        CLITransportSpec(id: "codex", displayName: "Codex CLI", executable: "codex",
                         mcpSetupHint: "[mcp_servers.wren]\ncommand = \"~/.local/bin/wren-mcp\""),
        CLITransportSpec(id: "cursor", displayName: "Cursor", executable: "cursor",
                         mcpSetupHint: "Add wren-mcp under Cursor Settings → MCP"),
        CLITransportSpec(id: "opencode", displayName: "OpenCode", executable: "opencode",
                         mcpSetupHint: "Add wren-mcp under mcp.wren.command in opencode.json"),
        CLITransportSpec(id: "gemini", displayName: "Gemini CLI", executable: "gemini",
                         mcpSetupHint: "Add wren-mcp under mcpServers in ~/.gemini/settings.json"),
    ]
}
