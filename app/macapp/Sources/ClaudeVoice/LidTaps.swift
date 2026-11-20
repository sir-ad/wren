// LidTaps — tap the lid (or chassis) to control Jarvis, using the MacBook's hidden motion sensor.
// Ideas from open-source projects: LidTap (zones trained on your own taps), spank (hit detection),
// and olvvier/apple-silicon-accelerometer (how to wake and decode the sensor). No code is copied.
//
// • The IMU (Bosch BMI286 behind the Sensor Processing Unit) is read at ~500 Hz via IOKit HID on its
//   own thread, as a normal user (no sudo). About 0.5–1% of one core. No camera, no microphone.
// • Taps: the gravity-removed acceleration spikes well above a rolling noise floor. Ignored right
//   after a key press, click or scroll, and while the lid or laptop is being moved.
// • Double tap → summon Jarvis. Triple firm knock → privacy (mic muted + Jarvis hidden; again to undo).
// • After a one-minute training ("Train Lid Taps…"), single taps on the four lid corners do things:
//   top-left ⌥⌘J, top-right dismiss, bottom-left play/pause, bottom-right next track.

import AppKit
import IOKit
import IOKit.hid
import SwiftUI
import simd

// MARK: - Pure detector (testable)

struct IMUSample { var t: Double; var a: SIMD3<Double>; var g: SIMD3<Double> }   // accel in g, gyro in °/s

struct TapEvent: Equatable {
    var t: Double
    var peak: Double
    var features: [Double]      // 6 numbers: signed accel + gyro response, normalised
}

struct TapDetector {
    static var minPeak = 0.045          // g, after gravity removal
    static var floorFactor = 7.0        // peak must clear the noise floor by this much
    private var gravity: SIMD3<Double>?
    private var floor = 0.004
    private var refractoryUntil = 0.0
    private var lastTap: (t: Double, peak: Double) = (-10, 0)
    private var window: [IMUSample] = []
    private var pending: (t: Double, peak: Double)?
    private var motionUntil = 0.0
    private var slowG: SIMD3<Double>?                 // very slow gravity: only real movement shifts it
    private var slowHistory: [(Double, SIMD3<Double>)] = []
    private var spinSince: Double?
    private var lastT: Double?

    /// Returns a tap ~60 ms after its peak (so the response window is complete).
    mutating func feed(_ s: IMUSample, suppressed: Bool) -> TapEvent? { feed(s, isSuppressed: { suppressed }) }

    /// `isSuppressed` is only asked when a tap candidate appears (it may be costly).
    mutating func feed(_ s: IMUSample, isSuppressed: () -> Bool) -> TapEvent? {
        guard let g0 = gravity, let t0 = lastT else { gravity = s.a; lastT = s.t; return nil }
        // Time-based filters, so the detector behaves the same at 100, 200 or 800 Hz.
        let dt = min(0.05, max(0.0005, s.t - t0))
        lastT = s.t
        let g = g0 + (s.a - g0) * min(1, dt / 0.133)          // gravity (fast), removed from the signal
        gravity = g
        // Moving the lid or laptop: the slow gravity trend shifts, or it keeps rotating for 60+ ms.
        // (A knock is too short to do either, so knocks don't silence the knocks after them.)
        let sg = (slowG ?? s.a) + (s.a - (slowG ?? s.a)) * min(1, dt / 0.4)
        slowG = sg
        if s.t - (slowHistory.last?.0 ?? -1) >= 0.025 {          // 40 Hz is plenty for the trend
            slowHistory.append((s.t, sg))
            if slowHistory.count > 12 { slowHistory.removeFirst() }
        }
        if simd_length(s.g) > 25 { spinSince = spinSince ?? s.t } else { spinSince = nil }
        let spinning = spinSince.map { s.t - $0 >= 0.06 } ?? false
        if let old = slowHistory.first, simd_length(sg - old.1) > 0.02 || spinning {
            motionUntil = s.t + 0.5
            pending = nil                                    // that "tap" was the start of a movement
        }
        let d = s.a - g
        let m = simd_length(d)
        window.append(s)
        if window.count > 64 { window.removeFirst(window.count - 48) }     // ~0.15 s at 200–400 Hz

        // Complete a pending tap once 60 ms have passed.
        if let p = pending, s.t - p.t >= 0.06 {
            pending = nil
            return TapEvent(t: p.t, peak: p.peak, features: Self.features(window.filter { $0.t >= p.t - 0.02 && s.t - $0.t <= 0.15 }, gravity: g))
        }
        // A knock makes the lid ring for ~0.3 s; a rebound is weaker than the tap that caused it.
        let rebound = s.t - lastTap.t < 0.3 && m < lastTap.peak * 0.5
        if m > Self.minPeak, m > floor * Self.floorFactor, s.t >= refractoryUntil, s.t >= motionUntil, !rebound, !isSuppressed() {
            refractoryUntil = s.t + 0.15
            lastTap = (s.t, m)
            pending = (s.t, m)
        } else if m < Self.minPeak {
            floor += (m - floor) * min(1, dt / 0.4)          // rolling noise floor (quiet samples only)
        }
        return nil
    }

    /// Signed response per channel (largest-magnitude value), as a unit vector. Accel and gyro are
    /// scaled so each contributes comparably.
    static func features(_ w: [IMUSample], gravity: SIMD3<Double>) -> [Double] {
        func signedMax(_ vals: [Double]) -> Double { vals.max(by: { abs($0) < abs($1) }) ?? 0 }
        let ax = signedMax(w.map { $0.a.x - gravity.x }), ay = signedMax(w.map { $0.a.y - gravity.y })
        let az = signedMax(w.map { $0.a.z - gravity.z })
        let gx = signedMax(w.map { $0.g.x }) / 40, gy = signedMax(w.map { $0.g.y }) / 40, gz = signedMax(w.map { $0.g.z }) / 40
        let v = [ax, ay, az, gx, gy, gz]
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return n > 0 ? v.map { $0 / n } : v
    }
}

/// Groups taps into single / double / triple, waiting long enough to know which.
struct TapSequencer {
    enum Gesture: Equatable { case single(TapEvent), double, triple(firm: Bool) }
    private var taps: [TapEvent] = []

    mutating func tap(_ e: TapEvent) { taps.append(e) }

    /// Call often; returns a gesture once the sequence has ended (450 ms after the last tap).
    mutating func poll(now: Double) -> Gesture? {
        guard let last = taps.last, now - last.t > 0.45 else { return nil }
        defer { taps = [] }
        // Taps must be 160–450 ms apart to belong together (closer is the lid ringing).
        var seq = [taps[0]]
        for t in taps.dropFirst() where t.t - seq.last!.t >= 0.16 && t.t - seq.last!.t <= 0.45 { seq.append(t) }
        switch seq.count {
        case 1: return .single(seq[0])
        case 2: return .double
        default:
            let firm = seq.map(\.peak).min() ?? 0 > TapDetector.minPeak * 2.5
            return .triple(firm: firm)
        }
    }
}

/// Nearest-centroid on the 6-number tap signature, with a confidence margin.
struct ZoneModel: Codable {
    var centroids: [String: [Double]]     // "tl", "tr", "bl", "br"
    var peakMedian: Double

    static func train(_ samples: [String: [[Double]]], peaks: [Double]) -> ZoneModel? {
        var c: [String: [Double]] = [:]
        for (zone, xs) in samples where xs.count >= 3 {
            var mean = [Double](repeating: 0, count: 6)
            for x in xs { for i in 0..<6 { mean[i] += x[i] / Double(xs.count) } }
            let n = sqrt(mean.reduce(0) { $0 + $1 * $1 })
            c[zone] = n > 0 ? mean.map { $0 / n } : mean
        }
        guard c.count == 4 else { return nil }
        let sorted = peaks.sorted()
        return ZoneModel(centroids: c, peakMedian: sorted.isEmpty ? 0.1 : sorted[sorted.count / 2])
    }

    /// The zone, or nil if it isn't clearly one of them.
    func classify(_ f: [Double]) -> String? {
        let scored = centroids.map { (k, c) in (k, zip(c, f).reduce(0) { $0 + $1.0 * $1.1 }) }.sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 > 0.8 else { return nil }
        if scored.count > 1, best.1 - scored[1].1 < 0.08 { return nil }
        return best.0
    }
}

// MARK: - Sensor (IOKit HID on its own thread)

final class MotionSensor {
    var onSample: (IMUSample) -> Void = { _ in }
    private var thread: Thread?
    private var manager: IOHIDManager?
    private var lastAccel = SIMD3<Double>(0, 0, -1)
    private var lastGyro = SIMD3<Double>(0, 0, 0)
    private var usageByDevice: [UnsafeMutableRawPointer: Int] = [:]
    private let buffers = (0..<4).map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: 64) }
    private(set) var running = false

    static var available: Bool {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUHIDDevice"), &it) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(it) }
        var found = false
        var s = IOIteratorNext(it)
        while s != 0 {
            if let page = IORegistryEntryCreateCFProperty(s, "PrimaryUsagePage" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Int, page == 0xFF00,
               let usage = IORegistryEntryCreateCFProperty(s, "PrimaryUsage" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Int, usage == 3 { found = true }
            IOObjectRelease(s); s = IOIteratorNext(it)
        }
        return found
    }

    /// Gyro is only needed for corner zones; without it the sensor costs about half as much.
    func start(intervalMicros: Int = 10000, gyro: Bool) {
        guard !running else { return }
        // The previous sensor thread is still closing: two HID managers would feed one detector.
        if let t = thread, !t.isFinished {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.start(intervalMicros: intervalMicros, gyro: gyro) }
            return
        }
        running = true
        let t = Thread { [weak self] in self?.runLoop(intervalMicros, gyro: gyro) }
        t.name = "jarvis.lidtaps"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
    }

    func stop() { running = false }   // the sensor thread closes the device itself

    private func runLoop(_ interval: Int, gyro: Bool) {
        // Wake the SPU drivers (power on, report, interval). Works as a normal user.
        var it: io_iterator_t = 0
        IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUHIDDriver"), &it)
        var svc = IOIteratorNext(it)
        while svc != 0 {
            for (k, v) in [("SensorPropertyReportingState", 1), ("SensorPropertyPowerState", 1), ("ReportInterval", interval)] {
                IORegistryEntrySetCFProperty(svc, k as CFString, v as CFNumber)
            }
            IOObjectRelease(svc); svc = IOIteratorNext(it)
        }
        IOObjectRelease(it)

        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [[String: Int]] = (gyro ? [3, 9] : [3]).map {
            [kIOHIDVendorIDKey: 0x5ac, kIOHIDProductIDKey: 0x8104, kIOHIDPrimaryUsagePageKey: 0xFF00, kIOHIDPrimaryUsageKey: $0]
        }
        IOHIDManagerSetDeviceMatchingMultiple(m, match as CFArray)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        guard IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            jarvisLog("lid taps: couldn't open the motion sensor"); running = false; return
        }
        manager = m
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        for (i, d) in ((IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>) ?? []).enumerated() where i < buffers.count {
            let usage = IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int ?? 0
            usageByDevice[Unmanaged.passUnretained(d).toOpaque()] = usage
            IOHIDDeviceRegisterInputReportCallback(d, buffers[i], 64, { ctx, _, sender, _, _, report, len in
                guard let ctx, let sender else { return }
                Unmanaged<MotionSensor>.fromOpaque(ctx).takeUnretainedValue().handle(sender, report, len)
            }, ctx)
        }
        jarvisLog("lid taps: motion sensor on")
        while running { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.5)) }
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = nil
        jarvisLog("lid taps: motion sensor off")
    }

    private func handle(_ sender: UnsafeMutableRawPointer, _ report: UnsafeMutablePointer<UInt8>, _ len: CFIndex) {
        guard len >= 18 else { return }
        func i32(_ o: Int) -> Double {
            var v: Int32 = 0
            memcpy(&v, report.advanced(by: o), 4)
            return Double(Int32(littleEndian: v)) / 65536
        }
        let v = SIMD3(i32(6), i32(10), i32(14))
        if usageByDevice[sender] == 9 { lastGyro = v; return }     // gyro: keep latest, emit on accel
        lastAccel = v
        onSample(IMUSample(t: ProcessInfo.processInfo.systemUptime, a: lastAccel, g: lastGyro))
    }
}

// MARK: - Controller

final class LidTaps {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "lidtaps.enabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "lidtaps.enabled") }
    }
    static var zones: ZoneModel? {
        get { (UserDefaults.standard.data(forKey: "lidtaps.zones")).flatMap { try? JSONDecoder().decode(ZoneModel.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "lidtaps.zones") }
    }

    var allowed: () -> Bool = { true }          // summon / zones: not in calls or shares
    var onSummon: () -> Void = {}
    var onZone: (String) -> Void = { _ in }
    var onPrivacy: () -> Void = {}
    var onTrainingTap: ((TapEvent) -> Void)?    // while training, every tap goes here

    private let sensor = MotionSensor()
    private var detector = TapDetector()
    private var sequencer = TapSequencer()
    private var lastPoll = 0.0
    private var lastSummon = Date.distantPast

    func start() {
        guard Self.enabled, MotionSensor.available else {
            if !MotionSensor.available { jarvisLog("lid taps: no motion sensor on this Mac") }
            return
        }
        if let z = Self.zones { TapDetector.minPeak = max(0.035, min(0.12, z.peakMedian * 0.4)) }
        sensor.onSample = { [weak self] s in self?.sample(s) }
        sensor.start(gyro: Self.zones != nil || onTrainingTap != nil)
    }

    func stop() { sensor.stop() }

    func restart() { stop(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.start() } }

    /// Runs on the sensor thread (~500×/s): cheap arithmetic only.
    private func sample(_ s: IMUSample) {
        // Typing, clicking and scrolling shake the chassis: ignore 150 ms after any of them.
        let busy = {
            Date().timeIntervalSince(AmbientTouch.lastKeyAt) < 0.15
                || [CGEventType.keyDown, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .scrollWheel].contains {
                    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < 0.15 }
        }
        if let e = detector.feed(s, isSuppressed: busy) {
            if let train = onTrainingTap { DispatchQueue.main.async { train(e) }; return }
            sequencer.tap(e)
        }
        if s.t - lastPoll > 0.05 {
            lastPoll = s.t
            if let g = sequencer.poll(now: s.t) { DispatchQueue.main.async { self.handle(g) } }
        }
    }

    private func handle(_ g: TapSequencer.Gesture) {
        switch g {
        case .triple(let firm) where firm:
            jarvisLog("lid taps: privacy knock")
            onPrivacy()
        case .double:
            guard allowed(), Date().timeIntervalSince(lastSummon) > 3 else { return }
            lastSummon = Date()
            jarvisLog("lid taps: double tap")
            onSummon()
        case .single(let e):
            guard allowed(), let z = Self.zones?.classify(e.features) else { return }
            jarvisLog("lid taps: \(z)")
            onZone(z)
        default: break
        }
    }
}

// MARK: - Training (one minute: tap each corner five times)

final class LidTapTrainer: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private let model = TrainModel()
    private weak var taps: LidTaps?
    private var samples: [String: [[Double]]] = [:]
    private var peaks: [Double] = []
    static let order = [("tl", "top-left"), ("tr", "top-right"), ("bl", "bottom-left"), ("br", "bottom-right")]

    func begin(_ t: LidTaps) {
        taps = t
        samples = [:]; peaks = []
        model.step = 0; model.count = 0; model.done = false
        TapDetector.minPeak = 0.035      // be generous while learning your taps
        t.onTrainingTap = { [weak self] e in self?.got(e) }
        t.restart()                       // with the gyroscope on, for corner signatures
        if panel == nil {
            let p = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 330),
                                 styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true
            p.isMovableByWindowBackground = true
            p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)   // above the HUD
            p.sharingType = .none
            p.delegate = self
            p.contentView = NSHostingView(rootView: TrainView(model: model, onCancel: { [weak self] in self?.end(save: false) }))
            panel = p
        }
        panel?.center()
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func got(_ e: TapEvent) {
        guard model.step < Self.order.count else { return }
        let zone = Self.order[model.step].0
        samples[zone, default: []].append(e.features)
        peaks.append(e.peak)
        model.count += 1
        if model.count >= 5 {
            model.step += 1; model.count = 0
            if model.step >= Self.order.count { end(save: true) }
        }
    }

    /// The title-bar ✕ must cancel training, or every later tap stays swallowed by it.
    func windowWillClose(_ notification: Notification) {
        if taps?.onTrainingTap != nil { end(save: false) }
    }

    private func end(save: Bool) {
        guard taps?.onTrainingTap != nil else { return }
        taps?.onTrainingTap = nil
        defer { taps?.restart() }         // gyro stays on only if zones were learnt
        if save, let z = ZoneModel.train(samples, peaks: peaks) {
            LidTaps.zones = z
            TapDetector.minPeak = max(0.035, min(0.12, z.peakMedian * 0.4))
            model.done = true
            jarvisLog("lid taps: trained (median tap \(String(format: "%.3f", z.peakMedian)) g)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { self.panel?.orderOut(nil) }
        } else {
            if let z = LidTaps.zones { TapDetector.minPeak = max(0.035, min(0.12, z.peakMedian * 0.4)) } else { TapDetector.minPeak = 0.045 }
            panel?.orderOut(nil)
        }
    }
}

final class TrainModel: ObservableObject {
    @Published var step = 0
    @Published var count = 0
    @Published var done = false
}

struct TrainView: View {
    @ObservedObject var model: TrainModel
    var onCancel: () -> Void
    private let ion = Color(red: 0.42, green: 0.84, blue: 1.0)

    var body: some View {
        VStack(spacing: 16) {
            Text(model.done ? "Lid taps learnt" : "Teach Jarvis your lid taps").font(.system(size: 18, weight: .semibold))
            ZStack {
                RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.25), lineWidth: 2).frame(width: 240, height: 150)
                ForEach(Array(LidTapTrainer.order.enumerated()), id: \.offset) { i, z in
                    let x: CGFloat = z.0.hasSuffix("l") ? -100 : 100, y: CGFloat = z.0.hasPrefix("t") ? -55 : 55
                    Circle().fill(i == model.step && !model.done ? ion : (i < model.step || model.done ? ion.opacity(0.35) : Color.white.opacity(0.15)))
                        .frame(width: i == model.step ? 22 : 14, height: i == model.step ? 22 : 14)
                        .offset(x: x, y: y)
                }
            }
            .frame(height: 170)
            if model.done {
                Text("Double-tap to summon. Corners: ⌥⌘J · dismiss · play/pause · next.").font(.system(size: 12)).foregroundColor(.secondary)
            } else {
                let name = LidTapTrainer.order[min(model.step, 3)].1
                Text("Tap the \(name) corner of the lid, firmly, 5 times").font(.system(size: 13))
                HStack(spacing: 6) {
                    ForEach(0..<5, id: \.self) { i in Circle().fill(i < model.count ? ion : Color.white.opacity(0.2)).frame(width: 8, height: 8) }
                }
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 420, height: 330)
        .environment(\.colorScheme, .dark)
        .background(Color.black.opacity(0.85))
    }
}
