// Avatar — Jarvis at rest: "the visor".
//
// The black island *is* the face. Jarvis is two glowing pill eyes in the left wing (EVE from WALL-E),
// and every mood is told by eye shape alone: no body, no mouth, no sparkles.
//
//   idle        two pills, the state colour at 90%, a soft glow
//   blink       scaleY 0.12 for 90 ms, every 3–7 s (a chain of one-shots, never a timer loop)
//   look        the eyes follow the pointer when it is within 200 pt (max 1.5 pt of travel)
//   listening   taller and brighter; the height follows the mic level (20 Hz, only while listening)
//   thinking    a slow scan left ↔ right (one 1.2 s lap, only while thinking and visible)
//   happy       ^ ^ for 1.2 s and a 2 pt hop (an agent finished)
//   needs you   amber, a double blink, then a hold
//   sleepy      thin lines (night, or 30 min untouched, and only when nothing is live)
//   surprised   circles (something is being dragged over the notch)
//
// Click: a squash (scaleY 0.7 → 1.1 → 1) and the notch opens. Reduce Motion: shapes swap on the 0.15 s ease
// of `Motion.interactive`; no follow, no scan, no blink, no hop, no squash.
// Peek (closed notch): the bare notch stays bare. Eyes appear in the left wing only for a mood moment: ^ ^ when an
// agent finishes, amber with a double blink when one needs you, a squash when you click the notch. Then they go
// (`NotchModel.peekEyes`, `PeekEyes`). Reduce Motion: they fade in and out, nothing moves.
// Idle is static: there is no TimelineView in this file. The only things that ever run are one-shot
// dispatches (blink, happy, sleepy) and the thinking scan, which stops the moment it is not thinking.

import Combine
import SwiftUI

enum VisorMood: String, CaseIterable, Identifiable {
    case idle, listening, thinking, happy, needs, sleepy, surprised
    var id: String { rawValue }
}

/// Every number the face is drawn from. Nothing in the views below is a literal.
enum Visor {
    // The pill
    static let eyeWidth: CGFloat = 3.5
    static let eyeHeight: CGFloat = 7
    static let eyeGap: CGFloat = 4
    static var pitch: CGFloat { eyeWidth + eyeGap }               // centre to centre
    static let cell = CGSize(width: 12, height: 14)               // one eye's drawing frame
    /// The avatar's hit area (the left wing is wider; this is what the click and the layout see).
    static let box = CGSize(width: 22, height: 22)

    // Moods
    static let listenHeight: CGFloat = 9
    static let listenSwing: CGFloat = 3                          // extra height at full mic level
    static let happyHalfSpan: CGFloat = 2.2
    static let happyBend: CGFloat = -2.2                         // negative = apex up (^)
    static let happyThick: CGFloat = 2.1
    static let sleepHalfSpan: CGFloat = 1.9
    static let sleepBend: CGFloat = 0.6
    static let sleepThick: CGFloat = 1.5
    static let sleepOpacity: Double = 0.55
    static let surpriseThick: CGFloat = 5.5

    // Glow and ink
    static let idleOpacity: Double = 0.9
    static let glowRadius: CGFloat = 4
    static let glowOpacity: Double = 0.6

    // Motion
    static let blinkScale: CGFloat = 0.12
    static let blinkHold: TimeInterval = 0.09
    static let blinkEvery: ClosedRange<TimeInterval> = 3...7
    static let doubleBlinkGap: TimeInterval = 0.22
    static let lookRange: CGFloat = 200
    static let lookTravel: CGFloat = 1.5
    /// How `Gaze` normalises the pointer (NotchHUD): x over 260 pt, y over 160 pt.
    static let gazeSpan = CGSize(width: 260, height: 160)
    static let scanTravel: CGFloat = 2
    static let scanHalfLap: TimeInterval = 0.6
    static let hop: CGFloat = 2
    static let hopHold: TimeInterval = 0.14
    static let happyFor: TimeInterval = 1.2
    static let sleepyAfter: TimeInterval = 30 * 60
    static let micInterval: TimeInterval = 1.0 / 20
    static let squashDown: CGFloat = 0.7
    static let squashUp: CGFloat = 1.1
    static let squashStep: TimeInterval = 0.09

    // Peek at rest: how long the eyes stay in the left wing for each moment (the ^ ^ itself holds `happyFor`).
    static let peekHappy: TimeInterval = happyFor + 0.35
    static let peekNeeds: TimeInterval = 1.8
    static let peekClick: TimeInterval = 1.0
    /// The eyes settle into the shape a beat after they appear, so the change is seen.
    static let peekSettle: TimeInterval = 0.12
}

// MARK: - The face (pure: gallery and the live avatar both draw this)

struct VisorFace: View {
    var mood: VisorMood = .idle
    /// Mic level 0…1 (only listening reads it).
    var level: CGFloat = 0
    /// Pointer follow, in points (already clamped).
    var look: CGPoint = .zero
    /// Thinking scan offset, in points.
    var scan: CGFloat = 0
    var blink = false
    var squash: CGFloat = 1
    var hop: CGFloat = 0
    /// Overrides the glow style (the gallery shows Aurora next to Mono); nil = the user's setting.
    var glow: GlowStyle?

    var body: some View {
        let shape = Self.shape(mood, level: level)
        let tint = Self.tint(mood, glow)
        ZStack {
            EyeGlyph(look: shape).fill(tint).frame(width: Visor.cell.width, height: Visor.cell.height)
                .offset(x: -Visor.pitch / 2)
            EyeGlyph(look: shape).fill(tint).frame(width: Visor.cell.width, height: Visor.cell.height)
                .offset(x: Visor.pitch / 2)
        }
        .shadow(color: tint.opacity(Visor.glowOpacity), radius: Visor.glowRadius)
        .scaleEffect(x: 1, y: blink ? Visor.blinkScale : squash)
        .animation(.easeInOut(duration: Visor.blinkHold), value: blink)
        .offset(x: look.x + scan, y: look.y + hop)
        .animation(Motion.interactive, value: look)
        .animation(Motion.interactive, value: hop)
        .animation(Motion.interactive, value: squash)
        .animation(Motion.state, value: level)
        .animation(Motion.interactive, value: mood)
        .frame(width: Visor.box.width, height: Visor.box.height)
        .contentShape(Rectangle())
    }

    /// The eye's shape for a mood.
    static func shape(_ m: VisorMood, level: CGFloat) -> EyeLook {
        let pill = EyeLook(span: (Visor.eyeHeight - Visor.eyeWidth) / 2, angle: .pi / 2, bend: 0, thick: Visor.eyeWidth)
        switch m {
        case .idle, .thinking, .needs:
            return pill
        case .listening:
            let h = Visor.listenHeight + Visor.listenSwing * max(0, min(1, level))
            return EyeLook(span: (h - Visor.eyeWidth) / 2, angle: .pi / 2, bend: 0, thick: Visor.eyeWidth)
        case .happy:
            return EyeLook(span: Visor.happyHalfSpan, angle: 0, bend: Visor.happyBend, thick: Visor.happyThick)
        case .sleepy:
            return EyeLook(span: Visor.sleepHalfSpan, angle: 0, bend: Visor.sleepBend, thick: Visor.sleepThick)
        case .surprised:
            return EyeLook(span: 0.01, angle: .pi / 2, bend: 0, thick: Visor.surpriseThick)
        }
    }

    /// The eye's colour for a mood. Hue is only ever state; the glow style (Aurora / Ember / Mono) decides which.
    static func tint(_ m: VisorMood, _ style: GlowStyle? = nil) -> Color {
        let g = style ?? GlowStyle.current
        switch m {
        case .idle:      return g.color(.ack).opacity(Visor.idleOpacity)
        case .thinking:  return g.color(.ack)
        case .surprised: return g.color(.ack)
        case .listening: return g.color(.error)
        case .happy:     return g.color(.done)
        case .needs:     return g.color(.needsYou)
        case .sleepy:    return g.color(.ack).opacity(Visor.sleepOpacity)
        }
    }
}

/// An eye is one round-capped stroke: a line (the pill), bent and turned flat into a "^" or a "—", or
/// shortened to a dot into a circle. One path with four numbers, so every mood morphs into every other.
struct EyeLook: Equatable {
    var span: CGFloat      // half the length of the stroke's centre line
    var angle: CGFloat     // 90° = vertical (a pill), 0° = horizontal
    var bend: CGFloat      // how far the middle bows off the line (negative = up when flat)
    var thick: CGFloat     // stroke width
}

struct EyeGlyph: Shape {
    var look: EyeLook

    typealias Pair = AnimatablePair<CGFloat, CGFloat>
    var animatableData: AnimatablePair<Pair, Pair> {
        get { .init(.init(look.span, look.angle), .init(look.bend, look.thick)) }
        set { look = EyeLook(span: newValue.first.first, angle: newValue.first.second,
                             bend: newValue.second.first, thick: newValue.second.second) }
    }

    func path(in r: CGRect) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY)
        let u = CGPoint(x: cos(look.angle), y: sin(look.angle))        // along the stroke
        let n = CGPoint(x: -sin(look.angle), y: cos(look.angle))       // across it (down when flat)
        // Centre the bowed stroke: its ends sit half the bend off one side, the apex half off the other.
        let mid = CGPoint(x: c.x - n.x * look.bend / 2, y: c.y - n.y * look.bend / 2)
        let a = CGPoint(x: mid.x - u.x * look.span, y: mid.y - u.y * look.span)
        let b = CGPoint(x: mid.x + u.x * look.span, y: mid.y + u.y * look.span)
        let ctl = CGPoint(x: mid.x + n.x * look.bend * 2, y: mid.y + n.y * look.bend * 2)
        var p = Path()
        p.move(to: a)
        p.addQuadCurve(to: b, control: ctl)
        return p.strokedPath(StrokeStyle(lineWidth: look.thick, lineCap: .round, lineJoin: .round))
    }
}

// MARK: - Peek at rest (eyes in the closed notch's left wing for a mood moment)

/// Who is peeking and for how long; lives on the model (`NotchModel.eyes`).
final class EyesPeekState {
    var work: DispatchWorkItem?
    var bag = Set<AnyCancellable>()
    var needs = false
    var finished = false
    /// A click closed the sheet: the eyes say hi once the notch is closed again.
    var clickPending = false
}

extension NotchModel {
    /// Wire the triggers: an agent finishing (^ ^) and one starting to need you (amber). Called once from `init`.
    func watchEyes() {
        $agents
            .receive(on: DispatchQueue.main)
            .sink { [weak self] a in
                guard let self else { return }
                let needs = !a.needs.isEmpty, finished = a.finished != nil
                defer { self.eyes.needs = needs; self.eyes.finished = finished }
                if needs && !self.eyes.needs { self.peekEyes(.needs, for: Visor.peekNeeds) }
                else if finished && !self.eyes.finished && !needs { self.peekEyes(.happy, for: Visor.peekHappy) }
            }
            .store(in: &eyes.bag)
        // A click that closed the sheet: peek once it has actually closed (the pointer may still be over it for a moment).
        $hovering.combineLatest($pinned, $peeking)
            .map { $0 || $1 || $2 }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] open in
                guard let self, !open, self.eyes.clickPending else { return }
                self.eyes.clickPending = false
                self.peekEyes(.idle, for: Visor.peekClick)
            }
            .store(in: &eyes.bag)
    }

    /// Called when a click on the island closes it.
    func peekAfterClick() { eyes.clickPending = true; if !isOpen { eyes.clickPending = false; peekEyes(.idle, for: Visor.peekClick) } }

    /// Show the eyes in the left wing of the closed notch for `seconds`, then let them go. Does nothing while the
    /// sheet is open (the header's own avatar is there) or on a screen without a notch.
    func peekEyes(_ mood: VisorMood, for seconds: TimeInterval) {
        guard !isOpen, !noNotch, phase == .rest else { return }
        eyes.work?.cancel()
        withAnimation(Motion.open) { eyesPeek = mood }
        let w = DispatchWorkItem { [weak self] in withAnimation(Motion.close) { self?.eyesPeek = nil } }
        eyes.work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }
}

/// The eyes for one moment. `settled` draws the final pose at once (the gallery's still frames).
struct PeekEyes: View {
    var mood: VisorMood
    var settled = false
    @State private var face: VisorMood
    @State private var blink = false
    @State private var hop: CGFloat = 0
    @State private var squash: CGFloat = 1

    init(mood: VisorMood, settled: Bool = false) {
        self.mood = mood
        self.settled = settled
        _face = State(initialValue: settled || mood != .happy ? mood : .idle)
    }

    var body: some View {
        VisorFace(mood: face, blink: blink, squash: squash, hop: hop)
            .onAppear { guard !settled else { return }; play() }
            .accessibilityHidden(true)
    }

    private func play() {
        switch mood {
        case .happy:
            DispatchQueue.main.asyncAfter(deadline: .now() + Visor.peekSettle) {
                face = .happy
                guard !Motion.reduce else { return }
                hop = -Visor.hop
                DispatchQueue.main.asyncAfter(deadline: .now() + Visor.hopHold) { hop = 0 }
            }
        case .needs:
            guard !Motion.reduce else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + Visor.peekSettle * 2) {
                blink = true
                DispatchQueue.main.asyncAfter(deadline: .now() + Visor.blinkHold) {
                    blink = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + Visor.doubleBlinkGap - Visor.blinkHold) {
                        blink = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + Visor.blinkHold) { blink = false }
                    }
                }
            }
        default:
            guard !Motion.reduce else { return }
            squash = Visor.squashDown
            DispatchQueue.main.asyncAfter(deadline: .now() + Visor.squashStep) {
                squash = Visor.squashUp
                DispatchQueue.main.asyncAfter(deadline: .now() + Visor.squashStep) { squash = 1 }
            }
        }
    }
}

// MARK: - The live avatar (drives the face from the model)

struct RestAvatar: View {
    @ObservedObject var model: NotchModel
    var onOpen: () -> Void
    @ObservedObject private var gaze = Gaze.shared

    @State private var blink = false
    @State private var squash: CGFloat = 1
    @State private var hop: CGFloat = 0
    @State private var scan: CGFloat = 0
    @State private var happy = false
    @State private var tired = false
    @State private var micLevel: CGFloat = 0
    @State private var drive = Drivers()

    /// One-shot work items. A reference, so scheduling one never redraws the face.
    final class Drivers {
        var blink: DispatchWorkItem?
        var happy: DispatchWorkItem?
        var sleepy: DispatchWorkItem?
        var lastMic = Date.distantPast
    }

    private var mood: VisorMood {
        if model.shelfHover { return .surprised }
        if !model.agents.needs.isEmpty { return .needs }
        if model.phase == .listening { return .listening }
        if model.phase == .thinking || model.phase == .transcribing { return .thinking }
        if happy { return .happy }
        if (model.dayPhase == .night || tired) && model.liveStrip == nil { return .sleepy }
        return .idle
    }

    /// Follow the pointer only within range, and never by more than `lookTravel`.
    private var follow: CGPoint {
        guard !Motion.reduce, model.visible else { return .zero }
        let dx = gaze.x * Visor.gazeSpan.width, dy = gaze.y * Visor.gazeSpan.height
        guard hypot(dx, dy) <= Visor.lookRange else { return .zero }
        var x = gaze.x * Visor.lookTravel, y = gaze.y * Visor.lookTravel
        let len = hypot(x, y)
        if len > Visor.lookTravel { x *= Visor.lookTravel / len; y *= Visor.lookTravel / len }
        return CGPoint(x: x, y: y)
    }

    var body: some View {
        VisorFace(mood: mood, level: micLevel, look: follow, scan: scan, blink: blink, squash: squash, hop: hop)
            .onTapGesture { press() }
            .onAppear { touch(); scheduleBlink(); syncScan() }
            .onDisappear { drive.blink?.cancel() }
            .onChange(of: model.visible) { _, _ in scheduleBlink(); syncScan() }
            .onChange(of: mood) { _, _ in syncScan() }
            .onChange(of: model.phase) { _, _ in touch() }
            .onChange(of: model.agents.finished) { _, f in if f != nil { celebrate() } }
            .onChange(of: model.agents.needs.isEmpty) { _, empty in if !empty { doubleBlink() } }
            .onChange(of: model.level) { _, l in track(l) }
            .accessibilityLabel("Jarvis")
    }

    // MARK: Drivers

    /// A touch resets the 30-minute sleepy clock (one one-shot, rescheduled, never a loop).
    private func touch() {
        tired = false
        drive.sleepy?.cancel()
        let w = DispatchWorkItem { tired = true }
        drive.sleepy = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Visor.sleepyAfter, execute: w)
    }

    /// The next blink, 3–7 s out. Each blink schedules the following one; nothing runs while hidden.
    private func scheduleBlink() {
        drive.blink?.cancel()
        guard model.visible, !Motion.reduce else { return }
        let w = DispatchWorkItem {
            if mood == .idle || mood == .thinking || mood == .listening { pulse() }
            scheduleBlink()
        }
        drive.blink = w
        DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: Visor.blinkEvery), execute: w)
    }

    private func pulse() {
        blink = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Visor.blinkHold) { blink = false }
    }

    /// Needs you: two quick blinks, then hold.
    private func doubleBlink() {
        guard !Motion.reduce else { return }
        pulse()
        DispatchQueue.main.asyncAfter(deadline: .now() + Visor.doubleBlinkGap) { pulse() }
    }

    /// An agent finished: ^ ^ for 1.2 s and one hop.
    private func celebrate() {
        guard model.agents.needs.isEmpty else { return }
        touch()
        happy = true
        if !Motion.reduce {
            hop = -Visor.hop
            DispatchQueue.main.asyncAfter(deadline: .now() + Visor.hopHold) { hop = 0 }
        }
        drive.happy?.cancel()
        let w = DispatchWorkItem { happy = false }
        drive.happy = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Visor.happyFor, execute: w)
    }

    /// Mic level → eye height, at 20 Hz, and only while listening.
    private func track(_ l: CGFloat) {
        guard mood == .listening, model.visible else { return }
        let now = Date()
        guard now.timeIntervalSince(drive.lastMic) >= Visor.micInterval else { return }
        drive.lastMic = now
        micLevel = l
    }

    /// The scan runs only while thinking, visible and not reduced; otherwise the eyes settle at the centre.
    private func syncScan() {
        if mood == .thinking, model.visible, !Motion.reduce {
            scan = -Visor.scanTravel
            withAnimation(.easeInOut(duration: Visor.scanHalfLap).repeatForever(autoreverses: true)) { scan = Visor.scanTravel }
        } else if scan != 0 {
            withAnimation(Motion.interactive) { scan = 0 }
        }
        if mood != .listening && micLevel != 0 { micLevel = 0 }
    }

    /// Click: squash 0.7 → 1.1 → 1, and the notch opens.
    private func press() {
        touch()
        onOpen()
        guard !Motion.reduce else { return }
        squash = Visor.squashDown
        DispatchQueue.main.asyncAfter(deadline: .now() + Visor.squashStep) {
            squash = Visor.squashUp
            DispatchQueue.main.asyncAfter(deadline: .now() + Visor.squashStep) { squash = 1 }
        }
    }
}

// MARK: - Island Gallery

/// The gallery's avatar tiles: every mood on the black island at wing size, plus the transient poses.
@objc(JarvisGalleryAvatar)
final class GalleryAvatar: NSObject, GalleryProvider {
    var galleryTitle: String { "Avatar · the visor" }
    private static let tile = CGSize(width: IslandMetrics.wing * 2, height: IslandMetrics.wing * 1.5)

    private func wing<V: View>(_ face: V) -> some View {
        face.frame(width: IslandMetrics.wing, height: Visor.box.height + IslandMetrics.gap * 2)
            .background(RoundedRectangle(cornerRadius: IslandMetrics.restBottom, style: .continuous).fill(Color.black))
            .overlay(RoundedRectangle(cornerRadius: IslandMetrics.restBottom, style: .continuous).stroke(IslandMetrics.fill1))
    }

    @MainActor func galleryTiles() -> [GalleryTile] {
        var out: [GalleryTile] = VisorMood.allCases.map { m in
            GalleryTile(m.rawValue, size: Self.tile) { wing(VisorFace(mood: m, level: 0.6)) }
        }
        out += [
            GalleryTile("blink", size: Self.tile) { wing(VisorFace(blink: true)) },
            GalleryTile("squash", size: Self.tile) { wing(VisorFace(squash: Visor.squashDown)) },
            GalleryTile("look left", size: Self.tile) { wing(VisorFace(look: CGPoint(x: -Visor.lookTravel, y: 0))) },
            GalleryTile("look down-right", size: Self.tile) { wing(VisorFace(look: CGPoint(x: Visor.lookTravel * 0.7, y: Visor.lookTravel * 0.7))) },
            GalleryTile("listening quiet", size: Self.tile) { wing(VisorFace(mood: .listening, level: 0)) },
            GalleryTile("scan", size: Self.tile) { wing(VisorFace(mood: .thinking, scan: Visor.scanTravel)) },
            GalleryTile("hop", size: Self.tile) { wing(VisorFace(mood: .happy, hop: -Visor.hop)) },
        ]
        out += [VisorMood.idle, .needs, .happy, .listening].map { m in
            GalleryTile("Mono · \(m.rawValue)", size: Self.tile) { wing(VisorFace(mood: m, level: 0.6, glow: .mono)) }
        }
        out += [VisorMood.idle, .needs].map { m in
            GalleryTile("Ember · \(m.rawValue)", size: Self.tile) { wing(VisorFace(mood: m, glow: .ember)) }
        }
        return out
    }
}
