// Moment — what matters on the island right now (plans/v6-island.md §6).
//
// One ranked list. The right ear, the compact wings and the detached bubbles all read it, so they can't
// disagree. Most urgent first:
//   1 agent asking       an agent is waiting on a permission prompt or needs you
//   2 agent done         an agent just finished (a moment)
//   3 countdown          a timer, reminder or keep-awake you set
//   4 meeting            starts within 10 min (not while you're already in a call)
//   5 live call          you're in a call now
//   6 hint               Jarvis has a suggestion for what you're doing
//   7 someone waiting    a high-priority radar "waiting" item, any age; else one that has waited over 24 h
//   8 card               a card the island would label ("In 2 min · Standup")
//   9 agent working      one or more agents running quietly
//  10 music              the song just changed (the rest of the time it lives in NOW on Home)
// Rules: a screen share keeps counts and drops names and initials. Full screen keeps only "asking".
// `rank(_:)` is pure. The model calls `state(_:)` once per change and stores it as `model.island` (IslandState):
// the wings, the bubbles, the key-line and Home's NEXT all read that, so they can't disagree and no view
// recomputes the ranking.

import SwiftUI

enum MomentKind: String, Equatable {
    case agentAsking = "agent-asking"
    case agentDone = "agent-done"
    case countdown
    case meeting
    case liveCall = "live-call"
    case hint
    case waiting
    case waitingStale = "waiting-24h"
    case card
    case agentWorking = "agent-working"
    case music
}

/// A value in a wing that changes every second, drawn by a `TimelineView` only for that wing.
enum WingClock: Equatable {
    case countdown(end: Date)      // "4:59"
    case elapsed(since: Date)      // "12m"
}

struct MomentSlot: Identifiable, Equatable {
    var kind: MomentKind
    var ear: EarItem?      // what the right ear says for this slot; nil means the slot has no ear text
    var tint: Color?       // state colour for the key-line (IslandMetrics.keyline); nil draws none
    var symbol: String = ""        // SF Symbol: the left wing and the bubble
    var initials: String? = nil    // a person: the left wing shows these instead of the symbol
    var title: String? = nil       // what it is called: the meeting, the person (NEXT on Home)
    var count: Int = 1             // how many things it stands for (a bubble shows a badge over one)
    var value: String? = nil       // the right wing's text ("6m", "2d", "3"); nil: the kind's own mark (music bars)
    var clock: WingClock? = nil    // the value ticks: the right wing is drawn from the clock instead
    var label: String = ""         // help text and the accessibility label
    var id: String { kind.rawValue }
}

/// Everything the closed island and the hover read, derived once per change (NotchModel.refreshIsland).
/// Views never call `Moment.now`; they read `model.island`.
struct IslandState: Equatable {
    var slots: [MomentSlot] = []
    /// Slot #1 is the wings; slots #2 and #3 are bubbles.
    var wings: MomentSlot? { slots.first }
    var bubbles: [MomentSlot] { Moment.bubbles(slots) }
    var bubbleCount: Int { bubbles.count }
    /// The key-line colour of whatever holds the wings; nil draws none.
    var tint: Color? { slots.first?.tint }
    /// Left 28–40 (symbol or initials), right 28–56 (value), each snug to its content.
    var wingWidths: (left: CGFloat, right: CGFloat) = (IslandMetrics.wingLeft.lowerBound, IslandMetrics.wingRight.lowerBound)
    /// The widths actually drawn: on a narrow screen one wing carries both mark and value.
    func widths(single: Bool) -> (left: CGFloat, right: CGFloat) {
        single ? (max(wingWidths.left, wingWidths.right), 0) : wingWidths
    }

    static func == (a: IslandState, b: IslandState) -> Bool {
        a.slots == b.slots && a.wingWidths.left == b.wingWidths.left && a.wingWidths.right == b.wingWidths.right
    }
}

struct MomentInputs {
    var sessions: [AgentSession]
    var finished: String? = nil          // an agent just finished (its project)
    var meeting: MeetingState
    var upcoming: [RightEar.Upcoming]
    var waiting: [RadarItem]
    var music: NowPlaying?
    var musicPeek: Bool = false          // the song just changed: the music slot shows for a moment
    var countdown: LiveItem? = nil       // the soonest timer, reminder or keep-awake
    var hint: NotchHint? = nil
    var cardLabel: String? = nil         // a card the closed island would label ("In 2 min · Standup")
    var sharing: Bool
    var fullscreen: Bool
    var now: Date
    var promoted: MomentKind?   // a bubble the user tapped: it moves to slot #1 while it is still live
}

enum Moment {
    /// Gathers the inputs from the model. Only `NotchModel.refreshIsland` calls this (on change, never from a view body).
    static func inputs(_ model: NotchModel, at now: Date = Date()) -> MomentInputs {
        let timer = model.liveItems.filter { $0.end > now && ($0.kind == .timer || $0.kind == .awake || $0.end.timeIntervalSince(now) < 600) }
            .min(by: { $0.end < $1.end })
        return MomentInputs(sessions: model.agents.sessions,
                            finished: model.agents.finished,
                            meeting: model.meeting,
                            upcoming: upcomingCached(now),
                            waiting: RadarStore.shared.lane("waiting"),
                            music: model.music,
                            musicPeek: model.musicPeek,
                            countdown: timer,
                            hint: model.hint,
                            cardLabel: model.restLabel,
                            sharing: model.sharing,
                            fullscreen: model.fullscreenBelow,
                            now: now,
                            promoted: model.momentPromoted)
    }

    /// The island state for the model right now: ranked slots plus the wing widths.
    static func state(_ model: NotchModel, at now: Date = Date()) -> IslandState {
        state(rank(inputs(model, at: now)), narrow: model.narrowScreen && !model.noNotch)
    }

    static func state(_ slots: [MomentSlot], narrow: Bool = false) -> IslandState {
        var s = IslandState(slots: slots)
        guard var w = slots.first else { return s }
        // A wing never shows an ellipsis: a value too wide for the right wing (even squeezed to `minTextScale`)
        // becomes the count when there is more than one thing, else nothing (the icon alone).
        let room = IslandMetrics.wingRight.upperBound - 2 * IslandMetrics.wingInset
        if let v = w.value, IslandMetrics.textWidth(v) * IslandMetrics.minTextScale > room {
            w.value = w.count > 1 ? "\(w.count)" : nil
            s.slots[0] = w
        }
        // A solid mark or a person's initials is a bigger shape: it gets the wide wing.
        let big = w.initials != nil || w.kind == .agentAsking
        let left = big ? IslandMetrics.wingLeft.upperBound : IslandMetrics.wingLeft.lowerBound + IslandMetrics.wingLeftGlyphExtra
        let right: CGFloat
        if let v = w.value ?? (w.clock != nil ? "00:00" : nil) {
            right = min(max(IslandMetrics.textWidth(v) + 2 * IslandMetrics.wingInset, IslandMetrics.wingRight.lowerBound),
                        IslandMetrics.wingRight.upperBound)
        } else {
            right = IslandMetrics.wingRight.lowerBound
        }
        s.wingWidths = (min(left, IslandMetrics.wingLeft.upperBound), right)
        return s
    }

    /// Pure ranking. Keep the order above in step with the doc comment at the top of this file.
    static func rank(_ x: MomentInputs) -> [MomentSlot] {
        var out = ranked(x)
        // A tapped bubble moves to slot #1 (its wing and key-line follow it).
        if let p = x.promoted, let i = out.firstIndex(where: { $0.kind == p }), i > 0 {
            out.insert(out.remove(at: i), at: 0)
        }
        return out
    }

    /// The longest label a wing carries (characters). A wing never shows an ellipsis: a label either fits whole or is
    /// replaced by a count, or by the icon alone.
    static let wingLabelMax = 7

    /// A short name for the agent in the right wing: the project's first word ("payroll-api" → "payroll"), else the first
    /// word of its title ("Refactor"), each only when it is ≤ 7 characters. nil when neither fits (the caller shows a count
    /// or only the icon). Never a truncated word.
    static func wingLabel(project: String, title: String?) -> String? {
        func firstWord(_ s: String, splitting seps: CharacterSet) -> String {
            s.components(separatedBy: seps).first { !$0.isEmpty } ?? ""
        }
        let seps = CharacterSet(charactersIn: "-_./ ").union(.whitespacesAndNewlines)
        let abbr = firstWord(project, splitting: seps)
        if !abbr.isEmpty, abbr.count <= wingLabelMax { return abbr }
        let word = firstWord(title ?? "", splitting: seps.union(.punctuationCharacters))
        if !word.isEmpty, word.count <= wingLabelMax { return word }
        return nil
    }

    private static func ranked(_ x: MomentInputs) -> [MomentSlot] {
        var out: [MomentSlot] = []
        let share = x.sharing

        // 1. An agent is waiting on you.
        let needs = x.sessions.filter { $0.needsYou }
        if let first = needs.first {
            out.append(MomentSlot(kind: .agentAsking,
                                  ear: .agent(count: needs.count, project: share ? nil : first.project, session: first),
                                  tint: IslandColor.asking, symbol: "exclamationmark",
                                  count: needs.count,
                                  value: needs.count > 1 || share ? "\(needs.count)" : wingLabel(project: first.project, title: first.title),
                                  label: needs.count == 1 ? "An agent needs you" : "\(needs.count) agents need you"))
        }
        // Full screen: nothing but an agent asking.
        if x.fullscreen { return out }

        // 2. An agent finished a moment ago.
        if needs.isEmpty, let f = x.finished {
            out.append(MomentSlot(kind: .agentDone, ear: nil, tint: IslandColor.done, symbol: "checkmark",
                                  value: "Done", label: share ? "An agent is done" : "\(f) is done"))
        }

        // 3. A timer, reminder or keep-awake you set.
        if let t = x.countdown {
            let symbol = t.kind == .timer ? "timer" : (t.kind == .reminder ? "bell.fill" : "cup.and.saucer.fill")
            out.append(MomentSlot(kind: .countdown, ear: nil, tint: IslandColor.thinking, symbol: symbol,
                                  value: t.isOpenEnded ? "On" : nil,
                                  clock: t.isOpenEnded ? nil : .countdown(end: t.end),
                                  label: t.label))
        }

        // 4. A meeting starts within ten minutes (not while you're already in one).
        if !x.meeting.active,
           let m = x.upcoming.filter({ $0.start > x.now && $0.start.timeIntervalSince(x.now) <= 600 })
                             .min(by: { $0.start < $1.start }) {
            let mins = max(1, Int(ceil(m.start.timeIntervalSince(x.now) / 60)))
            let ini = share ? nil : m.attendees.first.flatMap(RightEar.initials)
            out.append(MomentSlot(kind: .meeting,
                                  ear: .meeting(minutes: mins, initials: ini, link: m.link),
                                  tint: IslandColor.done, symbol: "video.fill", title: share ? nil : m.title, value: "\(mins)m",
                                  label: share ? "A meeting starts in \(mins) min" : "\(m.title) in \(mins) min"))
        }

        // 5. You're in a call now.
        if x.meeting.active {
            out.append(MomentSlot(kind: .liveCall, ear: nil, tint: IslandColor.call, symbol: "phone.fill",
                                  clock: x.meeting.since.map { .elapsed(since: $0) },
                                  label: share ? "In a call" : (x.meeting.title ?? x.meeting.app ?? "In a call")))
        }

        // 6. Jarvis has a suggestion for what you're doing.
        if let h = x.hint, !share {
            out.append(MomentSlot(kind: .hint, ear: nil, tint: IslandColor.thinking, symbol: h.symbol, value: "Ask", label: h.text))
        }

        // 7. Someone is waiting on you: a high-priority item, any age. 8. Anyone who has waited over a day.
        // One person is one slot: a stale item that is already the high-priority one is not shown twice.
        let waiting = x.waiting.sorted { $0.when < $1.when }
        let high = waiting.filter { $0.high }
        func waitSlot(_ kind: MomentKind, _ list: [RadarItem]) -> MomentSlot? {
            guard let w = list.first else { return nil }
            let age = max(0, x.now.timeIntervalSince(w.when))
            let ini = share ? nil : RightEar.initials(w.who)
            return MomentSlot(kind: kind,
                              ear: .waiting(count: list.count, initials: ini, age: age, url: w.url.isEmpty ? nil : w.url),
                              tint: IslandColor.memory, symbol: "person.fill", initials: ini, title: share ? nil : w.who, count: list.count,
                              value: RightEar.ageShort(age) + (list.count > 1 ? " ·\(list.count)" : ""),
                              label: share ? "Someone is waiting on you" : "\(w.who) is waiting on you")
        }
        if let s = waitSlot(.waiting, high) { out.append(s) }
        let used = Set(high.map { $0.id })
        let stale = waiting.filter { x.now.timeIntervalSince($0.when) > 86_400 && !used.contains($0.id) }
        if let s = waitSlot(.waitingStale, stale) { out.append(s) }

        // 9. A card that carries a time ("In 2 min · Standup", an alert), unless the meeting slot already says it.
        if let c = x.cardLabel, !out.contains(where: { $0.kind == .meeting }) {
            out.append(MomentSlot(kind: .card, ear: nil, tint: IslandColor.thinking, symbol: c == "Off the record" ? "eye.slash" : "bell.fill",
                                  value: NotchModel.timeLead(c), label: share ? "Something needs you" : c))
        }

        // 10. Agents running quietly.
        let working = x.sessions.filter { $0.state == .working }
        if !working.isEmpty {
            out.append(MomentSlot(kind: .agentWorking,
                                  ear: .working(count: working.count, project: share ? nil : working[0].project),
                                  tint: IslandColor.thinking, symbol: "circle.lefthalf.filled", count: working.count, value: "\(working.count)",
                                  label: working.count == 1 ? "An agent is working" : "\(working.count) agents are working"))
        }

        // 11. Music, only while the song has just changed (it lives in NOW on Home the rest of the time).
        if x.musicPeek, let song = x.music, song.playing {
            out.append(MomentSlot(kind: .music, ear: nil, tint: nil, symbol: "music.note", label: song.title))
        }
        return out
    }

    /// The bubbles: slots #2 and #3, drawn detached from the island (Bubbles.swift).
    static func bubbles(_ slots: [MomentSlot]) -> [MomentSlot] { Array(slots.dropFirst().prefix(2)) }

    /// The first slot that has ear text, if any.
    static func earItem(_ slots: [MomentSlot]) -> EarItem? { slots.lazy.compactMap { $0.ear }.first }

    // MARK: - Logging (verify on device: `grep "moment:" ~/.jarvis/…`; logged on change only)

    private static var lastLine = ""

    /// Logs `moment: slots [agent-asking, meeting]` when the list changes.
    static func log(_ slots: [MomentSlot]) {
        let line = "moment: slots [" + slots.map { $0.kind.rawValue }.joined(separator: ", ") + "]"
        guard line != lastLine else { return }
        lastLine = line
        jarvisLog(line)
    }

    // MARK: - Agenda cache (the file is small, but this runs on every change)

    private static var upcomingStore: (at: Date, items: [RightEar.Upcoming]) = (.distantPast, [])

    private static func upcomingCached(_ now: Date) -> [RightEar.Upcoming] {
        if now.timeIntervalSince(upcomingStore.at) > 30 || upcomingStore.at > now {
            upcomingStore = (now, RightEar.upcoming(now))
        }
        return upcomingStore.items
    }
}
