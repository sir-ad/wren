// KeepAwake — stop the Mac sleeping while work is happening, and let the notch stop a timed run.
//  • AgentKeepAwake (setting keepAwake.agents, default off): while any coding agent is working or asking, the app
//    runs its own `caffeinate -i -w <our pid>` (the -w makes it exit with the app). It stops 2 min after the last
//    agent goes idle. AgentWatch calls `update(...)` when the sessions change; the only timer is that 2-min grace.
//  • AwakeControl: the notch's "Stop" on a `jarvis-do awake` run. The CLI owns that caffeinate, so this just runs
//    `jarvis-do awake off`, the same path a voice request takes.

import AppKit

final class AgentKeepAwake {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "keepAwake.agents") as? Bool ?? false }
    static let grace: TimeInterval = 120

    private var proc: Process?
    private var idleStop: DispatchWorkItem?
    private var last: [AgentSession] = []

    /// Called whenever the agent sessions change. Cheap: no polling.
    func update(_ sessions: [AgentSession]) {
        last = sessions
        guard Self.enabled else { stop(); return }
        let busy = sessions.contains { $0.state == .working || $0.state == .asking }
        if busy {
            idleStop?.cancel(); idleStop = nil
            if proc == nil { start() }
        } else if proc != nil, idleStop == nil {
            let w = DispatchWorkItem { [weak self] in self?.stop() }
            idleStop = w
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.grace, execute: w)
        }
    }

    /// Called when the setting changes.
    func reload() { update(last) }

    private func start() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        p.arguments = ["-i", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        p.terminationHandler = { [weak self] done in
            DispatchQueue.main.async { if self?.proc === done { self?.proc = nil } }
        }
        do {
            try p.run()
            proc = p
            jarvisLog("keep awake: on (an agent is busy)")
        } catch {
            jarvisLog("keep awake: could not start (\(error.localizedDescription))")
        }
    }

    private func stop() {
        idleStop?.cancel(); idleStop = nil
        guard let p = proc else { return }
        proc = nil
        p.terminate()
        jarvisLog("keep awake: off (no agent busy for 2 min)")
    }
}

enum AwakeControl {
    /// Stop a timed or open `jarvis-do awake` run. The live item goes with it (the CLI removes it).
    static func stop() {
        let tool = NSString(string: "~/.local/bin/jarvis-do").expandingTildeInPath
        jarvisLog("keep awake: stop from the notch")
        DispatchQueue.global(qos: .userInitiated).async { _ = runProcess(tool, ["awake", "off"], timeout: 10) }
    }
}
