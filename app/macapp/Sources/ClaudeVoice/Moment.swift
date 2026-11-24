// Moment — what matters on the island right now (plans/v6-island.md §6).
//
// One ranked list. The right ear, the compact wings and the detached bubbles all read it, so they can't
// disagree. Most urgent first:
//   1 agent asking       an agent is waiting on a permission prompt or needs you
//   2 meeting            starts within 10 min (not while you're already in a call)
//   3 live call          you're in a call now (no ear text: the call has its own surfaces)
//   4 someone waiting    a high-priority radar "waiting" item, any age
//   5 waiting 24 h       any radar "waiting" item older than a day
//   6 promise due today  skipped: there is no promises file yet
//   7 agent working      one or more agents running quietly
//   8 music              something is playing (no ear text; the wing shows the art, see D7)
// Rules: a screen share keeps counts and drops names and initials. Full screen keeps only "asking".
// `rank(_:)` is pure; `now(_:at:)` gathers the inputs from the model.

import SwiftUI

enum MomentKind: String, Equatable {
    case agentAsking = "agent-asking"
    case meeting
    case liveCall = "live-call"
    case waiting
    case waitingStale = "waiting-24h"
    case agentWorking = "agent-working"
    case music
}

struct MomentSlot: Identifiable {
    var kind: MomentKind
    var ear: EarItem?      // what the right ear says for this slot; nil means the slot has no ear text
    var tint: Color?       // state colour for the key-line (IslandMetrics.keyline); nil draws none
    var id: String { kind.rawValue }
}

struct MomentInputs {
    var sessions: [AgentSession]
    var meeting: MeetingState
    var upcoming: [RightEar.Upcoming]
    var waiting: [RadarItem]
    var music: NowPlaying?
    var sharing: Bool
    var fullscreen: Bool
    var now: Date
    var promoted: MomentKind?   // a bubble the user tapped: it moves to slot #1 while it is still live
}

enum Moment {
    /// Ranked slots for the model right now. `at` is the clock (tests and the minute tick pass it).
    static func now(_ model: NotchModel, at now: Date = Date()) -> [MomentSlot] {
        rank(MomentInputs(sessions: model.agents.sessions,
                          meeting: model.meeting,
                          upcoming: upcomingCached(now),
                          waiting: RadarStore.shared.lane("waiting"),
                          music: model.music,
                          sharing: model.sharing,
                          fullscreen: model.fullscreenBelow,
                          now: now,
                          promoted: model.momentPromoted))
    }

    /// Pure ranking. Keep the order above in step with the doc comment at the top of this file.
    static func rank(_ x: MomentInputs) -> [MomentSlot] {
        var out = ranked(x)
        // A tapped bubble moves to slot #1 (its ear text and key-line follow it).
        if let p = x.promoted, let i = out.firstIndex(where: { $0.kind == p }), i > 0 {
            out.insert(out.remove(at: i), at: 0)
        }
        return out
    }

    private static func ranked(_ x: MomentInputs) -> [MomentSlot] {
        var out: [MomentSlot] = []
        let share = x.sharing

        // 1. An agent is waiting on you.
        let needs = x.sessions.filter { $0.needsYou }
        if let first = needs.first {
            out.append(MomentSlot(kind: .agentAsking,
                                  ear: .agent(count: needs.count, project: share ? nil : first.project, session: first),
                                  tint: amber))
        }
        // Full screen: nothing but an agent asking.
        if x.fullscreen { return out }

        // 2. A meeting starts within ten minutes (not while you're already in one).
        if !x.meeting.active,
           let m = x.upcoming.filter({ $0.start > x.now && $0.start.timeIntervalSince(x.now) <= 600 })
                             .min(by: { $0.start < $1.start }) {
            let mins = max(1, Int(ceil(m.start.timeIntervalSince(x.now) / 60)))
            out.append(MomentSlot(kind: .meeting,
                                  ear: .meeting(minutes: mins,
                                                initials: share ? nil : m.attendees.first.flatMap(RightEar.initials),
                                                link: m.link),
                                  tint: mint))
        }

        // 3. You're in a call now.
        if x.meeting.active {
            out.append(MomentSlot(kind: .liveCall, ear: nil, tint: coral))
        }

        // 4. Someone is waiting on you: a high-priority item, any age.
        let waiting = x.waiting.sorted { $0.when < $1.when }
        let high = waiting.filter { $0.high }
        if let h = high.first {
            out.append(MomentSlot(kind: .waiting,
                                  ear: .waiting(count: high.count, initials: share ? nil : RightEar.initials(h.who),
                                                age: max(0, x.now.timeIntervalSince(h.when)),
                                                url: h.url.isEmpty ? nil : h.url),
                                  tint: violet))
        }

        // 5. Someone has waited on your reply for more than a day.
        let stale = waiting.filter { x.now.timeIntervalSince($0.when) > 86_400 }
        if let w = stale.first {
            out.append(MomentSlot(kind: .waitingStale,
                                  ear: .waiting(count: stale.count, initials: share ? nil : RightEar.initials(w.who),
                                                age: x.now.timeIntervalSince(w.when),
                                                url: w.url.isEmpty ? nil : w.url),
                                  tint: violet))
        }

        // 7. Agents running quietly.
        let working = x.sessions.filter { $0.state == .working }
        if !working.isEmpty {
            out.append(MomentSlot(kind: .agentWorking,
                                  ear: .working(count: working.count, project: share ? nil : working[0].project),
                                  tint: ion))
        }

        // 8. Music.
        if let song = x.music, song.playing {
            out.append(MomentSlot(kind: .music, ear: nil, tint: nil))
        }
        return out
    }

    /// The bubbles: slots #2 and #3, drawn detached from the island (Bubbles.swift).
    static func bubbles(_ slots: [MomentSlot]) -> [MomentSlot] { Array(slots.dropFirst().prefix(2)) }

    /// The first slot that has ear text, if any.
    static func earItem(_ slots: [MomentSlot]) -> EarItem? { slots.lazy.compactMap { $0.ear }.first }

    // MARK: - Logging (verify on device: `grep "moment:" ~/.jarvis/…`; logged on change only)

    private static var lastLine = ""

    /// Called after the model settles. Logs `moment: slots [agent-asking, meeting]` when the list changes.
    static func logIfChanged(_ model: NotchModel) {
        let slots = now(model)
        if let p = model.momentPromoted, !slots.contains(where: { $0.kind == p }) {
            model.momentPromoted = nil   // the promoted thing is over
        }
        let line = "moment: slots [" + slots.map { $0.kind.rawValue }.joined(separator: ", ") + "]"
        guard line != lastLine else { return }
        lastLine = line
        jarvisLog(line)
    }

    // MARK: - Agenda cache (the file is small, but this runs on every model change)

    private static var upcomingStore: (at: Date, items: [RightEar.Upcoming]) = (.distantPast, [])

    private static func upcomingCached(_ now: Date) -> [RightEar.Upcoming] {
        if now.timeIntervalSince(upcomingStore.at) > 30 || upcomingStore.at > now {
            upcomingStore = (now, RightEar.upcoming(now))
        }
        return upcomingStore.items
    }
}
