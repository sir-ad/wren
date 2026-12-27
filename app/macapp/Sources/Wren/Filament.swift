// Filament: Wren's one mark. A single line of light whose shape is the state.
//
// One stroked path (two sines across the width under a sin(πx) taper, so both ends meet the baseline), with the same
// path blurred underneath as its only glow. Listening is orange (it echoes the mic-in-use dot) and follows the level;
// thinking is a dim line with a soft swell travelling left to right (it holds still after 60 s); speaking is white and
// follows the level; done draws a white tick (green is kept for the camera); attention contracts into a yellow dot.
// Armed (the wake word is on, nobody heard yet) is a still, dotted grey line, never orange. At rest it is a faint
// hairline, and callers usually hide it.
//
// Motion: only listening, thinking and speaking run a clock (`TimelineView(.animation)`, paused otherwise), so nothing
// animates at rest. Mode changes use `Motion.state`. Under Reduce Motion every mode is a still shape and modes
// cross-fade. Gallery tiles: GalleryFilament.swift.

import AppKit
import SwiftUI

enum FilamentMode: Equatable {
    case rest, armed, listening, thinking, speaking, done, attention

    /// Only these run a clock.
    var isLive: Bool { self == .listening || self == .thinking || self == .speaking }

    var accessibilityText: String {
        switch self {
        case .rest: return ""
        case .armed: return "Ready for the wake word"
        case .listening: return "Listening"
        case .thinking: return "Working"
        case .speaking: return "Speaking"
        case .done: return "Done"
        case .attention: return "Needs you"
        }
    }
}

/// The filament's geometry and timing. One place, so the gallery and the island agree.
enum FilamentMetrics {
    static let size = CGSize(width: 40, height: 16)
    static let stroke: CGFloat = 1.8
    /// Points along the line: under 1 pt apart at 40 pt, so the polyline reads as a curve at 2×.
    static let samples = 64
    /// The two sines: cycles across the width, and the first one's share of the height.
    static let primaryCycles: Double = 1.6
    static let secondaryCycles: Double = 2.7
    static let primaryWeight: Double = 0.8

    /// The light under the stroke: the same path, blurred.
    static let glowRadius: CGFloat = 3
    static let glowOpacity: Double = 0.45

    /// Amplitude (peak offset from the baseline) for listening and speaking, from level 0 to level 1.
    static let minAmplitude: CGFloat = 1.5
    static let maxAmplitude: CGFloat = 6.5
    /// The level used for the still shape (Reduce Motion).
    static let stillLevel: CGFloat = 0.45
    static let thinkingAmplitude: CGFloat = 3.6

    /// Phase drift, radians per second.
    static let listeningDrift: Double = 1.8
    static let speakingDrift: Double = 3.4
    static let thinkingDrift: Double = 0.8
    /// Where a still shape's waves sit.
    static let stillPhase: Double = 0.9

    /// Thinking: a Gaussian swell crosses the line once per period, then stops after `thinkingHold` seconds.
    static let swellPeriod: Double = 1.6
    static let swellWidth: Double = 0.17          // σ, as a fraction of the width
    static let swellFloor: Double = 0.12          // how much of the wave shows outside the swell
    static let thinkingHold: Double = 60
    /// Inside the swell the waves run this many times finer.
    static let swellRipple: Double = 1.5

    static let restOpacity: Double = 0.18
    static let armedOpacity: Double = 0.55
    /// Armed is dotted: dash and gap, in points.
    static let armedDash: [CGFloat] = [2, 3]
    static let thinkingOpacity: Double = 0.55

    static let dotDiameter: CGFloat = 9
    /// The tick, in points from the centre: short arm down-right, long arm up-right.
    static let tickStart = CGPoint(x: -5.5, y: 0.5)
    static let tickCorner = CGPoint(x: -1.8, y: 4.0)
    static let tickEnd = CGPoint(x: 5.8, y: -4.6)
    static let tickDraw: Double = 0.35
    /// How fast the level is eased toward its new value.
    static let levelEase: Double = 0.12
    /// How much of the reactor's old square slot the line's height takes.
    static let slotShare: CGFloat = 0.66
}

struct Filament: View {
    var mode: FilamentMode
    /// 0…1 audio level. Eased here as well, so a raw meter is fine.
    var level: CGFloat = 0
    var size: CGSize = FilamentMetrics.size
    /// Draw the still shape (Reduce Motion's look) whatever the system setting. For the gallery.
    var still = false
    /// Freeze the clock at this many seconds into the mode. For the gallery.
    var clock: Double? = nil

    @State private var modeSince = Date()
    /// Thinking has run for `thinkingHold` seconds: hold the line still.
    @State private var settled = false
    @State private var tick: CGFloat = 0

    private var reduce: Bool { still || Motion.reduce }

    var body: some View {
        ZStack {
            if reduce {
                layers(look(time: nil)).id(mode).transition(.opacity)
            } else {
                let paused = !mode.isLive || settled || clock != nil
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: paused)) { ctx in
                    layers(look(time: paused && clock == nil ? nil : (clock ?? ctx.date.timeIntervalSince(modeSince)),
                                absolute: clock ?? ctx.date.timeIntervalSinceReferenceDate))
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .animation(Motion.state, value: mode)
        .animation(.easeOut(duration: FilamentMetrics.levelEase), value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode.accessibilityText)
        .accessibilityHidden(mode == .rest)
        .onChange(of: mode, initial: true) { modeChanged() }
        .task(id: mode) {
            // One sleep, not a loop: thinking stops moving after a minute.
            guard mode == .thinking, !reduce, clock == nil else { return }
            try? await Task.sleep(nanoseconds: UInt64(FilamentMetrics.thinkingHold * 1_000_000_000))
            if !Task.isCancelled { settled = true }
        }
    }

    private func modeChanged() {
        modeSince = Date()
        settled = false
        guard mode == .done else { return }
        if reduce || clock != nil { tick = 1; return }
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { tick = 0 }
        withAnimation(.easeOut(duration: FilamentMetrics.tickDraw)) { tick = 1 }
    }

    // MARK: - The look of each mode

    private struct Look {
        var color: Color
        var amplitude: CGFloat = 0
        var span: CGFloat = 1
        var swell: CGFloat = 0
        var phase: Double = FilamentMetrics.stillPhase
        var swellCenter: Double = 0.5
        var lineOpacity: Double = 1
        var glow: Double = FilamentMetrics.glowOpacity
        var tickOpacity: Double = 0
        var dotScale: CGFloat = 0.2
        var dotOpacity: Double = 0
        var dashed = false
    }

    /// `time` is seconds into the mode, or nil for the still shape. `absolute` keeps the phase continuous across modes.
    private func look(time: Double?, absolute: Double = 0) -> Look {
        let m = FilamentMetrics.self
        let lvl = min(max(time == nil ? m.stillLevel : level, 0), 1)
        let k = size.height / m.size.height        // a bigger mark keeps the same shape
        let voiced = (m.minAmplitude + (m.maxAmplitude - m.minAmplitude) * lvl) * k
        func drift(_ rate: Double) -> Double { time == nil ? m.stillPhase : absolute * rate }
        switch mode {
        case .rest:
            return Look(color: .white.opacity(m.restOpacity), glow: 0)
        case .armed:
            return Look(color: .white.opacity(m.armedOpacity), glow: 0, dashed: true)
        case .listening:
            return Look(color: Color(nsColor: .systemOrange), amplitude: voiced, phase: drift(m.listeningDrift))
        case .speaking:
            return Look(color: .white, amplitude: voiced, phase: drift(m.speakingDrift))
        case .thinking:
            var center = 0.5
            if let t = time {
                let f = (t / m.swellPeriod).truncatingRemainder(dividingBy: 1)
                center = -0.3 + 1.6 * f       // starts and ends off the line, so it enters and leaves softly
            }
            return Look(color: .white.opacity(m.thinkingOpacity), amplitude: m.thinkingAmplitude * k, swell: 1,
                        phase: drift(m.thinkingDrift), swellCenter: center)
        case .done:
            return Look(color: .white, lineOpacity: 0, tickOpacity: 1)
        case .attention:
            return Look(color: Color(nsColor: .systemYellow), span: reduce ? 1 : 0, lineOpacity: reduce ? 0 : 1,
                        dotScale: 1, dotOpacity: 1)
        }
    }

    private func layers(_ k: Look) -> some View {
        let style = StrokeStyle(lineWidth: FilamentMetrics.stroke, lineCap: .round, lineJoin: .round,
                                dash: k.dashed ? FilamentMetrics.armedDash : [])
        let line = FilamentLine(amplitude: k.amplitude, span: k.span, swell: k.swell,
                                phase: k.phase, swellCenter: k.swellCenter)
        let mark = FilamentTick().trim(from: 0, to: reduce ? 1 : tick)
        let dot = Circle().frame(width: FilamentMetrics.dotDiameter, height: FilamentMetrics.dotDiameter)
        return ZStack {
            Group {   // the light: the same shapes, blurred
                line.stroke(k.color, style: style).opacity(k.lineOpacity)
                mark.stroke(k.color, style: style).opacity(k.tickOpacity)
                dot.foregroundStyle(k.color).scaleEffect(k.dotScale).opacity(k.dotOpacity)
            }
            .blur(radius: FilamentMetrics.glowRadius)
            .opacity(k.glow)
            line.stroke(k.color, style: style).opacity(k.lineOpacity)
            mark.stroke(k.color, style: style).opacity(k.tickOpacity)
            dot.foregroundStyle(k.color).scaleEffect(k.dotScale).opacity(k.dotOpacity)
        }
    }
}

// MARK: - Shapes

/// The line: a sum of two sines under a sin(πx) taper (and, when thinking, a travelling Gaussian swell).
struct FilamentLine: Shape {
    var amplitude: CGFloat
    /// 1 spans the width; 0 has contracted to the centre.
    var span: CGFloat
    /// 0 is the plain taper; 1 weights the wave by the swell.
    var swell: CGFloat
    var phase: Double
    /// The swell's centre, as a fraction of the width.
    var swellCenter: Double

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(amplitude, AnimatablePair(span, swell)) }
        set { amplitude = newValue.first; span = newValue.second.first; swell = newValue.second.second }
    }

    func path(in rect: CGRect) -> Path {
        let m = FilamentMetrics.self
        let inset = m.stroke / 2
        let width = max(rect.width - 2 * inset, 0) * min(max(span, 0), 1)
        let x0 = rect.midX - width / 2
        let s = Double(min(max(swell, 0), 1))
        var p = Path()
        for i in 0...m.samples {
            let u = Double(i) / Double(m.samples)
            let taper = sin(.pi * u)
            let d = (u - swellCenter) / m.swellWidth
            let bump = m.swellFloor + (1 - m.swellFloor) * exp(-0.5 * d * d)
            let envelope = taper * ((1 - s) + s * bump)
            let fine = 1 + (m.swellRipple - 1) * s     // finer ripples inside the swell, so it reads at any phase
            let wave = m.primaryWeight * sin(2 * .pi * m.primaryCycles * fine * u + phase)
                + (1 - m.primaryWeight) * sin(2 * .pi * m.secondaryCycles * fine * u - 1.6 * phase + 0.8)
            let pt = CGPoint(x: x0 + width * u, y: rect.midY - amplitude * CGFloat(envelope * wave))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

/// The done mark, centred.
struct FilamentTick: Shape {
    func path(in rect: CGRect) -> Path {
        let m = FilamentMetrics.self
        func at(_ q: CGPoint) -> CGPoint { CGPoint(x: rect.midX + q.x, y: rect.midY + q.y) }
        var p = Path()
        p.move(to: at(m.tickStart))
        p.addLine(to: at(m.tickCorner))
        p.addLine(to: at(m.tickEnd))
        return p
    }
}

// MARK: - In the island

extension FilamentMode {
    /// The island still speaks in `ReactorMode`; idle and sleep are both rest.
    init(_ mode: ReactorMode) {
        switch mode {
        case .idle, .sleep: self = .rest
        case .listening: self = .listening
        case .thinking: self = .thinking
        case .speaking: self = .speaking
        case .done: self = .done
        case .attention: self = .attention
        }
    }
}

/// Where the island drew the reactor, it now draws the filament: the same mode, the live mic or voice level, and a
/// still line whenever the notch is hidden or the caller isn't running (nothing ticks off screen). `height` is the
/// slot the reactor had; the line is 2.5 times as wide.
struct FilamentMark: View {
    var mode: ReactorMode
    var height: CGFloat
    var running = true
    @ObservedObject private var meter = LevelMeter.shared
    @ObservedObject private var live = NotchLive.shared

    var body: some View {
        let h = height * FilamentMetrics.slotShare
        if FilamentMode(mode) == .rest {
            Color.clear.frame(width: 0, height: height)   // at rest there is no mark: the text leads
        } else {
            line(h)
        }
    }

    private func line(_ h: CGFloat) -> some View {
        Filament(mode: FilamentMode(mode), level: meter.level,
                 size: CGSize(width: h * FilamentMetrics.size.width / FilamentMetrics.size.height, height: h),
                 still: !(running && live.on))
            .frame(height: height)
    }
}
