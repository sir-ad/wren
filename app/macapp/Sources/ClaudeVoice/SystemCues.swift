// SystemCues — everyday Mac events that light the notch edge for a moment (LightCue):
//  • ⌘C pressed            → .copied   (keyCode 8 + command only; the clipboard is never read)
//  • a screenshot is saved → .captured (Spotlight query for kMDItemIsScreenCapture, scoped to the screenshots folder)
//  • charger plugged in    → .charging (IOKit power-source notification; fires only on the change to AC)
// All event-driven: a global key monitor, a metadata query's live updates, an IOPS run-loop source. No timers.
// Each switch is a setting in the Notch & Visuals section; `reload()` starts or stops each piece at once.

import AppKit
import IOKit.ps

final class SystemCues {
    static var copyOn: Bool { UserDefaults.standard.object(forKey: "cues.copy") as? Bool ?? false }
    static var captureOn: Bool { UserDefaults.standard.object(forKey: "cues.screenshot") as? Bool ?? true }
    static var chargeOn: Bool { UserDefaults.standard.object(forKey: "cues.charging") as? Bool ?? true }

    private weak var model: NotchModel?
    private var keyMonitors: [Any] = []
    private var query: NSMetadataQuery?
    private var queryObservers: [NSObjectProtocol] = []
    private var knownShots = Set<String>()
    private var shotsGathered = false
    private var powerSource: CFRunLoopSource?
    private var onAC: Bool?

    func start(model: NotchModel) {
        self.model = model
        reload()
    }

    deinit {
        // Tear everything down so no run-loop source or monitor outlives us (the power callback holds an unretained pointer).
        keyMonitors.forEach { NSEvent.removeMonitor($0) }
        query?.stop()
        queryObservers.forEach { NotificationCenter.default.removeObserver($0) }
        if let src = powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode) }
    }

    /// Start or stop each cue to match its setting. Safe to call any time.
    func reload() {
        setCopy(Self.copyOn)
        setCapture(Self.captureOn)
        setCharging(Self.chargeOn)
    }

    // MARK: ⌘C

    private func setCopy(_ on: Bool) {
        if on, keyMonitors.isEmpty {
            let handler: (NSEvent) -> Void = { [weak self] e in self?.keyDown(e) }
            if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler) { keyMonitors.append(g) }
            if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { handler($0); return $0 }) { keyMonitors.append(l) }
        } else if !on, !keyMonitors.isEmpty {
            keyMonitors.forEach { NSEvent.removeMonitor($0) }
            keyMonitors.removeAll()
        }
    }

    private func keyDown(_ e: NSEvent) {
        // Only the bare ⌘C: keyCode 8 ("c") with command as the sole modifier, and not a held key repeat.
        guard !e.isARepeat else { return }
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods == .command else { return }
        guard e.charactersIgnoringModifiers == "c" else { return }   // layout-aware: "c" on any keyboard, not keyCode 8
        jarvisLog("cue: copied")
        model?.fire(.copied)
    }

    // MARK: Screenshots

    /// The folder screenshots are saved to (com.apple.screencapture `location`), Desktop by default.
    private static var shotsFolder: String {
        let custom = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") ?? ""
        let path = custom.isEmpty ? "~/Desktop" : custom
        return NSString(string: path).expandingTildeInPath
    }

    private func setCapture(_ on: Bool) {
        // Screenshot folder can change in Settings: restart the query when it no longer matches.
        if on, let q = query, (q.searchScopes.first as? String) != Self.shotsFolder { setCapture(false) }
        if on, query == nil {
            let q = NSMetadataQuery()
            q.predicate = NSPredicate(format: "kMDItemIsScreenCapture == 1")
            q.searchScopes = [Self.shotsFolder]
            let nc = NotificationCenter.default
            queryObservers = [
                nc.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { [weak self] _ in
                    self?.shotsChanged(initial: true)
                },
                nc.addObserver(forName: .NSMetadataQueryDidUpdate, object: q, queue: .main) { [weak self] _ in
                    self?.shotsChanged(initial: false)
                },
            ]
            query = q
            shotsGathered = false
            knownShots.removeAll()
            q.start()                                // on the main thread; it reports through the notifications above
        } else if !on, let q = query {
            q.stop()
            queryObservers.forEach { NotificationCenter.default.removeObserver($0) }
            queryObservers.removeAll()
            query = nil
        }
    }

    /// The first gather only records what already exists. After that, a screenshot path we haven't seen lights the notch once.
    private func shotsChanged(initial: Bool) {
        guard let q = query else { return }
        q.disableUpdates()
        defer { q.enableUpdates() }
        let paths = Set(q.results.compactMap { ($0 as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String })
        let fresh = paths.subtracting(knownShots)
        knownShots.formUnion(paths)
        if initial || !shotsGathered { shotsGathered = true; return }
        guard !fresh.isEmpty else { return }
        jarvisLog("cue: captured (\(fresh.count) new)")
        model?.fire(.captured)
    }

    // MARK: Charger

    private func setCharging(_ on: Bool) {
        if on, powerSource == nil {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            let cb: IOPowerSourceCallbackType = { ctx in
                guard let ctx else { return }
                Unmanaged<SystemCues>.fromOpaque(ctx).takeUnretainedValue().powerChanged()
            }
            guard let src = IOPSNotificationCreateRunLoopSource(cb, ctx)?.takeRetainedValue() else { return }
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSource = src
            onAC = Self.pluggedIn()                  // record the starting state; no cue for it
        } else if !on, let src = powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSource = nil
            onAC = nil
        }
    }

    private func powerChanged() {
        let now = Self.pluggedIn()
        defer { onAC = now }
        // Only the move from battery to the charger lights the notch, not every battery-percentage tick.
        guard onAC == false, now else { return }
        jarvisLog("cue: charging")
        model?.fire(.charging)
    }

    private static func pluggedIn() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        return type == kIOPMACPowerKey as String
    }
}
