// MeetingMonitor — knows when you're in a call, at almost no cost.
//
// CoreAudio tells us (event-driven, no polling) when the default microphone starts
// or stops running for any app. On macOS 14.2+ it also says WHICH processes hold
// input, so a Teams/Zoom/Meet call is told apart from Wren's own push-to-talk and
// dictation. A meeting starts after the mic has been held by someone else for a few
// seconds and ends after it's been released for a while (mute keeps the device open
// in most call apps, so brief gaps don't end it).
//
// State is mirrored to ~/.wren/state/meeting.json so the pre-flight agent can defer
// heavy background work and time debriefs to the real end of the call.

import AppKit
import CoreAudio

struct MeetingState: Equatable {
    var active = false
    var app: String?        // "Microsoft Teams", "Zoom", "Google Chrome"…
    var title: String?      // from today's agenda when a meeting is on now
    var since: Date?
}

final class MeetingMonitor {
    var onChange: (MeetingState) -> Void = { _ in }
    private(set) var state = MeetingState()

    private let queue = DispatchQueue(label: "wren.meeting", qos: .utility)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var startWork: DispatchWorkItem?
    private var endWork: DispatchWorkItem?
    private let startDelay: TimeInterval = 4
    private var lastCallSeen = Date.distantPast
    private let endDelay: TimeInterval = 25

    /// Call apps (exact bundle ids) and browsers (a call there needs the agenda to agree).
    /// The one list (the share guard reads it too). Messengers count: a voice note that holds the mic for
    /// a few seconds is a short, silent false alarm, which is the safe direction.
    static let callApps: [String: String] = [
        "com.microsoft.teams2": "Teams", "com.microsoft.teams": "Teams", "us.zoom.xos": "Zoom",
        "com.cisco.webexmeetingsapp": "Webex", "Cisco-Systems.Spark": "Webex", "com.apple.FaceTime": "FaceTime",
        "com.tinyspeck.slackmacgap": "Slack", "com.hnc.Discord": "Discord", "com.skype.skype": "Skype",
        "com.amazon.Amazon-Chime": "Chime", "com.ringcentral.glip": "RingCentral", "com.ringcentral.RingCentral": "RingCentral",
        "com.logmein.goto": "GoTo", "com.logmein.GoToMeeting": "GoTo", "com.bluejeansnet.Blue": "BlueJeans",
        "net.whatsapp.WhatsApp": "WhatsApp", "desktop.WhatsApp": "WhatsApp", "ru.keepcoder.Telegram": "Telegram",
        "org.telegram.desktop": "Telegram", "org.whispersystems.signal-desktop": "Signal",
        "com.electron.lark": "Lark", "com.bytedance.lark": "Lark", "com.around.Around": "Around",
    ]
    static let browsers: Set<String> = [
        "com.google.Chrome", "com.microsoft.edgemac", "com.apple.Safari", "company.thebrowser.Browser",
        "company.thebrowser.dia", "com.brave.Browser", "org.mozilla.firefox", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "org.chromium.Chromium", "com.google.Chrome.beta", "com.microsoft.edgemac.Beta",
    ]
    static let recorders: Set<String> = ["com.meetily.ai"] // in-person meeting being recorded

    /// Camera on + a call app open counts as a call even if the mic attribution misses it.
    private var cameraOn = false
    func cameraChanged(_ on: Bool) {
        queue.async { self.cameraOn = on; self.evaluate() }
    }

    private var heartbeat: DispatchSourceTimer?
    private var lastBeat = Date.distantPast

    func start() {
        // CoreAudio's "running somewhere" stays true while Wren's own call-audio tap holds the mic,
        // so the end of a call raises no event. Re-check every 15 s (a few syscalls) to catch it.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(3))
        t.setEventHandler { [weak self] in self?.evaluate() }
        t.resume()
        heartbeat = t
        // A previous run may have quit mid-call and left "active" behind; that file gates the
        // background jobs (radar, debriefs), so start from a clean "no call" state.
        Self.writeStateFile(["active": false, "updated": ISO8601DateFormatter().string(from: Date())])
        queue.async {
            self.attachAll()
            // Every input device, not just the default: a call on a USB or headset mic used to go unseen.
            for sel in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
                var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal,
                                                      mElement: kAudioObjectPropertyElementMain)
                AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, self.queue) { [weak self] _, _ in
                    self?.attachAll()
                }
            }
            self.evaluate()
        }
    }

    // CoreAudio plumbing ------------------------------------------------------------

    private func defaultInputDevice() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    private var listened: Set<AudioObjectID> = []
    private lazy var runningListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.evaluate() }
    private var runningAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)

    /// Devices with at least one input stream.
    private func inputDevices() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { id in
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,
                                               mElement: kAudioObjectPropertyElementMain)
            var n: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &a, 0, nil, &n) == noErr && n > 0
        }
    }

    /// Listen to "running somewhere" on every input device (re-run when devices come and go).
    private func attachAll() {
        device = defaultInputDevice()
        let now = Set(inputDevices()).union(device == kAudioObjectUnknown ? [] : [device])
        for id in listened.subtracting(now) { AudioObjectRemovePropertyListenerBlock(id, &runningAddr, queue, runningListener) }
        for id in now.subtracting(listened) { AudioObjectAddPropertyListenerBlock(id, &runningAddr, queue, runningListener) }
        listened = now
        evaluate()
    }

    /// Any microphone in use by anyone (Wren included; the holders list tells them apart).
    private func micRunningSomewhere() -> Bool {
        listened.contains { id in
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(id, &runningAddr, 0, nil, &size, &running) == noErr && running != 0
        }
    }

    /// Bundle ids of other processes currently capturing audio input (macOS 14.2+), or nil if unknown.
    private func inputHolders() -> [String]? {
        guard #available(macOS 14.2, *) else { return nil }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objs = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &objs) == noErr else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        var out: [String] = []
        for o in objs {
            var running: UInt32 = 0
            var rs = UInt32(MemoryLayout<UInt32>.size)
            var ra = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(o, &ra, 0, nil, &rs, &running) == noErr, running != 0 else { continue }
            var pid: pid_t = 0
            var ps = UInt32(MemoryLayout<pid_t>.size)
            var pa = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyData(o, &pa, 0, nil, &ps, &pid)
            if pid == me { continue }
            // Helpers (e.g. "Microsoft Teams WebView Helper") map to their parent app's bundle.
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                ?? Self.bundleOfHelper(pid: pid) ?? "pid:\(pid)"
            out.append(bundle)
        }
        return out
    }

    private static func bundleOfHelper(pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let path = String(cString: buf)
        guard let r = path.range(of: ".app/") else { return nil }
        let appPath = String(path[..<r.lowerBound]) + ".app"
        return Bundle(path: appPath)?.bundleIdentifier
    }

    /// For tuning: what CoreAudio reports right now.
    func diagnose() -> String {
        let busy = micRunningSomewhere()
        let holders = inputHolders()
        return ["mic devices: \(listened.sorted().map(String.init).joined(separator: ", ")) (default \(device))", "running somewhere: \(busy)",
                "input holders (excluding Wren): \(holders.map { $0.isEmpty ? "none" : $0.joined(separator: ", ") } ?? "unknown on this macOS")",
                "classified as meeting: \(busy ? (classify(holders) ?? "no") : "no")",
                "agenda meeting now: \(AgendaNow.current() ?? "none")",
                MeetingIntel.kbParseSelfTest()].joined(separator: "\n")
    }

    // Decision ---------------------------------------------------------------------

    private func evaluate() {
        let busy = micRunningSomewhere()
        let holders = busy ? inputHolders() : []
        var call = busy ? classify(holders) : nil
        // Teams' join screen holds the mic for its preview: that started "meetings" and Meetily recordings with no
        // call on (2026-11-23 14:44). Checked only until a call is detected (an Accessibility read of Teams).
        if call == "Teams", !state.active, TeamsCall.onJoinScreenOnly { call = nil }
        // Camera + a running call app only helps where per-process attribution is unknown (pre-14.2);
        // otherwise it mistakes Teams merely being open (plus any camera use) for a call.
        if call == nil && cameraOn && busy && holders == nil {
            let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
            call = running.compactMap { b in Self.callApps.first { b == $0.key }?.value }.first
        }
        DispatchQueue.main.async { self.apply(call) }
    }

    /// The meeting app holding the mic, or nil if it's only us / something unrelated.
    private func classify(_ holders: [String]?) -> String? {
        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        let onAgenda = AgendaNow.current() != nil
        func name(_ b: String) -> String? {
            if let n = Self.callApps.first(where: { b == $0.key || b.hasPrefix($0.key + ".") })?.value { return n }
            if Self.browsers.contains(where: { b == $0 || b.hasPrefix($0 + ".") }) { return onAgenda ? "Browser call" : nil }
            if Self.recorders.contains(b) { return "Meetily" }
            return nil
        }
        if let holders {
            // Exact attribution (macOS 14.2+). Prefer a real call app over the recorder.
            let names = holders.compactMap(name)
            if let call = names.first(where: { $0 != "Meetily" }) { lastCallSeen = Date(); return call }
            // Meetily alone, right after a call: it's still finishing that recording, not a new meeting.
            if names.contains("Meetily"), Date().timeIntervalSince(lastCallSeen) < 15 * 60 { return nil }
            // A recording Wren started for a call is that call's tail, never a meeting of its own.
            if names.contains("Meetily"), MeetilyRecorder.startedByWren { return nil }
            return names.first
        }
        // Older macOS: someone has the mic and Wren isn't recording; infer from running apps.
        if WrenMic.inUse { return nil }
        return running.compactMap(name).first { $0 != "Browser call" } ?? (onAgenda ? "Call" : nil)
    }

    private func apply(_ call: String?) {
        if let call {
            endWork?.cancel(); endWork = nil
            if state.active {
                if state.app != call {
                    wrenLog("meeting app → \(call)")
                    state.app = call; publish(log: false)
                } else if Date().timeIntervalSince(lastBeat) > 60 {
                    writeState()                 // heartbeat: "updated" stays fresh while the call is live
                }
                return
            }
            guard startWork == nil else { return }
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.startWork = nil
                self.state = MeetingState(active: true, app: call,
                                          title: AgendaNow.resolve(sticky: nil)?.title ?? AgendaNow.current(), since: Date())
                self.publish()
            }
            startWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + startDelay, execute: w)
        } else {
            startWork?.cancel(); startWork = nil
            guard state.active, endWork == nil else { return }
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.endWork = nil
                self.state = MeetingState()
                self.publish(endedAt: Date())
            }
            endWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + endDelay, execute: w)
        }
    }

    static func writeStateFile(_ obj: [String: Any]) {
        let dir = NSString(string: "~/.wren/state").expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        if let data = try? JSONSerialization.data(withJSONObject: obj) {
            try? data.write(to: URL(fileURLWithPath: dir + "/meeting.json"), options: .atomic)
        }
    }

    private func publish(endedAt: Date? = nil, log: Bool = true) {
        lastBeat = Date()
        if log { wrenLog(state.active ? "meeting started (\(state.app ?? "?")\(state.title.map { ": " + $0 } ?? ""))" : "meeting ended") }
        onChange(state)
        writeState(endedAt: endedAt)
    }

    private func writeState(endedAt: Date? = nil) {
        lastBeat = Date()
        let iso = ISO8601DateFormatter()
        var obj: [String: Any] = ["active": state.active, "updated": iso.string(from: Date())]
        if let a = state.app { obj["app"] = a }
        if let t = state.title { obj["title"] = t }
        if let s = state.since { obj["since"] = iso.string(from: s) }
        if let e = endedAt { obj["ended"] = iso.string(from: e) }
        Self.writeStateFile(obj)
    }
}

/// Set while Wren itself records (push-to-talk or dictation), for macOS versions
/// that can't attribute mic use per process.
enum WrenMic {
    static var inUse = false
}

/// The agenda meeting happening right now (±5 min), from the pre-flight agenda file.
enum AgendaNow {
    struct Day {
        var next: (title: String, start: Date)?
        var remaining: Int
        var total: Int
        var lastEnd: Date?
    }

    /// Today's meetings with start and end.
    static func meetings(now: Date = Date()) -> [(title: String, start: Date, end: Date)] {
        let p = NSString(string: "~/.wren/preflight/agenda.json").expandingTildeInPath
        guard let d = FileManager.default.contents(atPath: p),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ms = obj["meetings"] as? [[String: Any]] else { return [] }
        let f = ISO8601DateFormatter()
        func date(_ v: Any?) -> Date? {
            guard var s = v as? String else { return nil }
            s = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
            return f.date(from: s)
        }
        return ms.compactMap { m in
            guard let s = date(m["start"]), let e = date(m["end"]), Calendar.current.isDate(s, inSameDayAs: now) else { return nil }
            return (m["title"] as? String ?? "Meeting", s, e)
        }
    }

    /// Shape of today: what's next, how many are left, when the last one ends.
    static func today(now: Date = Date()) -> Day {
        let p = NSString(string: "~/.wren/preflight/agenda.json").expandingTildeInPath
        guard let d = FileManager.default.contents(atPath: p),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ms = obj["meetings"] as? [[String: Any]] else { return Day(next: nil, remaining: 0, total: 0, lastEnd: nil) }
        let f = ISO8601DateFormatter()
        func date(_ v: Any?) -> Date? {
            guard var s = v as? String else { return nil }
            s = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
            return f.date(from: s)
        }
        let cal = Calendar.current
        let todays = ms.compactMap { m -> (String, Date, Date)? in
            guard let s = date(m["start"]), let e = date(m["end"]), cal.isDate(s, inSameDayAs: now) else { return nil }
            return (m["title"] as? String ?? "Meeting", s, e)
        }.sorted { $0.1 < $1.1 }
        let upcoming = todays.filter { $0.1 > now }
        return Day(next: upcoming.first.map { ($0.0, $0.1) }, remaining: upcoming.count,
                   total: todays.count, lastEnd: todays.map(\.2).max())
    }

    /// Which meeting you're really in. Teams names it in its window titles ("Chat | Grooming",
    /// "<title> | Microsoft Teams"), so that wins. Otherwise keep the meeting the call started
    /// with (an overrun stays that meeting, it doesn't jump to the next calendar slot). Last
    /// resort: the calendar.
    static func resolve(sticky: String?, now: Date = Date()) -> (title: String, start: Date, end: Date)? {
        let ms = meetings(now: now)
        let all = teamsWindowTitles().map { $0.lowercased() }
        // Meeting windows are strong evidence; chat windows ("Chat | X") linger after meetings.
        let strong = all.filter { !$0.hasPrefix("chat |") }, weak = all.filter { $0.hasPrefix("chat |") }
        func match(_ titles: [String]) -> (title: String, start: Date, end: Date)? {
            ms.filter { m in
                let t = m.title.lowercased()
                return titles.contains { $0.contains(t) || (t.count > 12 && $0.contains(String(t.prefix(18)))) }
            }
            .filter { $0.start.addingTimeInterval(-600) <= now && now < $0.end.addingTimeInterval(3600) }
            .max { $0.start < $1.start }
        }
        if let m = match(strong) { return m }
        if let sticky, let m = ms.first(where: { $0.title == sticky }) { return m }
        if let m = match(weak) { return m }
        return currentMeeting(now: now)
    }

    static func teamsWindowTitles() -> [String] {
        NSWorkspace.shared.runningApplications
            .filter { ($0.bundleIdentifier ?? "").hasPrefix("com.microsoft.teams") }
            .flatMap { ContextReader.windowTitles(pid: $0.processIdentifier) }
    }

    /// The calendar meeting you're most likely in: started (or starting within 5 min) and not
    /// yet over; if several overlap, the one that started most recently. During an overrun
    /// (nothing left on the calendar), the one that ended last.
    static func currentMeeting(now: Date = Date()) -> (title: String, start: Date, end: Date)? {
        let ms = meetings(now: now)
        let live = ms.filter { $0.start.addingTimeInterval(-300) <= now && now < $0.end }
        if let m = live.max(by: { $0.start < $1.start }) { return m }
        return ms.filter { $0.end <= now && now.timeIntervalSince($0.end) < 3600 }.max(by: { $0.end < $1.end })
    }

    static func current(now: Date = Date()) -> String? {
        let p = NSString(string: "~/.wren/preflight/agenda.json").expandingTildeInPath
        guard let d = FileManager.default.contents(atPath: p),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ms = obj["meetings"] as? [[String: Any]] else { return nil }
        let f = ISO8601DateFormatter()
        func date(_ v: Any?) -> Date? {
            guard var s = v as? String else { return nil }
            s = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
            return f.date(from: s)
        }
        let live = ms.filter {
            guard let s = date($0["start"]), let e = date($0["end"]) else { return false }
            return s.addingTimeInterval(-300) <= now && now <= e.addingTimeInterval(300)
        }
        // Several overlapping: the one that started most recently.
        return live.max { (date($0["start"]) ?? .distantPast) < (date($1["start"]) ?? .distantPast) }?["title"] as? String
    }
}
