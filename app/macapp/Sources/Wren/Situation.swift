// Situation: what's around the Mac right now that decides whether Wren may make a sound.
//
// Three things the call detector (Meeting.swift) and the share guard (Dictation.swift) can't see:
//   • Screens: a mirrored display, AirPlay, Sidecar, or any external screen you haven't marked as your own
//     (a projector or a meeting-room TV), and a slideshow filling an external screen. Any of these is "presenting".
//   • Where sound comes out: headphones are private; built-in speakers, HDMI/DisplayPort/AirPlay, a speakerphone
//     or a virtual call device (Teams Audio) are the room.
//   • A meeting on your calendar right now that isn't a call on this Mac (in person, or joined from a room system).
//
// Everything is event-driven: display reconfiguration, the default output device and its data source, app
// activation, and one timer armed for the next calendar boundary. Nothing polls. Etiquette.swift reads the result.

import AppKit
import CoreAudio

struct Situation: Equatable {
    /// Why the screen counts as shared with a room: "a mirrored screen", "“EPSON PJ”", "a slideshow on “LG TV”".
    var presenting: String?
    /// The calendar meeting on now that you haven't said you're skipping.
    var roomMeeting: RoomMeeting?
    /// Headphones: what Wren says reaches only you.
    var outputPrivate = false
    var outputName = ""
    /// External screens that aren't marked as yours (for the "it's my screen" menu item).
    var unknownScreens: [ScreenID] = []

    struct RoomMeeting: Equatable { var id: String; var title: String; var start: Date; var end: Date }
    struct ScreenID: Equatable { var key: String; var name: String }
}

final class SituationMonitor {
    var onChange: (Situation) -> Void = { _ in }
    private(set) var now = Situation()

    func start() {
        CGDisplayRegisterReconfigurationCallback(displayChanged, Unmanaged.passUnretained(self).toOpaque())
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                  NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
        watchOutput()
        watchAgenda()
        refresh()
    }

    /// Re-read everything (cheap: a display list, one CoreAudio read, the agenda file).
    func refresh() {
        dispatchPrecondition(condition: .onQueue(.main))
        var s = Situation()
        let screens = Screens.read()
        s.unknownScreens = screens.unknown
        s.presenting = screens.presenting ?? Self.slideshow(on: screens.external)
        let out = AudioRoute.current()
        s.outputPrivate = out.isPrivate
        s.outputName = out.name
        s.roomMeeting = RoomCalendar.current()
        armCalendarBoundary()
        guard s != now else { return }
        let old = now
        now = s
        if old.presenting != s.presenting { wrenLog(s.presenting.map { "situation: presenting on \($0)" } ?? "situation: not presenting") }
        if old.roomMeeting?.id != s.roomMeeting?.id {
            wrenLog(s.roomMeeting.map { "situation: in a meeting by the calendar (\($0.title))" } ?? "situation: calendar meeting over")
        }
        if old.outputPrivate != s.outputPrivate || old.outputName != s.outputName {
            wrenLog("situation: sound out of \(s.outputName.isEmpty ? "?" : s.outputName) (\(s.outputPrivate ? "private" : "the room"))")
        }
        onChange(s)
    }

    // MARK: Screens ------------------------------------------------------------------------

    /// Your own screens (desk monitors): an external screen on this list is never "presenting" by itself.
    static var myScreens: [String] {
        get { UserDefaults.standard.stringArray(forKey: "quiet.myScreens") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "quiet.myScreens") }
    }

    func markMine(_ key: String) {
        if !Self.myScreens.contains(key) { Self.myScreens.append(key) }
        wrenLog("situation: screen \(key) marked as yours")
        refresh()
    }

    /// Keynote, PowerPoint or a browser slideshow filling an external screen.
    private static let slideApps: Set<String> = [
        "com.apple.iWork.Keynote", "com.microsoft.Powerpoint", "com.apple.Keynote",
    ]
    private static func slideshow(on external: [(frame: CGRect, name: String)]) -> String? {
        guard !external.isEmpty,
              let wins = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for w in wins {
            guard (w[kCGWindowLayer as String] as? Int ?? 1) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, slideApps.contains(b),
                  let bd = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0)
            if let screen = external.first(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(r) && r.width >= $0.frame.width - 4 }) {
                return "a slideshow on “\(screen.name)”"
            }
        }
        return nil
    }

    // MARK: Sound output -------------------------------------------------------------------

    private var outputDevice = AudioObjectID(kAudioObjectUnknown)
    private lazy var outputListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        DispatchQueue.main.async { self?.watchOutput(); self?.refresh() }
    }
    private var sourceAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                                        mScope: kAudioDevicePropertyScopeOutput,
                                                        mElement: kAudioObjectPropertyElementMain)
    private var watchingDefault = false

    /// The default output device, and its data source (headphones plugged into the built-in jack).
    private func watchOutput() {
        if !watchingDefault {
            watchingDefault = true
            var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main, outputListener)
        }
        let dev = AudioCore.defaultOutput() ?? AudioObjectID(kAudioObjectUnknown)
        guard dev != outputDevice else { return }
        if outputDevice != kAudioObjectUnknown {
            AudioObjectRemovePropertyListenerBlock(outputDevice, &sourceAddr, .main, outputListener)
        }
        outputDevice = dev
        if dev != kAudioObjectUnknown, AudioObjectHasProperty(dev, &sourceAddr) {
            AudioObjectAddPropertyListenerBlock(dev, &sourceAddr, .main, outputListener)
        }
    }

    // MARK: Calendar -----------------------------------------------------------------------

    private var boundary: DispatchWorkItem?
    private var agendaWatch: DispatchSourceFileSystemObject?

    /// One timer, armed for the next start or end on today's calendar (not a poll).
    private func armCalendarBoundary() {
        boundary?.cancel()
        guard let next = RoomCalendar.nextBoundary() else { return }
        let w = DispatchWorkItem { [weak self] in self?.refresh() }
        boundary = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, next.timeIntervalSinceNow + 1), execute: w)
    }

    /// The pre-flight job rewrites agenda.json atomically, so watch its folder.
    private func watchAgenda() {
        let dir = NSString(string: "~/.wren/preflight").expandingTildeInPath
        let fd = open(dir, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in self?.refresh() }
        src.setCancelHandler { close(fd) }
        src.resume()
        agendaWatch = src
    }
}

private func displayChanged(_ id: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags, _ info: UnsafeMutableRawPointer?) {
    guard !flags.contains(.beginConfigurationFlag), let info else { return }
    let monitor = Unmanaged<SituationMonitor>.fromOpaque(info).takeUnretainedValue()
    // Several callbacks arrive per change; the main queue coalesces them into a refresh each.
    DispatchQueue.main.async { monitor.refresh() }
}

// MARK: - Screens

enum Screens {
    struct Reading {
        var presenting: String?
        var external: [(frame: CGRect, name: String)] = []
        var unknown: [Situation.ScreenID] = []
    }

    static func key(_ id: CGDirectDisplayID) -> String {
        "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
    }

    static func read() -> Reading {
        var r = Reading()
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return r }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return r }
        var names: [CGDirectDisplayID: String] = [:]
        for s in NSScreen.screens {
            if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[CGDirectDisplayID(n.uint32Value)] = s.localizedName
            }
        }
        let mine = Set(SituationMonitor.myScreens)
        var mirrored = false
        for id in ids.prefix(Int(count)) {
            if CGDisplayIsBuiltin(id) != 0 { continue }
            // Asleep or switched off: an external screen that isn't showing anything doesn't count.
            if CGDisplayIsAsleep(id) != 0 { continue }
            let name = names[id] ?? "an external screen"
            let k = key(id)
            if CGDisplayIsInMirrorSet(id) != 0 { mirrored = true }
            r.external.append((CGDisplayBounds(id), name))
            if !mine.contains(k) { r.unknown.append(.init(key: k, name: name)) }
        }
        if mirrored {
            r.presenting = r.unknown.first.map { "“\($0.name)” (mirrored)" } ?? "a mirrored screen"
            // Mirroring onto your own monitor is still mirroring, but it's your desk: say so and stay usable.
            if r.unknown.isEmpty { r.presenting = nil }
        } else if let u = r.unknown.first {
            r.presenting = "“\(u.name)”"
        }
        return r
    }
}

// MARK: - Where sound comes out

enum AudioRoute {
    struct Reading { var name: String; var isPrivate: Bool }

    private static let headphoneWords = [
        "airpods", "beats", "buds", "headphone", "headset", "earbud", "earphone", "wh-", "wf-", "qc", "quietcomfort",
        "momentum", "elite", "evolve", "h9", "px7", "pixel buds", "nothing ear", "studio pro",
    ]
    private static let roomWords = [
        "speaker", "soundlink", "jbl", "boom", "sonos", "homepod", "echo", "speak ", "speak4", "speak5", "speak7",
        "conference", "meeting", "room", "sync 20", "sync 40", "sync 60", "poly", "tv", "soundbar",
    ]

    static func current() -> Reading {
        guard let dev = AudioCore.defaultOutput() else { return Reading(name: "", isPrivate: false) }
        let name = deviceName(dev)
        return Reading(name: name, isPrivate: isPrivate(dev, name: name))
    }

    /// Headphones of any kind: what Wren says reaches only you (and can't reach the mic).
    static func isPrivate(_ dev: AudioObjectID, name: String) -> Bool {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &transport) == noErr else { return false }
        let n = name.lowercased()
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            var src: UInt32 = 0
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                               mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &src) == noErr && src == 0x6864_706E // 'hdpn'
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeUSB:
            // A speakerphone or a Bluetooth speaker is the room; headphones (and unknown Bluetooth, as before) are you.
            if headphoneWords.contains(where: { n.contains($0) }) { return true }
            if roomWords.contains(where: { n.contains($0) }) { return false }
            return transport != kAudioDeviceTransportTypeUSB
        default:
            // HDMI, DisplayPort, AirPlay, Thunderbolt displays, virtual devices (Teams Audio, Zoom), aggregates.
            return false
        }
    }

    static func deviceName(_ dev: AudioObjectID) -> String {
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &name) == noErr, let n = name else { return "" }
        return n.takeRetainedValue() as String
    }
}

// MARK: - Calendar: a meeting on now without a call on this Mac

enum RoomCalendar {
    struct Entry { var id: String; var title: String; var start: Date; var end: Date }

    static var agendaPath = NSString(string: "~/.wren/preflight/agenda.json").expandingTildeInPath

    /// "I'm not in this one": skipped until it ends.
    static var skipped: String? {
        get { UserDefaults.standard.string(forKey: "quiet.skipMeeting") }
        set { UserDefaults.standard.set(newValue, forKey: "quiet.skipMeeting") }
    }

    /// Today's meetings that you'd actually be in: not cancelled, not declined, not shown as free, not all-day,
    /// and with someone besides you. Read from the pre-flight agenda (Outlook/Google through Claude).
    static func entries(now: Date = Date()) -> [Entry] {
        guard let d = FileManager.default.contents(atPath: agendaPath),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ms = obj["meetings"] as? [[String: Any]] else { return [] }
        let f = ISO8601DateFormatter()
        func date(_ v: Any?) -> Date? {
            guard var s = v as? String else { return nil }
            s = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
            return f.date(from: s)
        }
        func text(_ v: Any?) -> String { (v.map { "\($0)" } ?? "").lowercased() }
        return ms.compactMap { m in
            guard let s = date(m["start"]), let e = date(m["end"]), Calendar.current.isDate(s, inSameDayAs: now),
                  e.timeIntervalSince(s) < 12 * 3600 else { return nil }
            if text(m["isCancelled"]) == "true" || text(m["showAs"]) == "free" { return nil }
            if ["declined", "notresponded_declined"].contains(text(m["responseStatus"])) { return nil }
            let people = (m["attendees"] as? [Any])?.count ?? 2
            guard people >= 2 else { return nil }
            let title = m["title"] as? String ?? "Meeting"
            let id = (m["id"] as? String) ?? "\(title)@\(s.timeIntervalSince1970)"
            return Entry(id: id, title: title, start: s, end: e)
        }
    }

    static func current(now: Date = Date()) -> Situation.RoomMeeting? {
        let live = entries(now: now).filter { $0.start.addingTimeInterval(-60) <= now && now < $0.end }
        guard let m = live.max(by: { $0.start < $1.start }) else { skipped = nil; return nil }
        if skipped == m.id { return nil }
        return .init(id: m.id, title: m.title, start: m.start, end: m.end)
    }

    static func nextBoundary(now: Date = Date()) -> Date? {
        entries(now: now).flatMap { [$0.start.addingTimeInterval(-60), $0.end] }.filter { $0 > now }.min()
    }
}
