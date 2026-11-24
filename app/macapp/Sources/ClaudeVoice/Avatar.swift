// Avatar — Jarvis's resting character: a small friendly bean with two big eyes and blush.
//
// Body: an 18×16 pt bean (wider at the bottom), tinted with the day-phase accent, a soft highlight top-left.
// Eyes: two 3×4.5 pt ovals with a 1 pt sparkle; they look toward the pointer (max 1.5 pt).
// Moods: idle (a 2 s bob of 0.6 pt, blinks every 3–6 s), happy (^ ^ and one hop, when an agent finishes),
// listening (wider eyes, leans toward the mic), thinking (eyes up-right, three dots), sleepy (— — at night
// or after 30 min untouched, slower bob), needs you (one wiggle, then holds).
// Click: a squash, then the notch opens. Reduce Motion: no bob, hop, wiggle or squash, only mood swaps.
// TimelineView pauses while the notch is hidden, so nothing animates unseen.

import SwiftUI

struct RestAvatar: View {
    @ObservedObject var model: NotchModel
    var onOpen: () -> Void
    @ObservedObject private var gaze = Gaze.shared
    @State private var pressAt: Date?          // click squash
    @State private var hopAt: Date?            // an agent finished
    @State private var wiggleAt: Date?         // an agent started needing you
    @State private var lastTouch = Date()      // for the 30-minute sleepy rule

    enum Mood: Equatable { case idle, happy, listening, thinking, sleepy, needs }

    private let ink = Color(red: 0.04, green: 0.06, blue: 0.12)
    private let blush = Color(red: 1.0, green: 0.45, blue: 0.62)

    private func mood(_ now: Date) -> Mood {
        if !model.agents.needs.isEmpty { return .needs }
        if model.phase == .listening { return .listening }
        if model.phase == .thinking || model.phase == .transcribing { return .thinking }
        if model.agents.finished != nil { return .happy }
        if model.dayPhase == .night || now.timeIntervalSince(lastTouch) > 30 * 60 { return .sleepy }
        return .idle
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !model.visible)) { tl in
            let now = tl.date
            let t = now.timeIntervalSinceReferenceDate
            let m = mood(now)
            let calm = Motion.reduce
            let blink = !calm && m != .sleepy && m != .happy && Self.blinking(t)
            let gx = calm ? 0 : gaze.x, gy = calm ? 0 : gaze.y

            // Bob: 0 → −0.6 pt and back; sleepy breathes slower.
            let period = m == .sleepy ? 4.0 : 2.0
            var lift: CGFloat = calm ? 0 : CGFloat(-0.3 * (1 - cos(2 * .pi * t / period)))
            var sx: CGFloat = 1, sy: CGFloat = 1
            var tilt: Double = m == .listening ? 5 : 0          // lean toward the mic (it sits to the right of the ear)

            if !calm {
                if let h = hopAt, now.timeIntervalSince(h) < 0.7 {     // happy: one hop, squash and stretch
                    let a = now.timeIntervalSince(h)
                    let k = sin(.pi * a / 0.7)
                    lift += CGFloat(-4.5 * k); sy = 1 + 0.12 * CGFloat(k); sx = 1 - 0.07 * CGFloat(k)
                }
                if let w = wiggleAt, now.timeIntervalSince(w) < 0.9 {  // needs you: one wiggle, then hold
                    let a = now.timeIntervalSince(w)
                    tilt += 7 * sin(2 * .pi * a / 0.45) * (1 - a / 0.9)
                }
                if let p = pressAt, now.timeIntervalSince(p) < 0.3 {   // click: squash 0.8 → 1.1 → 1
                    let a = now.timeIntervalSince(p)
                    let f: Double = a < 0.1 ? 1 - 0.2 * a / 0.1
                        : a < 0.2 ? 0.8 + 0.3 * (a - 0.1) / 0.1
                        : 1.1 - 0.1 * (a - 0.2) / 0.1
                    sy = CGFloat(f); sx = CGFloat(1 / f)
                }
            }

            let thinking = m == .thinking
            return ZStack {
                ZStack {
                    Bean().fill(model.dayPhase.accent.opacity(0.9))
                    // Soft inner highlight, top-left.
                    Bean().fill(RadialGradient(colors: [.white.opacity(0.42), .white.opacity(0)],
                                               center: UnitPoint(x: 0.3, y: 0.2), startRadius: 0, endRadius: 10))
                    // Blush.
                    Circle().fill(blush).frame(width: 2.8, height: 2.8).opacity(0.35).offset(x: -5.6, y: 1.6)
                    Circle().fill(blush).frame(width: 2.8, height: 2.8).opacity(0.35).offset(x: 5.6, y: 1.6)
                    // Eyes. Thinking glances up-right; the rest follow the pointer.
                    eye(m, blink: blink)
                        .offset(x: -3.4 + CGFloat(gx) * 1.5 + (thinking ? 1.0 : 0),
                                y: -0.6 + CGFloat(gy) * 1.0 - (thinking ? 1.2 : 0))
                    eye(m, blink: blink)
                        .offset(x: 3.4 + CGFloat(gx) * 1.5 + (thinking ? 1.0 : 0),
                                y: -0.6 + CGFloat(gy) * 1.0 - (thinking ? 1.2 : 0))
                }
                .frame(width: 18, height: 16)
                .rotationEffect(.degrees(tilt), anchor: .bottom)
                .scaleEffect(x: sx, y: sy, anchor: .bottom)
                .offset(y: lift)

                if thinking { thinkingDots(t) }
            }
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .onTapGesture {
                lastTouch = Date()
                if !Motion.reduce { pressAt = Date() }
                onOpen()
            }
            .onChange(of: model.agents.finished) { _ in
                if model.agents.finished != nil { hopAt = Date(); lastTouch = Date() }
            }
            .onChange(of: model.agents.needs.isEmpty) { empty in
                if !empty { wiggleAt = Date() }
            }
            .onChange(of: model.phase) { _ in lastTouch = Date() }
        }
        .accessibilityLabel("Jarvis")
    }

    @ViewBuilder private func eye(_ m: Mood, blink: Bool) -> some View {
        switch m {
        case .happy:   // ^ ^
            ArcUp().stroke(ink, style: StrokeStyle(lineWidth: 1.3, lineCap: .round)).frame(width: 3.6, height: 2.4)
        case .sleepy:  // — —
            Capsule().fill(ink).frame(width: 3.4, height: 1.1)
        case .listening:
            oval(w: 3.2, h: 5.4, sparkle: true)
        default:
            oval(w: 3, h: blink ? 0.9 : 4.5, sparkle: !blink)
        }
    }

    private func oval(w: CGFloat, h: CGFloat, sparkle: Bool) -> some View {
        Ellipse().fill(ink).frame(width: w, height: h)
            .overlay(alignment: .topTrailing) {
                if sparkle { Circle().fill(Color.white).frame(width: 1, height: 1).offset(x: -0.4, y: 0.9) }
            }
    }

    /// Three dots above the head, each pulsing out of phase.
    private func thinkingDots(_ t: Double) -> some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                let o = Motion.reduce ? 0.7 : 0.25 + 0.75 * max(0, sin(t * 4 - Double(i) * 0.9))
                Circle().fill(Color.white.opacity(o)).frame(width: 1.4, height: 1.4)
                    .offset(x: 4.5 + CGFloat(i) * 2.4, y: -8 - CGFloat(i) * 0.6)
            }
        }
    }

    // Blinks every 3–6 s, pseudo-randomly. The cycle is precomputed once and repeats.
    private static let blinkTimes: [Double] = {
        var t = 0.0
        var out: [Double] = []
        for i in 0..<120 {
            let r = abs(sin(Double(i) * 78.233) * 43758.5453).truncatingRemainder(dividingBy: 1)
            t += 3 + 3 * r
            out.append(t)
        }
        return out
    }()

    static func blinking(_ t: Double) -> Bool {
        guard let period = blinkTimes.last else { return false }
        let x = t.truncatingRemainder(dividingBy: period)
        var last = -1.0
        for b in blinkTimes { if b <= x { last = b } else { break } }
        return last >= 0 && x - last < 0.14
    }
}

/// The bean: a soft rounded body, a little wider at the bottom than the top.
private struct Bean: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height, x = r.minX, y = r.minY
        var p = Path()
        p.move(to: CGPoint(x: x + w * 0.5, y: y))
        p.addCurve(to: CGPoint(x: x + w, y: y + h * 0.58),
                   control1: CGPoint(x: x + w * 0.80, y: y), control2: CGPoint(x: x + w, y: y + h * 0.22))
        p.addCurve(to: CGPoint(x: x + w * 0.5, y: y + h),
                   control1: CGPoint(x: x + w, y: y + h * 0.88), control2: CGPoint(x: x + w * 0.76, y: y + h))
        p.addCurve(to: CGPoint(x: x, y: y + h * 0.58),
                   control1: CGPoint(x: x + w * 0.24, y: y + h), control2: CGPoint(x: x, y: y + h * 0.88))
        p.addCurve(to: CGPoint(x: x + w * 0.5, y: y),
                   control1: CGPoint(x: x, y: y + h * 0.22), control2: CGPoint(x: x + w * 0.20, y: y))
        p.closeSubpath()
        return p
    }
}

/// A happy "^" eye.
private struct ArcUp: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.6))
        return p
    }
}
