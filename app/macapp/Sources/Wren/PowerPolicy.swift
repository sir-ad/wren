// PowerPolicy: how much Wren may spend right now, from the power source, Low Power Mode, heat and the display.
//
//   full   on the charger (and not hot)
//   saver  on battery: nothing is pre-warmed "just in case" (models and Claude start when you ask)
//   low    battery under 20%, Low Power Mode, or the Mac is hot: the wake word pauses (push-to-talk still
//          works), background jobs wait
//   off    the display is asleep: the mic is released
//
// Event-driven: IOKit's power-source notification, NSProcessInfo's power-state and thermal notifications, and
// NSWorkspace's display sleep/wake. DESIGN.md → Budgets: "skip on battery < 20%; Low Power Mode pauses…".

import AppKit
import IOKit.ps

final class PowerPolicy {
    static let shared = PowerPolicy()

    enum Tier: Int, Comparable {
        case full, saver, low, off
        static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
        var label: String { ["on power", "on battery", "battery saver", "display asleep"][rawValue] }
    }

    private(set) var tier: Tier = .full
    private(set) var onBattery = false
    private(set) var percent = 100
    private(set) var reason = ""
    var onChange: (Tier) -> Void = { _ in }
    private var displayAsleep = false
    private var source: CFRunLoopSource?

    func start() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<PowerPolicy>.fromOpaque(ctx).takeUnretainedValue().evaluate()
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            source = src
        }
        let nc = NotificationCenter.default
        for n in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.evaluate() }
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.displayAsleep = true; self?.evaluate()
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.displayAsleep = false; self?.evaluate()
        }
        evaluate()
    }

    /// True when it's worth warming something up before it's asked for.
    var mayPrewarm: Bool { tier == .full }
    /// Background jobs (news, radar, scans) may run.
    var mayRunJobs: Bool { tier < .low }

    func evaluate() {
        if !Thread.isMainThread { DispatchQueue.main.async { self.evaluate() }; return }
        readBattery()
        let lpm = ProcessInfo.processInfo.isLowPowerModeEnabled
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let t: Tier
        if displayAsleep { t = .off; reason = "display asleep" }
        else if lpm { t = .low; reason = "Low Power Mode" }
        else if hot { t = .low; reason = "the Mac is hot" }
        else if onBattery && percent < 20 { t = .low; reason = "battery at \(percent)%" }
        else if onBattery { t = .saver; reason = "on battery (\(percent)%)" }
        else { t = .full; reason = "on power" }
        guard t != tier else { return }
        wrenLog("power: \(t.label) (\(reason))")
        tier = t
        onChange(t)
    }

    private func readBattery() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        onBattery = type == kIOPSBatteryPowerValue
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            percent = cur * 100 / max
        }
    }
}
