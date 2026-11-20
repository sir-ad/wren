// MeetilyRecorder — Meetily 0.5 has no "record calls automatically" setting and no URL scheme, but
// its menu-bar icon has Start Recording / Stop Recording. When Jarvis detects a call (Teams, Zoom,
// Meet…) that's still going after 20 s, it presses Start Recording through Accessibility (which
// Jarvis already has, so there's no new permission prompt). When the call ends it presses Stop, but only
// if Jarvis started that recording; a recording you started yourself is left alone.
// Menu: "Auto-record calls in Meetily".

import AppKit

enum MeetilyRecorder {
    static let bundleID = "com.meetily.ai"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "meetily.autorecord") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "meetily.autorecord") }
    }
    private static let queue = DispatchQueue(label: "jarvis.meetily")
    /// Persisted so a restart mid-call doesn't orphan the recording (or mistake it for a new meeting).
    private(set) static var startedByJarvis: Bool {
        get { UserDefaults.standard.bool(forKey: "meetily.startedByJarvis") }
        set { UserDefaults.standard.set(newValue, forKey: "meetily.startedByJarvis") }
    }

    /// Call when a call has been on for a moment. Launches Meetily quietly if needed.
    static func startIfNeeded() {
        guard enabled else { return }
        queue.async {
            if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                    jarvisLog("meetily: not installed"); return
                }
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = false
                NSWorkspace.shared.openApplication(at: url, configuration: cfg)
                Thread.sleep(forTimeInterval: 10)   // let its tray icon appear
            }
            switch press("Start Recording", otherwise: "Stop Recording") {
            case .pressed: startedByJarvis = true; jarvisLog("meetily: recording started automatically")
            case .alreadyInState: jarvisLog("meetily: already recording")
            case .notFound: jarvisLog("meetily: couldn't find its menu-bar Start Recording item")
            }
        }
    }

    /// Call when the call has ended. The flag is cleared only once Meetily has actually stopped, and a miss is
    /// retried (5 s, 30 s, 2 min, 5 min) so one failed menu read can't leave a recording running for hours.
    /// `callOn` is checked before each try: if a new call has started, the recording is that call's now.
    static func stopIfStartedByJarvis(callOn: @escaping () -> Bool = { false }, attempt: Int = 0) {
        let delays: [TimeInterval] = [0, 5, 30, 120, 300]
        queue.asyncAfter(deadline: .now() + delays[min(attempt, delays.count - 1)]) {
            guard startedByJarvis else { return }
            if attempt > 0 && DispatchQueue.main.sync(execute: callOn) { jarvisLog("meetily: a new call started; recording kept"); return }
            if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
                startedByJarvis = false; jarvisLog("meetily: not running, nothing to stop"); return
            }
            switch press("Stop Recording", otherwise: "Start Recording") {
            case .pressed: startedByJarvis = false; jarvisLog("meetily: recording stopped (call ended)")
            case .alreadyInState: startedByJarvis = false; jarvisLog("meetily: recording was already stopped")
            case .notFound:
                if attempt + 1 < delays.count {
                    jarvisLog("meetily: couldn't find Stop Recording (try \(attempt + 1)); retrying")
                    stopIfStartedByJarvis(callOn: callOn, attempt: attempt + 1)
                } else {
                    jarvisLog("meetily: couldn't find Stop Recording after \(delays.count) tries; will retry on next launch")
                }
            }
        }
    }

    /// Menu titles carry symbols ("⏹ Stop Recording", "⏸ Pause Recording"): compare letters only.
    private static func norm(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.letters.contains($0) || $0 == " " })
            .split(separator: " ").joined(separator: " ")
    }

    enum Result { case pressed, alreadyInState, notFound }

    /// Opens Meetily's status-item menu, presses `title` if it's there, otherwise closes the menu.
    private static func press(_ title: String, otherwise opposite: String) -> Result {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return .notFound }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 1.5)
        guard let extras: AXUIElement = ContextReader.copy(ax, kAXExtrasMenuBarAttribute),
              let items: [AXUIElement] = ContextReader.copy(extras, kAXChildrenAttribute) else { return .notFound }
        for item in items {
            func menuItems() -> [AXUIElement] {
                guard let kids: [AXUIElement] = ContextReader.copy(item, kAXChildrenAttribute),
                      let menu = kids.first,
                      let entries: [AXUIElement] = ContextReader.copy(menu, kAXChildrenAttribute) else { return [] }
                return entries
            }
            AXUIElementPerformAction(item, kAXPressAction as CFString)   // open the menu
            var entries: [AXUIElement] = []
            for _ in 0..<10 {   // up to 1 s for the menu to populate
                entries = menuItems()
                if !entries.isEmpty { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            let titled = entries.map { ($0, (ContextReader.copy($0, kAXTitleAttribute) as String?) ?? "") }
            if let hit = titled.first(where: { norm($0.1) == norm(title) }),
               AXUIElementPerformAction(hit.0, kAXPressAction as CFString) == .success {
                return .pressed
            }
            let wasOpposite = titled.contains { norm($0.1) == norm(opposite) }
            if let menu: [AXUIElement] = ContextReader.copy(item, kAXChildrenAttribute), let m = menu.first {
                AXUIElementPerformAction(m, kAXCancelAction as CFString)   // close it again
            }
            if wasOpposite { return .alreadyInState }
        }
        return .notFound
    }
}
