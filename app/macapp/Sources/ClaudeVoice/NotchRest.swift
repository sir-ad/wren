// NotchRest — what the closed notch costs and covers while Jarvis rests.
//
// * RestEars: the compact resting layout. At most `NotchModel.ear` pt either side of the hardware
//   notch (every extra point hides a menu-bar status icon), the left ear alone on narrow screens.
// * NotchDisplay: which screen the island lives on (the built-in one, else the focused one) and
//   whether a full-screen app owns that screen right now.

import AppKit
import SwiftUI

/// The compact wings: slot #1 of the island state, balanced around the hardware notch.
/// Left: the thing's symbol (or a person's initials). Right: its value ("6m", "2d", a ticking clock, music bars).
/// Each half is as wide as its content needs (28–40 left, 28–56 right), snug to the notch, nothing padded between. On a narrow screen only the left
/// wing is drawn and it carries the value when there is one.
struct RestEars: View {
    @ObservedObject var model: NotchModel
    var ns: Namespace.ID

    var body: some View {
        Group {
            if let slot = model.island.wings { wings(slot) } else if let mood = model.eyesPeek { peekOnly(mood) }
        }
        .frame(height: model.barHeight)
    }

    /// Nothing live, but the eyes are peeking: the left wing alone, snug to the notch (Avatar.swift).
    private func peekOnly(_ mood: VisorMood) -> some View {
        HStack(spacing: 0) {
            PeekEyes(mood: mood, settled: !model.autoIsland).id(mood)
                .frame(width: model.island.widths(single: true).left)
                .transition(.opacity)
            Color.clear.frame(width: model.notchWidth)   // the camera
        }
        .accessibilityHidden(true)
    }

    private func wings(_ slot: MomentSlot) -> some View {
        let single = !model.restRightEar
        let w = model.island.widths(single: single)
        let valueOnLeft = single && slot.kind != .hint && slot.kind != .music && (slot.value != nil || slot.clock != nil)
        return HStack(spacing: 0) {
            Group {
                if let mood = model.eyesPeek {
                    PeekEyes(mood: mood, settled: !model.autoIsland).id(mood).transition(.opacity)   // a mood moment: the eyes stand in for the mark
                } else if valueOnLeft { WingValue(slot: slot) } else { WingMark(slot: slot, dayAccent: model.dayPhase.accent, ns: ns, art: model.music) }
            }
            .frame(width: w.left)
            Color.clear.frame(width: model.notchWidth)   // the camera
            if !single {
                WingValue(slot: slot, accent: model.dayPhase.accent)
                    .frame(width: w.right)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(slot.label)
    }
}

/// The key-line (plans §2): a 1 pt line just inside the island's edge, in the live thing's colour at 35%.
/// A new colour crossfades in (the old line fades out as the new one fades in); nothing at all is drawn when
/// there is no tint. It is a 2 pt stroke clipped to the shape, so only the inner half shows, and the top edge
/// (the screen's own edge) is masked off.
struct IslandKeyline: View {
    var tint: Color?
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var body: some View {
        ZStack {
            if let line = IslandMetrics.keyline(tint) {
                let shape = NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
                shape.stroke(line, lineWidth: IslandMetrics.keylineWidth * 2)
                    .clipShape(shape)
                    .mask(Rectangle().padding(.top, IslandMetrics.keylineWidth * 2))
                    .id(IslandKeyline.key(tint))
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(Motion.content, value: IslandKeyline.key(tint))
    }

    /// Colours aren't Hashable; the key is what a change of tint is detected by.
    static func key(_ c: Color?) -> String { c.map { "\($0.description)" } ?? "none" }
}

/// The left wing: what it is.
struct WingMark: View {
    let slot: MomentSlot
    var dayAccent: Color
    var ns: Namespace.ID
    /// The song now playing (for the album mark's cover).
    var art: NowPlaying? = nil

    var body: some View {
        Group {
            if slot.kind == .music {
                AlbumMark(color: dayAccent, artwork: art?.artwork, dominant: art?.dominant)
            } else if slot.kind == .liveCall {
                InCallDot()
            } else if let ini = slot.initials {
                Text(ini)
                    .font(Typo.micro).foregroundStyle(slot.tint ?? IslandInk.title)
                    .frame(width: IslandMetrics.avatarChip, height: IslandMetrics.avatarChip)
                    .background(Circle().fill(IslandMetrics.fill2))
            } else if slot.kind == .agentAsking {
                // Needs you: the one solid mark, so it reads at a glance.
                Image(systemName: slot.symbol)
                    .font(.system(size: IslandMetrics.glyph, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color.black)
                    .frame(width: IslandMetrics.askMark, height: IslandMetrics.askMark)
                    .background(Circle().fill(slot.tint ?? IslandInk.title))
            } else {
                Image(systemName: slot.symbol)
                    .font(.system(size: IslandMetrics.glyph, weight: .semibold, design: .rounded))
                    .foregroundStyle(slot.tint ?? IslandInk.title)
            }
        }
        .matchedGeometryEffect(id: slot.kind, in: ns)
        .id(slot.id)
        .transition(.islandIn)
    }
}

/// The right wing: how much / how long.
struct WingValue: View {
    let slot: MomentSlot
    var accent: Color = IslandColor.thinking

    var body: some View {
        Group {
            if let clock = slot.clock {
                switch clock {
                case .countdown(let end):
                    TimelineView(.periodic(from: .now, by: 1)) { tl in text(Self.countdown(end, tl.date)) }
                case .elapsed(let since):
                    TimelineView(.periodic(from: .now, by: 30)) { tl in text(Self.elapsed(since, tl.date)) }
                }
            } else if let v = slot.value {
                text(v)
            } else if slot.kind == .music {
                MusicBars(color: accent, playing: true)
            }
        }
        .id(slot.id)
        .transition(.islandIn)
    }

    private func text(_ s: String) -> some View {
        Text(s)
            .font(Typo.meta.weight(.semibold)).monospacedDigit()
            .contentTransition(.numericText())
            .foregroundStyle(slot.tint ?? IslandInk.title)
            .lineLimit(1).minimumScaleFactor(IslandMetrics.minTextScale)
    }

    /// "4:59", "1h05m".
    static func countdown(_ end: Date, _ now: Date) -> String {
        let s = max(0, Int(end.timeIntervalSince(now)))
        return s >= 3600 ? "\(s / 3600)h\(String(format: "%02d", s % 3600 / 60))m" : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// "12m", "1h".
    static func elapsed(_ since: Date, _ now: Date) -> String {
        let m = max(1, Int(now.timeIntervalSince(since) / 60))
        return m >= 60 ? "\(m / 60)h" : "\(m)m"
    }
}

/// Now playing in the left wing: the cover at 20 pt (radius 4) with a soft glow behind it in the cover's dominant
/// colour (blur 10, 35%). Until the cover arrives (or when the player has none) a tile in the day's accent stands in,
/// same size, same glow.
struct AlbumMark: View {
    var color: Color
    var artwork: NSImage? = nil
    /// The cover's colour; nil falls back to `color`.
    var dominant: Color? = nil

    var body: some View {
        let glow = dominant ?? color
        let shape = RoundedRectangle(cornerRadius: IslandMetrics.artRadius, style: .continuous)
        Group {
            if let artwork {
                Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: IslandMetrics.art, height: IslandMetrics.art)
                    .clipShape(shape)
                    .transition(.opacity)
            } else {
                shape
                    .fill(LinearGradient(colors: [color.opacity(0.95), color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: IslandMetrics.art, height: IslandMetrics.art)
                    .overlay(Image(systemName: "music.note")
                        .font(.system(size: IslandMetrics.glyph, weight: .bold, design: .rounded)).foregroundStyle(Color.black.opacity(0.55)))
                    .transition(.opacity)
            }
        }
        .background(
            shape.fill(glow.opacity(IslandMetrics.albumGlowOpacity))
                .blur(radius: IslandMetrics.albumGlowBlur)
        )
        .animation(Motion.content, value: artwork != nil)
    }
}

enum NotchDisplay {
    static func displayID(_ s: NSScreen) -> CGDirectDisplayID? {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// The built-in display (lid open), else the display you're working on, else any.
    static func preferred() -> NSScreen? {
        NSScreen.screens.first { displayID($0).map { CGDisplayIsBuiltin($0) != 0 } ?? false }
            ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Whether the space showing on `screen` right now is a full-screen app's.
    /// Asked only when the space or the frontmost app changes, never on a clock.
    static func isFullscreen(_ screen: NSScreen) -> Bool {
        guard let id = displayID(screen),
              let spaces = CGSCopyManagedDisplaySpaces(CGSMainConnectionID())?.takeRetainedValue() as? [[String: Any]]
        else { return false }
        let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
        for d in spaces {
            let name = d["Display Identifier"] as? String
            // "Main" when displays share one set of spaces.
            guard name == "Main" || name == uuid || spaces.count == 1 else { continue }
            let current = d["Current Space"] as? [String: Any]
            return (current?["type"] as? Int) == 4   // 0 = desktop, 4 = full-screen app
        }
        return false
    }
}

// The window server's own space list (the same call Mission Control-aware tools use). Public API
// has no way to ask "is this display showing a full-screen space".
@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopyManagedDisplaySpaces") private func CGSCopyManagedDisplaySpaces(_ cid: Int32) -> Unmanaged<CFArray>?

// MARK: - The resting line (Macs without a notch)

/// Between turns on a Mac without a notch the island sits in the empty middle of the menu bar, so it can say a
/// little more than an ear: the time, and your next meeting in plain words. "◉ 9:42 │ Payroll sync in 48m".
/// It ticks once a minute, on the minute; nothing else moves.
struct RestLine: View {
    @ObservedObject var model: NotchModel

    private let amber = IslandColor.asking
    private let green = IslandColor.call

    struct Next { let title: String; let when: String; let spoken: String; let tint: Color }

    /// The island's width for this content (title room only when there's a meeting to name).
    static func width(_ m: NotchModel) -> CGFloat {
        nextMeeting(Date()) != nil || Memory.offRecord ? 340 : 112
    }

    /// Your locale's clock ("h:mm" or "HH:mm") without the AM/PM marker.
    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("jmm")
        f.dateFormat = f.dateFormat.replacingOccurrences(of: "a", with: "").replacingOccurrences(of: "\u{202F}", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return f
    }()

    static func nextMeeting(_ now: Date) -> (title: String, start: Date, end: Date)? {
        AgendaNow.meetings(now: now).filter { $0.end > now }.min { $0.start < $1.start }
    }

    private func next(_ now: Date) -> Next? {
        guard let m = Self.nextMeeting(now) else { return nil }
        let title = Self.shorten(m.title)
        let mins = Int(ceil(m.start.timeIntervalSince(now) / 60))
        if m.start <= now { return Next(title: title, when: "now", spoken: "\(title), now", tint: green) }
        if mins <= 10 { return Next(title: title, when: "in \(mins)m", spoken: "\(title) in \(mins) minutes", tint: amber) }
        if mins < 60 { return Next(title: title, when: "in \(mins)m", spoken: "\(title) in \(mins) minutes", tint: model.dayPhase.accent) }
        if mins < 180 {
            let h = mins / 60, r = mins % 60
            return Next(title: title, when: r == 0 ? "in \(h)h" : "in \(h)h \(r)m", spoken: "\(title) in \(h) hours \(r) minutes",
                        tint: model.dayPhase.accent)
        }
        let at = m.start.formatted(date: .omitted, time: .shortened)
        return Next(title: title, when: "at \(at)", spoken: "\(title) at \(at)", tint: .white.opacity(0.62))
    }

    /// "Payroll Sync | Weekly (Mandatory)" → "Payroll Sync"; long titles end with an ellipsis in the view.
    static func shorten(_ t: String) -> String {
        var s = t.components(separatedBy: CharacterSet(charactersIn: "|(")).first ?? t
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? t : s
    }

    var body: some View {
        TimelineView(.everyMinute) { tl in line(tl.date) }
            .frame(height: model.barHeight)
    }

    private func line(_ now: Date) -> some View {
        let n = next(now)
        // "9:53", not "9:53 AM": the hour of the day is obvious from where you are in it.
        let time = Self.clock.string(from: now)
        return HStack(spacing: IslandMetrics.rowGap) {
            Reactor(mode: model.dayPhase == .night ? .sleep : .idle,
                    color: model.cards.contains { $0.draft != nil } ? amber : model.dayPhase.accent,
                    size: 18, running: false)
            Text(time)
                .font(Typo.body.weight(.semibold)).islandNumber()
                .foregroundStyle(IslandInk.title)
                .fixedSize()
            if let n {
                Rectangle().fill(IslandMetrics.fill3).frame(width: IslandMetrics.keylineWidth, height: IslandMetrics.glyph)
                Text(n.title)
                    .font(Typo.meta).foregroundStyle(IslandInk.body)
                    .lineLimit(1).truncationMode(.tail)
                Text(n.when)
                    .font(Typo.meta.weight(.semibold)).islandNumber()
                    .foregroundStyle(n.tint)
                    .fixedSize()
            } else if Memory.offRecord {
                Rectangle().fill(IslandMetrics.fill3).frame(width: IslandMetrics.keylineWidth, height: IslandMetrics.glyph)
                Label("Off the record", systemImage: "eye.slash")
                    .font(Typo.meta).foregroundStyle(IslandInk.body)
            }
            if n != nil, Memory.offRecord {
                Image(systemName: "eye.slash").font(.system(size: IslandMetrics.actionGlyph, weight: .semibold, design: .rounded)).foregroundStyle(IslandInk.meta)
                    .help("Off the record: nothing is being kept")
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, IslandMetrics.rowInset).padding(.trailing, IslandMetrics.pad)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([time, n?.spoken, Memory.offRecord ? "off the record" : nil].compactMap { $0 }.joined(separator: ". "))
    }
}
