// LiveActivities — small, quiet things the notch can carry while they're happening:
//  • the meeting you're in (time left + a thin progress line)
//  • a timer or reminder made through Jarvis (countdown + progress line)
//  • music (a brief peek on track change; controls when you hover)
// All event-driven: a file watcher for ~/.jarvis/state/live.json, distributed
// notifications from Music and Spotify, and the meeting monitor. Nothing polls.

import AppKit
import SwiftUI

struct LiveItem: Equatable, Identifiable {
    enum Kind: String { case timer, reminder, awake }     // awake: `jarvis-do awake` (KeepAwake.swift)
    var id: String { kind.rawValue + label + end.description }
    var kind: Kind
    var label: String
    var start: Date
    var end: Date
    /// An awake item with no time limit: it has a far-off end and shows "on", not a countdown.
    var isOpenEnded: Bool { kind == .awake && end.timeIntervalSince(start) > 86400 * 365 }
}

struct NowPlaying: Equatable {
    var title: String
    var artist: String
    var app: String          // "Music" | "Spotify"
    var playing: Bool
    /// The cover (NowPlayingArt.swift), once the player has handed it over; nil until then, or for a stream without one.
    var artwork: NSImage? = nil
    /// The cover's colour: the glow behind it in the wing.
    var dominant: Color? = nil
}

final class LiveSources {
    var onTimers: ([LiveItem]) -> Void = { _ in }
    var onDue: (LiveItem) -> Void = { _ in }
    var onMusic: (NowPlaying?) -> Void = { _ in }

    private var source: DispatchSourceFileSystemObject?
    private var artKey = ""      // the track whose cover we want (NowPlayingArt.swift)
    private var dueTimers: [String: Timer] = [:]
    private let path = NSString(string: "~/.jarvis/state/live.json").expandingTildeInPath

    func start() {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(dir, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
            src.setEventHandler { [weak self] in self?.load() }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }
        load()

        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.Music.playerInfo"), object: nil, queue: .main) { [weak self] n in
            self?.music(n.userInfo, app: "Music")
        }
        dnc.addObserver(forName: .init("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main) { [weak self] n in
            self?.music(n.userInfo, app: "Spotify")
        }
    }

    private func music(_ info: [AnyHashable: Any]?, app: String) {
        guard let info else { return }
        let state = (info["Player State"] as? String ?? "").lowercased()
        let title = info["Name"] as? String ?? ""
        if state == "stopped" || title.isEmpty { artKey = ""; onMusic(nil); return }
        var song = NowPlaying(title: title, artist: info["Artist"] as? String ?? "", app: app, playing: state == "playing")
        let key = NowPlayingArtwork.key(app: app, title: title, artist: song.artist, album: info["Album"] as? String ?? "")
        artKey = key
        if let art = NowPlayingArtwork.cached(key) {
            song.artwork = art.image; song.dominant = art.dominant
            onMusic(song)
            return
        }
        onMusic(song)
        // The notification carries no picture: ask the player once for this track, then send the same song with its cover.
        guard song.playing else { return }
        NowPlayingArtwork.fetch(app: app, key: key) { [weak self] art in
            guard let self, self.artKey == key else { return }   // the track changed while we were fetching
            var withArt = song
            withArt.artwork = art.image; withArt.dominant = art.dominant
            self.onMusic(withArt)
        }
    }

    private func load() {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        f.timeZone = .current
        guard let d = FileManager.default.contents(atPath: path),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: String]] else { onTimers([]); return }
        let now = Date()
        let items: [LiveItem] = arr.compactMap { o in
            guard let k = LiveItem.Kind(rawValue: o["kind"] ?? ""), let s = f.date(from: o["start"] ?? ""),
                  let e = f.date(from: o["end"] ?? ""),
                  e > now.addingTimeInterval(k == .awake ? 0 : -5) else { return nil }   // an awake item leaves the moment it ends
            return LiveItem(kind: k, label: o["label"] ?? "", start: s, end: e)
        }
        onTimers(items)
        // Fire a moment when each one is due (open-ended awake items never come due).
        for it in items where dueTimers[it.id] == nil && !it.isOpenEnded {
            let t = Timer(fire: it.end, interval: 0, repeats: false) { [weak self] _ in
                self?.dueTimers[it.id] = nil
                self?.onDue(it)
                self?.load()
            }
            RunLoop.main.add(t, forMode: .common)
            dueTimers[it.id] = t
        }
    }
}

// MARK: - Compact strip views

/// The one-line live strip that sits in the closed notch: icon, label, value, and a
/// hairline of progress along the bottom edge.
struct LiveStrip: View {
    enum Content: Equatable {
        case meeting(title: String, start: Date, end: Date)
        case countdown(LiveItem)
        case music(NowPlaying)
        case hint(NotchHint)
        case agents(AgentStrip)
    }
    var content: Content
    var accent: Color
    var notchWidth: CGFloat = 0
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: refresh)) { tl in
            HStack(spacing: 8) {
                icon
                Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundColor(.white.opacity(0.88)).lineLimit(1)
                    .frame(maxWidth: 170, alignment: .leading)
                Spacer(minLength: notchWidth > 0 ? notchWidth + 8 : 6)   // keep clear of the camera
                if hovering, case .countdown(let i) = content, i.kind == .awake {
                    Button("Stop") { AwakeControl.stop() }     // hover → Stop, same as `jarvis-do awake off`
                        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold))
                        .foregroundColor(tint.opacity(0.95))
                } else {
                    Text(value(tl.date)).font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(tint.opacity(0.95))
                }
            }
            .onHover { hovering = $0 }
            .overlay(alignment: .bottom) {
                if let p = progress(tl.date) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule().fill(tint).frame(width: max(2, g.size.width * p))
                        }
                    }
                    .frame(height: 2)
                    .padding(.horizontal, 6)   // clear of the rounded corners
                    .offset(y: 7)
                }
            }
        }
    }

    private var refresh: Double {
        if case .countdown = content { return 1 }
        return 30
    }

    private var tint: Color {
        switch content {
        case .meeting: return Color(red: 0.15, green: 0.80, blue: 0.25)
        case .countdown(let i): return i.kind == .timer ? Color(red: 1.0, green: 0.74, blue: 0.30) : accent
        case .music, .hint: return accent
        case .agents(let a): return a.done ? mint : amber
        }
    }

    @ViewBuilder private var icon: some View {
        switch content {
        case .meeting: InCallDot()
        case .countdown(let i):
            Image(systemName: i.kind == .timer ? "timer" : i.kind == .awake ? "cup.and.saucer.fill" : "bell.fill")
                .font(.system(size: 11, weight: .semibold)).foregroundColor(tint)
        case .music(let m): MusicBars(color: tint, playing: m.playing)
        case .hint(let h): Image(systemName: h.symbol).font(.system(size: 11, weight: .semibold)).foregroundColor(tint)
        case .agents(let a): Image(systemName: a.done ? "checkmark.circle.fill" : "circle.lefthalf.filled").font(.system(size: 11, weight: .semibold)).foregroundColor(tint)
        }
    }

    private var label: String {
        switch content {
        case .meeting(let t, _, _): return t
        case .countdown(let i): return i.label
        case .music(let m): return m.artist.isEmpty ? m.title : "\(m.title) · \(m.artist)"
        case .hint(let h): return h.text
        case .agents(let a): return a.label
        }
    }

    private func value(_ now: Date) -> String {
        switch content {
        case .meeting(_, let start, let end):
            if end <= start { return "\(max(1, Int(now.timeIntervalSince(start) / 60)))m" }   // ad-hoc call: elapsed
            let m = Int(ceil(end.timeIntervalSince(now) / 60))
            return m > 0 ? "\(m)m left" : "+\(max(1, -m))m over"
        case .countdown(let i):
            if i.isOpenEnded { return "on" }
            let s = max(0, Int(i.end.timeIntervalSince(now)))
            return s >= 3600 ? "\(s / 3600)h \(s % 3600 / 60)m" : String(format: "%d:%02d", s / 60, s % 60)
        case .music(let m): return m.playing ? "" : "paused"
        case .hint: return "Ask ↩"
        case .agents: return ""
        }
    }

    private func progress(_ now: Date) -> Double? {
        let span: (Date, Date, Bool)?   // start, end, drains
        switch content {
        case .meeting(_, let s, let e): span = (s, e, false)
        case .countdown(let i): span = i.isOpenEnded ? nil : (i.start, i.end, true)
        case .music, .hint, .agents: span = nil
        }
        guard let (s, e, drains) = span else { return nil }
        let total = e.timeIntervalSince(s)
        guard total > 0 else { return nil }
        let done = min(1, max(0, now.timeIntervalSince(s) / total))
        return drains ? 1 - done : done   // timers drain, meetings fill
    }
}

/// A calm equaliser: four bars easing up and down, 8 fps, only while visible and playing.
struct MusicBars: View {
    var color: Color
    var playing: Bool
    @ObservedObject private var live = NotchLive.shared

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 8, paused: !playing || !live.on || Motion.reduce)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let h = playing ? 4 + 7 * (0.5 + 0.5 * sin(t * (2.2 + Double(i) * 0.7) + Double(i))) : 3
                    Capsule().fill(color).frame(width: 2.5, height: CGFloat(h))
                        .animation(.easeInOut(duration: 0.12), value: h)
                }
            }
            .frame(width: 18, height: 12, alignment: .bottom)
        }
    }
}

/// Now playing, with controls (shown when you hover the notch while music plays).
struct NowPlayingRow: View {
    var song: NowPlaying
    var accent: Color

    var body: some View {
        HStack(spacing: 10) {
            MusicBars(color: accent, playing: song.playing)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white.opacity(0.92)).lineLimit(1)
                Text(song.artist.isEmpty ? song.app : song.artist).font(.system(size: 11)).foregroundColor(.white.opacity(0.58)).lineLimit(1)
            }
            Spacer(minLength: 0)
            ForEach([("backward.fill", "previous"), (song.playing ? "pause.fill" : "play.fill", "playpause"), ("forward.fill", "next")],
                    id: \.1) { icon, verb in
                Button { MediaControl.send(verb) } label: {
                    Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundColor(.white.opacity(0.8))
                        .frame(width: 26, height: 26).background(Circle().fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(verb == "previous" ? "Previous track" : verb == "next" ? "Next track" : (song.playing ? "Pause" : "Play"))
                .help(verb == "previous" ? "Previous track" : verb == "next" ? "Next track" : (song.playing ? "Pause" : "Play"))
            }
        }
    }
}

enum MediaControl {
    static func send(_ verb: String) {
        let tool = NSString(string: "~/.local/bin/jarvis-do").expandingTildeInPath
        DispatchQueue.global(qos: .userInitiated).async { _ = runProcess(tool, ["media", verb], timeout: 10) }
    }
}


/// The quiet in-call presence: a 4 pt bar that fills as the meeting runs (green), turning amber
/// once you're over. On notched Macs it sits just under the notch. Hover for details.
struct SlimMeetingBar: View {
    var start: Date
    var end: Date
    var notchHeight: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { tl in
            let total = end.timeIntervalSince(start)
            let p = total > 0 ? min(1, max(0, tl.date.timeIntervalSince(start) / total)) : 0
            let over = total > 0 && tl.date > end
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(over ? Color(red: 1.0, green: 0.74, blue: 0.30) : Color(red: 0.15, green: 0.80, blue: 0.25))
                        .frame(width: total > 0 ? max(4, g.size.width * p) : g.size.width * 0.15)
                }
            }
            .frame(height: 3)
            .padding(.horizontal, 10)
            .padding(.top, notchHeight + 2)
            .padding(.bottom, 3)
        }
        .frame(maxWidth: .infinity)
    }
}
