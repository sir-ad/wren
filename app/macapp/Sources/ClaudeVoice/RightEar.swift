// RightEar — the one thing worth saying on the right of the open rest header, or nothing.
//
// It replaces the clock (macOS already shows the time). `RightEar.pick` chooses by priority:
//   1. an agent needs you              → amber dot + project (click: jump to its terminal)
//   2. a meeting starts within 10 min  → countdown "6m" + first attendee's initials (click: open the call link)
//   3. someone has waited on your reply for over 24 h (radar "waiting" lane) → initials + "waiting 2d" (click: the thread)
//   4. a promise due today: no promises file exists yet, so skipped
//   5. held items while focusing: no focus-hold queue exists yet, so skipped
//   otherwise → nil: an empty ear, no clock.
// During a screen share it shows counts only: no names, no initials.
// Updates: agent and radar changes redraw it through their observed objects. The one clock is a
// minute tick while the notch is visible (the meeting countdown and the wait ages); it pauses when hidden.

import AppKit
import SwiftUI

enum EarItem: Equatable {
    case agent(count: Int, project: String?, session: AgentSession?)
    case meeting(minutes: Int, initials: String?, link: String?)
    case waiting(count: Int, initials: String?, days: Int, url: String?)
}

enum RightEar {
    /// Settings → Notch & Visuals → "Right ear": smart (default) or off.
    static var enabled: Bool { (UserDefaults.standard.string(forKey: "rightEar") ?? "smart") != "off" }

    struct Upcoming { var title: String; var start: Date; var attendees: [String]; var link: String? }

    static func pick(_ model: NotchModel, now: Date = Date()) -> EarItem? {
        guard enabled else { return nil }
        let share = model.sharing

        // 1. An agent is waiting on you.
        let needs = model.agents.needs
        if let first = needs.first {
            return .agent(count: needs.count, project: share ? nil : first.project, session: first)
        }

        // 2. A meeting starts within ten minutes (not while you're already in a call).
        if !model.meeting.active,
           let m = upcoming(now).filter({ $0.start > now && $0.start.timeIntervalSince(now) <= 600 })
                                .min(by: { $0.start < $1.start }) {
            let mins = max(1, Int(ceil(m.start.timeIntervalSince(now) / 60)))
            return .meeting(minutes: mins, initials: share ? nil : m.attendees.first.flatMap(initials), link: m.link)
        }

        // 3. Someone has been waiting on your reply for more than a day.
        let waiting = RadarStore.shared.lane("waiting")
            .filter { now.timeIntervalSince($0.when) > 86_400 }
            .sorted { $0.when < $1.when }
        if let w = waiting.first {
            let days = max(1, Int(now.timeIntervalSince(w.when) / 86_400))
            return .waiting(count: waiting.count, initials: share ? nil : initials(w.who),
                            days: days, url: w.url.isEmpty ? nil : w.url)
        }
        return nil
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
            if let item = RightEar.pick(model, now: tl.date) {
                content(item)
            } else {
                Color.clear.frame(width: 1, height: 1)   // nothing to say: an empty ear, no clock
            }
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

        case let .waiting(count, initials, days, url):
            Button { if let url, let u = URL(string: url) { NSWorkspace.shared.open(u) } } label: {
                HStack(spacing: 6) {
                    if let initials { chip(initials) }
                    Text(count > 1 ? "waiting \(days)d · \(count)" : "waiting \(days)d")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(amber.opacity(0.95))
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .help("Waiting on your reply")
        }
    }

    private func chip(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.white.opacity(0.9))
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.white.opacity(0.14)))
    }
}
