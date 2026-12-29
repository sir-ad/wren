// SafetyGate: the ONE non-bypassable policy gate for every macOS control path in Wren.
//
// Voice, Notch UI, wren-act, WrenControl, ControlServer, and external MCP clients all call
// SafetyGate.evaluate(...) before touching the screen, mouse, keyboard, or clipboard.
// Destructive / outward actions freeze in `.review(reason:)` — only a physical user action in
// Wren's UI (never an MCP tool call or synthetic CGEvent) may approve them.

import AppKit
import Carbon
import Darwin
import Foundation

enum ControlMode: String, Codable {
    case dryRun = "dry_run"
    case guide
    case background
    case drive

    var canMutate: Bool { self == .background || self == .drive }
}

enum SafetyVerdict: Equatable {
    case allow
    case review(reason: String)
    case deny(reason: String)

    var name: String {
        switch self {
        case .allow: return "allow"
        case .review: return "review"
        case .deny: return "deny"
        }
    }
}

struct SafetyRequest {
    let op: String
    let targetLabel: String
    let text: String
    let bundleID: String
    let url: String
    let mode: ControlMode
    let isExternalMCP: Bool
    let isPasswordField: Bool
    let allowShare: Bool
}

enum SafetyGate {
    /// Canonical union of sensitive bundle prefixes across ContextReader, AppHands, and ScreenPointer.
    static let sensitiveBundles: [String] = [
        "com.1password",
        "com.agilebits",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.bitwarden",
        "com.lastpass",
        "com.dashlane",
        "org.keepassxc",
    ]

    /// Settings panes and vault apps where automated mutation is refused.
    static let writeBlockedBundles: [String] = [
        "com.apple.systempreferences",
    ]

    static let killedReason = "Wren is off (kill switch)."
    private static let clickOps: Set<String> = ["click", "double_click", "right_click"]
    private static let selfBundle = "io.github.sir-ad.wren"

    static func isSensitiveBundle(_ bundleID: String) -> Bool {
        sensitiveBundles.contains(where: { bundleID.hasPrefix($0) })
    }

    static func isRisky(_ label: String) -> Bool {
        AppHands.isRisky(label)
    }

    static func looksSecret(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let pattern = #"(?i)\b(password|passcode|passphrase|pin|otp|cvv|api[ _-]?key|secret|token)\b\s*(is|was|:|=)|\bsk-[a-z0-9_-]{16,}|\b(?:\d[ -]?){13,16}\b"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Settings → "Let other apps control this Mac". Read here, in the app: a client's own flags don't count.
    static let externalLiveKey = "control.externalLive"

    /// What the Mac is doing right now, passed in so `--control-selftest` can check every rule.
    struct Conditions {
        var killed = false
        var locked = false
        var sharing = false
        var offRecord = false
        var secureInput = false
        var externalLive = false

        static var current: Conditions {
            Conditions(killed: Silence.killed, locked: AppHands.screenLocked(), sharing: AppHands.sharingActive(),
                       offRecord: Privacy.isOff, secureInput: IsSecureEventInputEnabled(),
                       externalLive: UserDefaults.standard.bool(forKey: externalLiveKey))
        }
    }

    static func evaluate(_ req: SafetyRequest, _ now: Conditions = .current) -> SafetyVerdict {
        if now.killed {
            return .deny(reason: killedReason)
        }
        if now.locked {
            return .deny(reason: "Your Mac is locked.")
        }
        if req.mode == .dryRun || req.mode == .guide {
            if ["click", "double_click", "right_click", "type", "set_value", "press", "scroll", "drag", "menu", "open", "draft_mail"].contains(req.op) {
                return .allow   // executor simulates / points only in dry_run and guide
            }
        }
        if req.isExternalMCP && req.mode.canMutate && req.op != "screenshot" && !now.externalLive {
            return .deny(reason: "Other apps can't act on this Mac. You can allow it in Wren's Settings: Let other apps control this Mac.")
        }
        if !req.allowShare && now.sharing && req.mode.canMutate {
            return .deny(reason: "You're sharing your screen, so Wren won't act on screen.")
        }
        if now.offRecord && req.op == "screenshot" {
            return .deny(reason: "Wren is in private (off-the-record) mode.")
        }
        if req.bundleID == selfBundle && req.mode.canMutate {
            return .deny(reason: "Wren won't operate its own window.")
        }
        if isSensitiveBundle(req.bundleID) {
            return .deny(reason: "That's a password manager. Wren won't read or touch it.")
        }
        if req.isPasswordField || (req.op == "type" && now.secureInput) {
            return .deny(reason: "A password field has focus. Wren won't read or type there.")
        }
        if req.op == "screenshot" && isSensitiveBundle(req.bundleID) {
            return .deny(reason: "Sensitive app excluded from screenshots.")
        }
        if !req.text.isEmpty && looksSecret(req.text) && req.mode.canMutate {
            return .deny(reason: "That text looks like a secret or card number.")
        }
        if req.op == "open" && !req.url.isEmpty {
            let lower = req.url.lowercased()
            if !(lower.hasPrefix("https://") || lower.hasPrefix("http://")) {
                return .deny(reason: "Only http(s) links may be opened.")
            }
        }
        if req.mode.canMutate {
            if writeBlockedBundles.contains(where: { req.bundleID.hasPrefix($0) }) && req.isExternalMCP {
                return .review(reason: "External agent requested a change in System Settings.")
            }
            if req.op == "draft_mail" {
                return .review(reason: "Confirm creating a Mail draft (Wren never sends mail).")
            }
            if clickOps.contains(req.op) && req.targetLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .review(reason: "That control has no name, so Wren can't tell what it does.")
            }
            if !req.targetLabel.isEmpty && isRisky(req.targetLabel) {
                return .review(reason: "'\(req.targetLabel)' looks destructive or outward-facing.")
            }
            if req.op == "press" && req.text.lowercased().contains("return") && req.isExternalMCP {
                return .review(reason: "Confirm pressing Return from an external agent.")
            }
        }
        return .allow
    }
}

/// Tracks active child process groups spawned for control/plans so the kill switch terminates them immediately.
final class ProcessRegistry {
    static let shared = ProcessRegistry()
    private let lock = NSLock()
    private var pgids: Set<pid_t> = []

    func register(_ pid: pid_t) {
        guard pid > 1 else { return }
        lock.lock()
        pgids.insert(pid)
        lock.unlock()
    }

    func unregister(_ pid: pid_t) {
        lock.lock()
        pgids.remove(pid)
        lock.unlock()
    }

    func killAll() {
        lock.lock()
        let copy = pgids
        pgids.removeAll()
        lock.unlock()
        for pid in copy {
            _ = kill(-pid, SIGKILL)
            _ = kill(pid, SIGKILL)
        }
    }
}

/// Detects double-Escape within 1.0 s for the instant hardware kill switch.
final class DoubleEscapeDetector {
    private var lastEsc: TimeInterval = 0
    private let window: TimeInterval

    init(window: TimeInterval = 1.0) { self.window = window }

    /// Returns true on the second Escape press within `window`.
    func pressed(at now: TimeInterval = Date().timeIntervalSinceReferenceDate) -> Bool {
        if lastEsc > 0 && (now - lastEsc) <= window {
            lastEsc = 0
            return true
        }
        lastEsc = now
        return false
    }
}
