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

/// Thin HTTP streaming client for any OpenAI-compatible Chat Completions endpoint
/// (OpenAI, OpenRouter, Ollama, LM Studio, vLLM, Groq, DeepSeek). Zero vendor SDKs.
final class OpenAICompatibleTransport: AgentTransport {
    let id: String
    let displayName: String
    let endpoint: URL
    private let apiKey: () -> String?
    private var task: URLSessionDataTask?
    private let lock = NSLock()

    init(id: String, displayName: String, endpoint: URL, apiKey: @escaping () -> String? = { nil }) {
        self.id = id
        self.displayName = displayName
        self.endpoint = endpoint
        self.apiKey = apiKey
    }

    func send(messages: [TransportMessage], model: String?, maxTokens: Int, onEvent: @escaping (TransportEvent) -> Void) {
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

        let t = URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            self?.lock.lock(); self?.task = nil; self?.lock.unlock()
            if let error {
                onEvent(.failed(error.localizedDescription))
                return
            }
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                onEvent(.failed("\(self?.displayName ?? "Provider") returned HTTP \(http.statusCode)."))
                return
            }
            guard let data, let text = String(data: data, encoding: .utf8) else {
                onEvent(.failed("Empty response from \(self?.displayName ?? "provider")."))
                return
            }
            var full = ""
            for line in text.split(separator: "\n") {
                let s = line.trimmingCharacters(in: .whitespaces)
                guard s.hasPrefix("data:") else { continue }
                let payload = s.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let d = payload.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      let choices = obj["choices"] as? [[String: Any]],
                      let delta = choices.first?["delta"] as? [String: Any],
                      let chunk = delta["content"] as? String, !chunk.isEmpty else { continue }
                full += chunk
                onEvent(.textDelta(chunk))
            }
            onEvent(.done(fullText: full, inputTokens: 0, outputTokens: 0))
        }
        lock.lock()
        task = t
        lock.unlock()
        t.resume()
    }

    func cancel() {
        lock.lock()
        task?.cancel()
        task = nil
        lock.unlock()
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
