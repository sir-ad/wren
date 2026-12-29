// ControlServer: AF_UNIX JSON-RPC listener inside Wren.app (~/.wren/state/control.sock, 0600).
//
// Lets bin/wren-mcp (and therefore Claude Code, Codex, Cursor, OpenCode, Gemini CLI, etc.)
// call WrenControl while inheriting Wren.app's granted Accessibility + Screen Recording permissions
// and passing every mutating action through SafetyGate.

import Darwin
import Foundation

final class ControlServer {
    static let shared = ControlServer()

    static let socketPath = NSString(string: "~/.wren/state/control.sock").expandingTildeInPath
    private let queue = DispatchQueue(label: "wren.control.server", qos: .userInitiated)
    private var serverFD: Int32 = -1
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        queue.async { [weak self] in self?.listenLoop() }
    }

    func stop() {
        running = false
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        unlink(Self.socketPath)
    }

    private func listenLoop() {
        let dir = (Self.socketPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        unlink(Self.socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { wrenLog("control-server: socket() failed"); return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(Self.socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            wrenLog("control-server: socket path too long")
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, addrLen) }
        }
        guard bound == 0 else {
            close(fd)
            wrenLog("control-server: bind() failed")
            return
        }
        chmod(Self.socketPath, 0o600)
        guard listen(fd, 16) == 0 else {
            close(fd)
            wrenLog("control-server: listen() failed")
            return
        }
        serverFD = fd
        wrenLog("control-server: listening on \(Self.socketPath)")

        while running {
            let client = accept(fd, nil, nil)
            if client < 0 { continue }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handle(client)
            }
        }
    }

    private func handle(_ fd: Int32) {
        defer { close(fd) }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while data.count < 2 * 1024 * 1024 {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
            if data.contains(0x0A) { break }
        }
        guard let line = data.split(separator: 0x0A, maxSplits: 1).first,
              let req = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let method = req["method"] as? String else {
            writeJSON(fd, ["error": "Invalid JSON-RPC request"])
            return
        }
        let params = req["params"] as? [String: Any] ?? [:]
        writeJSON(fd, dispatch(method: method, params: params))
    }

    func dispatch(method: String, params: [String: Any], killed: Bool = Silence.killed) -> [String: Any] {
        // Off means off for every client: only "are you there?" and "stop" still answer.
        if killed, method != "wren_status", method != "wren_stop" { return ["error": SafetyGate.killedReason] }
        switch method {
        case "wren_status":
            return ["result": ["ok": true, "version": "2.0.0", "private": Privacy.isOff, "sharing": AppHands.sharingActive()]]
        case "wren_stop":
            WrenControl.shared.stop()
            return ["result": ["stopped": true]]
        case "wren_look":
            let r = WrenControl.shared.look(appName: params["app"] as? String,
                                            maxLandmarks: params["max_landmarks"] as? Int ?? 16)
            return ["result": r]
        case "wren_query":
            let r = WrenControl.shared.query(scope: params["scope"] as? String ?? "controls",
                                             appName: params["app"] as? String,
                                             role: params["role"] as? String,
                                             text: params["text"] as? String,
                                             limit: params["limit"] as? Int ?? 20)
            return ["result": r]
        case "wren_screenshot":
            let r = WrenControl.shared.screenshot(appName: params["app"] as? String,
                                                  includeOCR: params["ocr"] as? Bool ?? false,
                                                  maxSide: params["max_side"] as? Int ?? 1280)
            return ["result": r]
        case "wren_act":
            let actions = params["actions"] as? [[String: Any]] ?? []
            let mode = params["mode"] as? String ?? "dry_run"
            return ["result": WrenControl.shared.act(actions: actions, modeRaw: mode, isExternalMCP: true)]
        case "wren_skill":
            return ["result": ["ok": true, "skills": [], "note": "Compiled EAM skill store arrives in P4."]]
        case "wren_context":
            return ["result": ["ok": true, "note": "Unified graph.db retrieval arrives in P2."]]
        case "wren_present":
            return ["result": ["ok": true, "kind": params["kind"] as? String ?? "status"]]
        default:
            return ["error": "Unknown method: \(method)"]
        }
    }

    private func writeJSON(_ fd: Int32, _ obj: [String: Any]) {
        guard var bytes = try? JSONSerialization.data(withJSONObject: obj) else { return }
        bytes.append(0x0A)
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = write(fd, base.advanced(by: sent), raw.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}
