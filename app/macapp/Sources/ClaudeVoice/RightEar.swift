// RightEar — the one thing worth saying on the right of the open rest header, or nothing.
//
// It replaces the clock (macOS already shows the time). The ranking lives in Moment.swift (plans/v6-island.md §6);
// `RightEar.pick` is the first slot that has ear text:
//   1. an agent needs you              → amber dot + project (click: jump to its terminal)
//   2. a meeting starts within 10 min  → countdown "6m" + first attendee's initials (click: open the call link)
//   3. someone is waiting on you (radar "waiting": high priority, or over 24 h) → initials + "waiting 2d" (click: the thread)
//   4. agents working quietly          → "2 working" or the project (no click)
//   otherwise → nil: an empty ear, no clock.
// During a screen share it shows counts only: no names, no initials.
// Updates: agent and radar changes redraw it through their observed objects. The one clock is a
// minute tick while the notch is visible (the meeting countdown and the wait ages); it pauses when hidden.

import AppKit
import SwiftUI

enum EarItem: Equatable {
    case agent(count: Int, project: String?, session: AgentSession?)
    case meeting(minutes: Int, initials: String?, link: String?)
    case waiting(count: Int, initials: String?, age: TimeInterval, url: String?)
    case working(count: Int, project: String?)
}

enum RightEar {
    /// Settings → Notch & Visuals → "Right ear": smart (default) or off.
    static var enabled: Bool { (UserDefaults.standard.string(forKey: "rightEar") ?? "smart") != "off" }

    struct Upcoming { var title: String; var start: Date; var attendees: [String]; var link: String? }

    static func pick(_ model: NotchModel, now: Date = Date()) -> EarItem? {
        guard enabled else { return nil }
        return Moment.earItem(Moment.now(model, at: now))
    }

    /// "Jordan Lee. Park" → "SK", "sam@example.com" → "P"; nil when there is no name.
    static func initials(_ name: String) -> String? {
        let base = name.contains("@") ? String(name.split(separator: "@").first ?? "") : name
        let parts = base.split(whereSeparator: { " ._-".contains($0) })
        guard !parts.isEmpty else { return nil }
        return parts.prefix(2).compactMap { $0.first.map { String($0).uppercased() } }.joined()
    }

    /// Today's agenda with attendees and the call link (pre-flight writes it).
    static func upcoming(_ now: Date) -> [Upcoming] {
        let p = NSString(string: "~/.jarvis/preflight/agenda.json").expandingTildeInPath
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
            guard let s = date(m["start"]) else { return nil }
            return Upcoming(title: m["title"] as? String ?? "Meeting", start: s,
                            attendees: (m["attendees"] as? [String]) ?? [],
                            link: (m["join_url"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
    }
}

struct RightEarView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject private var radar = RadarStore.shared   // redraw when the waiting lane changes

    private let amber = Color(red: 1.0, green: 0.74, blue: 0.30)

    var body: some View {
        TimelineView(.animation(minimumInterval: 60, paused: !model.visible)) { tl in
            let item = RightEar.pick(model, now: tl.date)
            Group {
                if let item {
                    // v6: a new kind of ear text arrives as a contentIn block (0.06 s after the shape).
                    content(item).id(Self.key(item)).transition(.contentIn)
                } else {
                    Color.clear.frame(width: 1, height: 1)   // nothing to say: an empty ear, no clock
                }
            }
            .animation(Motion.contentIn, value: item.map(Self.key))
        }
    }

    static func key(_ item: EarItem) -> String {
        switch item {
        case .agent: return "agent"
        case .meeting: return "meeting"
        case .waiting: return "waiting"
        case .working: return "working"
        }
    }

    @ViewBuilder private func content(_ item: EarItem) -> some View {
        switch item {
        case let .agent(count, project, session):
            Button { if let session { AgentWatch.jump(to: session) } } label: {
                HStack(spacing: 6) {
                    Circle().fill(amber).frame(width: 6, height: 6)
                    Text(project ?? (count == 1 ? "1 needs you" : "\(count) need you"))
                        .font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.86))
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .help("An agent needs you: jump to it")

        case let .meeting(minutes, initials, link):
            Button { if let link, let u = URL(string: link) { NSWorkspace.shared.open(u) } } label: {
                HStack(spacing: 6) {
                    Text("\(minutes)m")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(minutes <= 3 ? amber : .white.opacity(0.86))
                    if let initials { chip(initials) }
                }
            }
            .buttonStyle(.plain)
            .help("Starting soon: join the call")

        case let .working(count, project):
            HStack(spacing: 6) {
                Circle().fill(ion).frame(width: 6, height: 6)
                Text(project ?? (count == 1 ? "1 working" : "\(count) working"))
                    .font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.86))
                    .lineLimit(1)
            }
            .help("Agents are working")

        case let .waiting(count, initials, age, url):
            Button { if let url, let u = URL(string: url) { NSWorkspace.shared.open(u) } } label: {
                HStack(spacing: 6) {
                    if let initials { chip(initials) }
                    Text(Self.ageLabel(age, count: count))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(amber.opacity(0.95))
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .help("Waiting on your reply")
        }
    }

    /// "waiting 2d", "waiting 3h", "waiting 2d · 4" when several are waiting.
    static func ageLabel(_ age: TimeInterval, count: Int) -> String {
        let when = age >= 86_400 ? "\(Int(age / 86_400))d" : "\(max(1, Int(age / 3_600)))h"
        return count > 1 ? "waiting \(when) · \(count)" : "waiting \(when)"
    }

    private func chip(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.white.opacity(0.9))
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.white.opacity(0.14)))
    }
}
