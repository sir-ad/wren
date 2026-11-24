// NotchRest — what the closed notch costs and covers while Jarvis rests.
//
// * RestEars: the compact resting layout. At most `NotchModel.ear` pt either side of the hardware
//   notch (every extra point hides a menu-bar status icon), the left ear alone on narrow screens.
// * NotchDisplay: which screen the island lives on (the built-in one, else the focused one) and
//   whether a full-screen app owns that screen right now.

import AppKit
import SwiftUI

struct RestEars: View {
    @ObservedObject var model: NotchModel

    private let amber = Color(red: 1.0, green: 0.74, blue: 0.30)
    private let green = Color(red: 0.15, green: 0.80, blue: 0.25)

    /// Only a running countdown or a call needs a clock; everything else is still.
    private var tick: Double? {
        switch model.liveStrip {
        case .countdown?: return 1
        case .meeting?: return 30
        default: return nil
        }
    }

    var body: some View {
        Group {
            if let tick {
                TimelineView(.periodic(from: .now, by: tick)) { tl in ears(model.earValue(tl.date)) }
            } else {
                ears(model.earValue())
            }
        }
        .frame(height: model.barHeight)
    }

    private func ears(_ value: String?) -> some View {
        let ear = NotchModel.ear
        let isHint: Bool = { if case .hint? = model.liveStrip { return true }; return false }()
        // One ear: it carries the value (the countdown, the time) unless the icon says more (a hint, music).
        let leftValue = !model.restRightEar && !isHint ? value : nil
        return HStack(spacing: 0) {
            Group {
                if let v = leftValue { valueText(v) } else { icon }
            }
            .frame(width: ear - 8)
            .padding(.leading, 8)                       // clear of the concave top corner
            Color.clear.frame(width: model.notchWidth)  // the camera
            if model.restRightEar, let v = value {
                valueText(v)
                    .frame(width: ear - 8)
                    .padding(.trailing, 8)
            }
        }
    }

    private var tint: Color {
        switch model.liveStrip {
        case .countdown(let i)?: return i.kind == .timer ? amber : model.dayPhase.accent
        case .meeting?: return green
        case .agents(let a)?: return a.done ? mint : amber
        default: return model.cards.contains { $0.draft != nil } ? amber : .white.opacity(0.85)
        }
    }

    private func valueText(_ s: String) -> some View {
        Text(s).font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundColor(tint.opacity(0.95))
            .lineLimit(1).minimumScaleFactor(0.75)
    }

    @ViewBuilder private var icon: some View {
        switch model.liveStrip {
        case .countdown(let i)?:
            Image(systemName: i.kind == .timer ? "timer" : "bell.fill")
                .font(.system(size: 11, weight: .semibold)).foregroundColor(tint)
        case .meeting?: InCallDot()
        case .music(let m)?:
            // v6 D7: a soft glow behind the music mark (plans §4). No album art yet: NowPlaying carries none.
            MusicBars(color: model.dayPhase.accent, playing: m.playing)
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(model.dayPhase.accent.opacity(0.35))
                        .blur(radius: 10)
                )
        case .agents(let a)?:
            Image(systemName: a.done ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                .font(.system(size: 11, weight: .semibold)).foregroundColor(tint)
        case .hint(let h)?:
            Image(systemName: h.symbol).font(.system(size: 11, weight: .semibold)).foregroundColor(model.dayPhase.accent)
        case nil:
            Reactor(mode: model.dayPhase == .night ? .sleep : .idle,
                    color: model.cards.contains { $0.draft != nil } ? amber : model.dayPhase.accent,
                    size: 18, running: false)
        }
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

    private let amber = Color(red: 1.0, green: 0.74, blue: 0.30)
    private let green = Color(red: 0.15, green: 0.80, blue: 0.25)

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
        return HStack(spacing: 9) {
            Reactor(mode: model.dayPhase == .night ? .sleep : .idle,
                    color: model.cards.contains { $0.draft != nil } ? amber : model.dayPhase.accent,
                    size: 18, running: false)
            Text(time)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundColor(.white.opacity(0.95))
                .fixedSize()
            if let n {
                Rectangle().fill(Color.white.opacity(0.2)).frame(width: 1, height: 12)
                Text(n.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.74))
                    .lineLimit(1).truncationMode(.tail)
                Text(n.when)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundColor(n.tint)
                    .fixedSize()
            } else if Memory.offRecord {
                Rectangle().fill(Color.white.opacity(0.2)).frame(width: 1, height: 12)
                Label("Off the record", systemImage: "eye.slash")
                    .font(.system(size: 12, weight: .medium)).foregroundColor(.white.opacity(0.74))
            }
            if n != nil, Memory.offRecord {
                Image(systemName: "eye.slash").font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.6))
                    .help("Off the record: nothing is being kept")
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 12).padding(.trailing, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([time, n?.spoken, Memory.offRecord ? "off the record" : nil].compactMap { $0 }.joined(separator: ". "))
    }
}
