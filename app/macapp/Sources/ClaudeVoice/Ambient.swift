// Ambient — what makes Jarvis feel alive without costing anything:
//  • Daylight: where the sun is for you right now (sunrise/sunset computed locally from
//    a coarse, cached location; nothing leaves the Mac) → the notch's accent and mood.
//  • CameraMonitor: event-driven "camera in use" (CoreMediaIO), for call detection and
//    the low-light Edge Light nudge.
//  • LockWatcher: screen lock/unlock, for greetings and the lock-screen snapshot.
//  • Quotes: a quote of the day (curated list + your own ~/.jarvis/quotes.txt).

import AppKit
import CoreLocation
import CoreMediaIO

// MARK: - Daylight

enum DayPhase: String {
    case dawn, day, golden, dusk, night

    var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        switch self {
        case .night: return h >= 21 || h < 4 ? "Working late" : "Good evening"
        case .dawn: return "Good morning"
        case .day: return h < 12 ? "Good morning" : "Good afternoon"
        case .golden, .dusk: return "Good evening"
        }
    }
}

final class Daylight: NSObject, CLLocationManagerDelegate {
    static let shared = Daylight()

    private let manager = CLLocationManager()
    private let defaults = UserDefaults.standard

    /// Coarse coordinates (2 decimals, ~1 km), cached; refreshed weekly at most.
    private(set) var coordinate: (lat: Double, lon: Double)?

    override init() {
        super.init()
        if defaults.object(forKey: "sunLat") != nil {
            coordinate = (defaults.double(forKey: "sunLat"), defaults.double(forKey: "sunLon"))
        }
    }

    func start() {
        let age = Date().timeIntervalSince1970 - defaults.double(forKey: "sunFixedAt")
        guard coordinate == nil || age > 7 * 86400 else { return }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorized, .authorizedAlways: manager.requestLocation()
        default: break // denied: fall back to the time zone's longitude
        }
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        if m.authorizationStatus == .authorized || m.authorizationStatus == .authorizedAlways { m.requestLocation() }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        let lat = (c.latitude * 100).rounded() / 100, lon = (c.longitude * 100).rounded() / 100
        coordinate = (lat, lon)
        defaults.set(lat, forKey: "sunLat"); defaults.set(lon, forKey: "sunLon")
        defaults.set(Date().timeIntervalSince1970, forKey: "sunFixedAt")
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}

    /// Without a fix: the time zone's offset gives a longitude; latitude defaults to 25°N.
    private var effective: (lat: Double, lon: Double) {
        coordinate ?? (25, Double(TimeZone.current.secondsFromGMT()) / 3600 * 15)
    }

    func sunTimes(on date: Date = Date()) -> (rise: Date, set: Date)? {
        Self.sun(date: date, lat: effective.lat, lon: effective.lon)
    }

    func phase(at now: Date = Date()) -> DayPhase {
        guard let s = sunTimes(on: now) else { return .day } // polar day/night: keep it simple
        let t = now.timeIntervalSince1970, r = s.rise.timeIntervalSince1970, st = s.set.timeIntervalSince1970
        if abs(t - r) <= 45 * 60 { return .dawn }
        if t > r && t < st - 60 * 60 { return .day }
        if t >= st - 60 * 60 && t < st { return .golden }
        if t >= st && t < st + 45 * 60 { return .dusk }
        return .night
    }

    var isDark: Bool { phase() == .night || phase() == .dusk }

    /// NOAA sunrise equation (±2 min, plenty for a mood).
    static func sun(date: Date, lat: Double, lon: Double) -> (rise: Date, set: Date)? {
        let rad = Double.pi / 180
        // Julian day at local noon of `date`.
        var cal = Calendar.current; cal.timeZone = .current
        let noon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        let jd = noon.timeIntervalSince1970 / 86400 + 2440587.5
        let n = (jd - 2451545.0 + 0.0008).rounded()
        let jStar = n - lon / 360
        let m = (357.5291 + 0.98560028 * jStar).truncatingRemainder(dividingBy: 360)
        let c = 1.9148 * sin(m * rad) + 0.02 * sin(2 * m * rad) + 0.0003 * sin(3 * m * rad)
        let lambda = (m + c + 180 + 102.9372).truncatingRemainder(dividingBy: 360)
        let transit = 2451545.0 + jStar + 0.0053 * sin(m * rad) - 0.0069 * sin(2 * lambda * rad)
        let decl = asin(sin(lambda * rad) * sin(23.4397 * rad))
        let cosW = (sin(-0.833 * rad) - sin(lat * rad) * sin(decl)) / (cos(lat * rad) * cos(decl))
        guard cosW > -1, cosW < 1 else { return nil }
        let w = acos(cosW) / rad
        func toDate(_ j: Double) -> Date { Date(timeIntervalSince1970: (j - 2440587.5) * 86400) }
        return (toDate(transit - w / 360), toDate(transit + w / 360))
    }
}

// MARK: - Camera in use (CoreMediaIO, event-driven)

final class CameraMonitor {
    var onChange: (Bool) -> Void = { _ in }
    private(set) var inUse = false
    private let queue = DispatchQueue(label: "jarvis.camera", qos: .utility)
    private var watched = Set<CMIOObjectID>()

    private var runningAddr = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    private var devicesAddr = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))

    func start() {
        queue.async {
            self.attachAll()
            CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &self.devicesAddr, self.queue) { [weak self] _, _ in
                self?.attachAll()
            }
        }
    }

    private func devices() -> [CMIOObjectID] {
        var size: UInt32 = 0
        let sys = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(sys, &devicesAddr, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(sys, &devicesAddr, 0, nil, size, &used, &ids) == 0 else { return [] }
        return ids
    }

    private func attachAll() {
        for d in devices() where !watched.contains(d) {
            watched.insert(d)
            CMIOObjectAddPropertyListenerBlock(d, &runningAddr, queue) { [weak self] _, _ in self?.evaluate() }
        }
        evaluate()
    }

    private func evaluate() {
        var any = false
        for d in watched {
            var running: UInt32 = 0
            var used: UInt32 = 0
            if CMIOObjectGetPropertyData(d, &runningAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &running) == 0,
               running != 0 { any = true }
        }
        guard any != inUse else { return }
        inUse = any
        DispatchQueue.main.async { self.onChange(any) }
    }
}

// MARK: - Lock / unlock

final class LockWatcher {
    var onLock: () -> Void = {}
    var onUnlock: (_ awayFor: TimeInterval) -> Void = { _ in }
    private var lockedAt: Date?

    func start() {
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.lockedAt = Date()
            self?.onLock()
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let away = self.lockedAt.map { Date().timeIntervalSince($0) } ?? 0
            self.lockedAt = nil
            self.onUnlock(away)
        }
    }
}

// MARK: - Quotes

struct Quote: Equatable {
    var text: String
    var author: String?
}

enum Quotes {
    /// Short lines that suit a product leader's day. Attributions are the commonly
    /// documented ones; add your own in ~/.jarvis/quotes.txt as "text — author".
    static let builtIn: [Quote] = [
        Quote(text: "The best way to predict the future is to invent it.", author: "Alan Kay"),
        Quote(text: "Simple things should be simple, complex things should be possible.", author: "Alan Kay"),
        Quote(text: "Simplicity is prerequisite for reliability.", author: "Edsger W. Dijkstra"),
        Quote(text: "Make it work, make it right, make it fast.", author: "Kent Beck"),
        Quote(text: "Design is not just what it looks like and feels like. Design is how it works.", author: "Steve Jobs"),
        Quote(text: "Focusing is about saying no.", author: "Steve Jobs"),
        Quote(text: "Real artists ship.", author: "Steve Jobs"),
        Quote(text: "Good design is as little design as possible.", author: "Dieter Rams"),
        Quote(text: "Less, but better.", author: "Dieter Rams"),
        Quote(text: "Perfection is achieved not when there is nothing more to add, but when there is nothing left to take away.", author: "Antoine de Saint-Exupéry"),
        Quote(text: "Plans are worthless, but planning is everything.", author: "Dwight D. Eisenhower"),
        Quote(text: "The impediment to action advances action. What stands in the way becomes the way.", author: "Marcus Aurelius"),
        Quote(text: "We are what we repeatedly do.", author: "Will Durant"),
        Quote(text: "People don't want to buy a quarter-inch drill. They want a quarter-inch hole.", author: "Theodore Levitt"),
        Quote(text: "Your most unhappy customers are your greatest source of learning.", author: "Bill Gates"),
        Quote(text: "Fall in love with the problem, not the solution.", author: "Uri Levine"),
        Quote(text: "If you are not embarrassed by the first version of your product, you've launched too late.", author: "Reid Hoffman"),
        Quote(text: "Make something people want.", author: "Paul Graham"),
        Quote(text: "Do things that don't scale.", author: "Paul Graham"),
        Quote(text: "Writing is nature's way of letting you know how sloppy your thinking is.", author: "Dick Guindon"),
        Quote(text: "Strong opinions, weakly held.", author: "Paul Saffo"),
        Quote(text: "Clear is kind. Unclear is unkind.", author: "Brené Brown"),
        Quote(text: "Be quick, but don't hurry.", author: "John Wooden"),
        Quote(text: "Talk is cheap. Show me the code.", author: "Linus Torvalds"),
        Quote(text: "If you want to go fast, go alone. If you want to go far, go together.", author: "Proverb"),
        Quote(text: "Slow is smooth, and smooth is fast.", author: "Military saying"),
        Quote(text: "Well begun is half done.", author: "Aristotle"),
        Quote(text: "Excellence in action is yoga.", author: "Bhagavad Gita 2.50"),
        Quote(text: "What you do every day matters more than what you do once in a while.", author: "Gretchen Rubin"),
        Quote(text: "Rest is not idleness.", author: "John Lubbock"),
        Quote(text: "You can't connect the dots looking forward; you can only connect them looking backwards.", author: "Steve Jobs"),
    ]

    /// Jarvis's own lines for the end of a day: no attribution, no claims.
    static let evening: [Quote] = [
        Quote(text: "Good work today. The backlog will still be there tomorrow."),
        Quote(text: "Close the loops you can. Write down the ones you can't."),
        Quote(text: "Tomorrow's first hour is worth planning tonight."),
    ]

    static func all() -> [Quote] {
        let path = NSString(string: "~/.jarvis/quotes.txt").expandingTildeInPath
        let mine: [Quote] = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { line in
                let l = line.trimmingCharacters(in: .whitespaces)
                guard !l.isEmpty, !l.hasPrefix("#") else { return nil }
                let parts = l.components(separatedBy: " — ")
                return Quote(text: parts[0], author: parts.count > 1 ? parts[1] : nil)
            }
        return mine.isEmpty ? builtIn : mine + builtIn
    }

    /// Same quote all day, a new one each day.
    static func ofTheDay(_ date: Date = Date()) -> Quote {
        let list = all()
        let day = Calendar.current.ordinality(of: .day, in: .era, for: date) ?? 0
        return list[day % list.count]
    }
}

// MARK: - Lock-screen snapshot (read by the Jarvis Glow screen saver)

/// The screen saver can only read its own bundle, so the snapshot is written into it.
/// Anyone walking past can see a lock screen: counts and a time only, never titles or names.
enum LockScreenSnapshot {
    static var path: String {
        NSString(string: "~/Library/Screen Savers/JarvisGlow.saver/Contents/Resources/snapshot.json").expandingTildeInPath
    }

    static func write() {
        let dir = (path as NSString).deletingLastPathComponent
        guard FileManager.default.fileExists(atPath: dir) else { return }
        let day = AgendaNow.today()
        let q = Quotes.ofTheDay()
        let tf = DateFormatter(); tf.dateFormat = "HH:mm"
        var obj: [String: Any] = ["generated": ISO8601DateFormatter().string(from: Date()),
                                  "quote": q.text, "remaining": day.remaining]
        if let a = q.author { obj["author"] = a }
        if let n = day.next { obj["next"] = tf.string(from: n.start); obj["nextStart"] = ISO8601DateFormatter().string(from: n.start) }
        obj["listening"] = Listener.enabled
        if let c = Daylight.shared.coordinate { obj["lat"] = c.lat; obj["lon"] = c.lon }
        if let data = try? JSONSerialization.data(withJSONObject: obj) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}


// MARK: - Jarvis Glow (screen saver) helpers

enum GlowSaver {
    static var path: String { NSString(string: "~/Library/Screen Savers/JarvisGlow.saver").expandingTildeInPath }

    static var isSelected: Bool {
        let d = UserDefaults(suiteName: "com.apple.screensaver")
        // The choice is a per-host preference; read it the way `defaults -currentHost` does.
        let host = CFPreferencesCopyValue("moduleDict" as CFString, "com.apple.screensaver" as CFString,
                                          kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? [String: Any]
        let name = (host?["moduleName"] as? String) ?? ((d?.dictionary(forKey: "moduleDict"))?["moduleName"] as? String)
        return name == "JarvisGlow" || name == "Jarvis Glow"
    }

    /// Chosen from the menu by the user: make Jarvis Glow the screen saver.
    static func select() {
        let dict: [String: Any] = ["moduleName": "JarvisGlow", "path": path, "type": 0]
        CFPreferencesSetValue("moduleDict" as CFString, dict as CFDictionary, "com.apple.screensaver" as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        CFPreferencesSynchronize("com.apple.screensaver" as CFString, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        jarvisLog("screen saver set to Jarvis Glow (user chose it)")
    }

    static func start() {
        let engine = "/System/Library/CoreServices/ScreenSaverEngine.app"
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: engine), configuration: NSWorkspace.OpenConfiguration())
    }
}
