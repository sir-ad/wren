// PermissionCenter — every macOS permission Jarvis needs, checked without prompting and granted in
// one sitting ("Grant everything"), so nothing asks mid-task later.
//
// macOS only lets the user grant these; no app can grant itself. What Jarvis can do is ask for all of
// them once, together, while you're at the Mac. Everything Jarvis runs (Claude, jarvis-do, jarvis-show,
// osascript, Peekaboo) runs as a child of ClaudeVoice, so a grant here covers all of them.
//
//   Microphone · Accessibility · Screen recording   (live captions need no extra grant)
//   Automation: System Events, Finder, Notes, Reminders, Music, Numbers, Pages, Keynote, Chrome, Outlook, Teams

import AppKit
import AVFoundation
import Speech
import SwiftUI

final class PermissionCenter: ObservableObject {
    static let shared = PermissionCenter()

    enum Status: Equatable { case granted, denied, notAsked, notInstalled, unknown }
    struct Item: Identifiable, Equatable {
        let id: String
        let name: String
        let why: String
        let symbol: String
        var status: Status = .unknown
        var bundleID: String?          // automation targets
    }

    @Published var items: [Item] = []
    @Published var busy = false
    @Published var progress = ""
    private var window: NSWindow?

    static let automationTargets: [(String, String, String)] = [
        ("com.apple.systemevents", "System Events", "keyboard shortcuts, windows, Wi-Fi and dark mode"),
        ("com.apple.finder", "Finder", "showing and tidying files"),
        ("com.apple.Notes", "Notes", "notes you dictate and answers you keep"),
        ("com.apple.reminders", "Reminders", "\u{201C}remind me at five\u{201D}"),
        ("com.apple.Music", "Music", "play, pause and skip"),
        ("com.apple.iWork.Numbers", "Numbers", "\u{201C}put that in Numbers\u{201D}"),
        ("com.apple.iWork.Pages", "Pages", "documents from answers"),
        ("com.apple.iWork.Keynote", "Keynote", "\u{201C}make it a deck\u{201D}"),
        ("com.google.Chrome", "Google Chrome", "reading and opening tabs"),
        ("com.microsoft.Outlook", "Microsoft Outlook", "mail and calendar on your Mac"),
        ("com.microsoft.teams2", "Microsoft Teams", "joining calls and chats"),
    ]

    var missing: Int { items.filter { $0.status == .denied || $0.status == .notAsked || $0.status == .unknown }.count }

    // MARK: Checking (never prompts)

    func refresh() {
        var list: [Item] = [
            Item(id: "mic", name: "Microphone", why: "hearing \u{201C}Hey Jarvis\u{201D} and you", symbol: "mic.fill"),
            Item(id: "ax", name: "Accessibility", why: "typing dictation and clicking for you", symbol: "accessibility"),
            Item(id: "screen", name: "Screen recording", why: "seeing what's on screen when you ask", symbol: "rectangle.dashed.badge.record"),
        ]
        list[0].status = { switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted; case .notDetermined: return .notAsked; default: return .denied } }()
        list[1].status = AXIsProcessTrusted() ? .granted : .denied
        list[2].status = CGPreflightScreenCaptureAccess() ? .granted : .notAsked
        for (bid, name, why) in Self.automationTargets {
            var it = Item(id: bid, name: name, why: why, symbol: "gearshape.2", bundleID: bid)
            it.status = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) == nil ? .notInstalled : Self.automation(bid, ask: false)
            list.append(it)
        }
        DispatchQueue.main.async { self.items = list }
    }

    /// AEDeterminePermissionToAutomateTarget: granted / denied / not yet asked. The target must be running
    /// to ask, so `ask` launches it hidden first (and quits it again if Jarvis launched it).
    static func automation(_ bundleID: String, ask: Bool) -> Status {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        var launched: NSRunningApplication?
        if ask, NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            cfg.hides = true
            cfg.addsToRecentItems = false
            let sem = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, _ in launched = app; sem.signal() }
            _ = sem.wait(timeout: .now() + 15)
            Thread.sleep(forTimeInterval: 3)
        }
        var err: OSStatus = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask)
        if ask {
            // macOS can answer "granted" for an app that has only just launched without ever showing the
            // prompt. Check again without asking; if it's still undecided, send the app a harmless event
            // (its name), which reliably brings up the real prompt, then check once more.
            err = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
            if err != OSStatus(0) && err != OSStatus(-1743) {
                // osascript runs as Jarvis's child, so macOS asks on Jarvis's behalf; it waits for your answer.
                _ = runProcess("/usr/bin/osascript", ["-e", "tell application id \"\(bundleID)\" to get name"], timeout: 120)
                err = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
            }
        }
        if let launched { launched.terminate() }
        let key = "automation.granted." + bundleID
        switch Int(err) {
        case Int(noErr): UserDefaults.standard.set(true, forKey: key); return .granted
        case -1743: UserDefaults.standard.set(false, forKey: key); return .denied   // errAEEventNotPermitted
        case -1744: return .notAsked                   // errAEEventWouldRequireUserConsent
        case -600:                                     // not running: macOS can't say; use what we last saw
            return UserDefaults.standard.bool(forKey: key) ? .granted : .notAsked
        default: return .unknown
        }
    }

    // MARK: Granting

    /// Ask for everything not yet granted, one after another (each macOS dialog waits for you).
    func grantAll() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            func step(_ s: String) { DispatchQueue.main.async { self.progress = s } }
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                step("Microphone…")
                let sem = DispatchSemaphore(value: 0)
                AVCaptureDevice.requestAccess(for: .audio) { _ in sem.signal() }
                sem.wait()
            }
            if !AXIsProcessTrusted() {
                step("Accessibility…")
                DispatchQueue.main.sync {
                    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                }
            }
            if !CGPreflightScreenCaptureAccess() {
                step("Screen recording…")
                _ = CGRequestScreenCaptureAccess()
            }
            for (bid, name, _) in Self.automationTargets where NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) != nil {
                if Self.automation(bid, ask: false) == .granted { continue }
                step("Allow Jarvis to control \(name)…")
                let r = Self.automation(bid, ask: true)
                jarvisLog("permissions: automation \(name) → \(r)")
            }
            step("")
            self.refresh()
            DispatchQueue.main.async {
                self.busy = false
                jarvisLog("permissions: \(self.missing) still missing after grant-all")
            }
        }
    }

    /// Denied ones can only be changed in System Settings.
    func openSettings(for item: Item) {
        let anchor: String
        switch item.id {
        case "mic": anchor = "Privacy_Microphone"
        case "speech": anchor = "Privacy_SpeechRecognition"
        case "ax": anchor = "Privacy_Accessibility"
        case "screen": anchor = "Privacy_ScreenCapture"
        default: anchor = "Privacy_Automation"
        }
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(u) }
    }

    // MARK: Window

    func open() {
        refresh()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 900),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.backgroundColor = .black
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: PermissionView(center: self))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct PermissionView: View {
    @ObservedObject var center: PermissionCenter
    private let ion = Color(red: 0.42, green: 0.84, blue: 1.0)
    private let mint = Color(red: 0.45, green: 0.90, blue: 0.62)
    private let amber = Color(red: 1.0, green: 0.74, blue: 0.30)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("JARVIS").font(.system(size: 11, weight: .bold)).tracking(3.4).foregroundColor(ion)
                Rectangle().fill(ion.opacity(0.3)).frame(width: 22, height: 1)
                Text("Permissions").font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.7))
            }.padding(.top, 8)
            Text(center.missing == 0 ? "All set. Jarvis can act without asking." :
                    "Grant these once and Jarvis won't ask again mid-task.")
                .font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
            Text("macOS asks you for each one; no app can grant itself. Everything Jarvis runs uses these grants.")
                .font(.system(size: 12)).foregroundColor(.white.opacity(0.6))
            VStack(spacing: 5) {
                    ForEach(center.items) { it in
                        HStack(spacing: 10) {
                            rowIcon(it)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(it.name).font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.9))
                                Text(it.why).font(.system(size: 11)).foregroundColor(.white.opacity(0.58))
                            }
                            .accessibilityElement(children: .combine)
                            Spacer()
                            badge(it)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
                    }
            }
            Spacer(minLength: 0)
            HStack {
                if center.busy {
                    ProgressView().controlSize(.small)
                    Text(center.progress).font(.system(size: 12)).foregroundColor(.white.opacity(0.6))
                }
                Spacer()
                Button("Check again") { center.refresh() }.buttonStyle(.plain).foregroundColor(.white.opacity(0.6))
                Button { center.grantAll() } label: {
                    Text(center.busy ? "Asking…" : center.missing == 0 ? "All granted" : "Grant the \(center.missing) left")
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(center.missing == 0 ? .white.opacity(0.55) : .black)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Capsule().fill(center.missing == 0 ? Color.white.opacity(0.08) : ion))
                }.buttonStyle(.plain).disabled(center.busy || center.missing == 0)
            }
        }
        .padding(22)
        .frame(width: 560, height: 900)
        .background(Color.black)
    }

    /// The app's own icon for automation targets (recognised at a glance), else the grant's symbol.
    @ViewBuilder private func rowIcon(_ it: PermissionCenter.Item) -> some View {
        if let bid = it.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().interpolation(.high)
                .frame(width: 22, height: 22).accessibilityHidden(true)
        } else {
            Image(systemName: it.symbol).frame(width: 22).foregroundColor(ion.opacity(0.8)).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func badge(_ it: PermissionCenter.Item) -> some View {
        switch it.status {
        case .granted: Label("Allowed", systemImage: "checkmark.circle.fill").font(.system(size: 11, weight: .semibold)).foregroundColor(mint)
        case .notInstalled: Text("Not installed").font(.system(size: 11)).foregroundColor(.white.opacity(0.5))
        case .denied:
            Button("Open Settings") { center.openSettings(for: it) }.buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold)).foregroundColor(amber)
        default: Text("Not asked yet").font(.system(size: 11, weight: .medium)).foregroundColor(amber.opacity(0.85))
        }
    }
}
