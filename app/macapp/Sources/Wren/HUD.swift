// HUD — Wren's heads-up display language (see DESIGN.md → World).
//
//  • Reactor: a luminous core (with the eyes) inside a segmented ring and an outer
//    ring of fine ticks. The ticks become a live radial spectrum while you talk or
//    Wren speaks; two counter-rotating arcs orbit while it works. Drawn with Canvas
//    in one pass; it only ticks while visible and active.
//  • HeroRow: reactor + title + a data line in tabular figures. Every open state
//    leads with it, so the panel always answers "what is Wren doing?" first.
//  • Wordmark, Readout, ScanSweep (the one-shot power-on scan).

import SwiftUI

enum ReactorMode: Equatable { case idle, listening, thinking, speaking, done, attention, sleep }

struct Reactor: View {
    var mode: ReactorMode
    var color: Color
    var size: CGFloat
    var showEyes = true
    var running = true          // false while the notch is hidden: no ticking at all
    @ObservedObject private var meter = LevelMeter.shared
    @ObservedObject private var live = NotchLive.shared
    @State private var bornAt = Date()

    private var animated: Bool {
        !Motion.reduce && (mode == .listening || mode == .thinking || mode == .speaking)
    }

    var body: some View {
        // 30 fps while audio or work is moving, 12 fps otherwise (just the blink). It only
        // exists while the panel is open, so nothing runs at rest.
        TimelineView(.animation(minimumInterval: animated ? 1 / 30 : 1 / 12, paused: !running || !live.on || (Motion.reduce && !animated))) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let age = tl.date.timeIntervalSince(bornAt)
            let power = Motion.reduce ? 1 : min(1, age / 0.7)          // rings draw in on appear
            Canvas { ctx, sz in
                draw(ctx, sz, t: t, power: power, level: Double(meter.level))
            }
            .frame(width: size, height: size)
            .overlay(core(t: t))
        }
        // The core and the light it emits come from the GPU (ReactorLight); the rings and the eyes sit on top.
        .background(ReactorLight(color: color, mode: mode, level: meter.level, running: running && live.on)
            .frame(width: size, height: size))
        .onAppear { bornAt = Date() }
        .accessibilityLabel("Wren")
    }

    @ViewBuilder private func core(t: Double) -> some View {
        if showEyes {
            Eyes(expression: eyes(t: t), size: size * 0.44)
        }
    }

    private func eyes(t: Double) -> Eyes.Expression {
        let blink = !Motion.reduce && (t.truncatingRemainder(dividingBy: 4.7) < 0.12 || t.truncatingRemainder(dividingBy: 11.3) < 0.1)
        let g = Gaze.shared
        switch mode {
        case .listening: return .open(height: 1.25, dx: g.x * 0.5, dy: -0.4, blink: false)
        case .thinking: return .open(height: 1.0, dx: sin(t * 1.4) > 0 ? 0.7 : -0.3, dy: -0.7, blink: blink)
        case .speaking: return .open(height: 0.85 + meter.level * 0.4, dx: g.x * 0.6, dy: g.y * 0.4, blink: blink)
        case .done: return .happy
        case .attention: return .open(height: 1.3, dx: 0, dy: -0.2, blink: false)
        case .sleep: return .sleepy
        case .idle: return .open(height: 1.0, dx: g.x, dy: g.y, blink: blink)
        }
    }

    private func draw(_ ctx: GraphicsContext, _ sz: CGSize, t: Double, power: Double, level: Double) {
        let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
        let r = min(sz.width, sz.height) / 2
        let stroke = max(1, r * 0.06)
        func circle(_ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        }

        // Inner hairline
        ctx.stroke(circle(r * 0.56).trimmedPath(from: 0, to: power), with: .color(color.opacity(0.45)), lineWidth: 0.8)

        // Segmented ring: 10 segments. Spins while working, steady otherwise.
        let spin = mode == .thinking ? t * 1.6 : (mode == .speaking ? t * 0.35 : 0)
        let segs = 10
        for i in 0..<segs {
            let a0 = Double(i) / Double(segs) * 2 * .pi + spin
            let a1 = a0 + (2 * .pi / Double(segs)) * 0.62
            guard Double(i) / Double(segs) <= power else { continue }
            var p = Path()
            p.addArc(center: c, radius: r * 0.72, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
            let lit = mode == .done || mode == .attention ? 1.0 : (i % 3 == 0 ? 0.95 : 0.6)
            ctx.stroke(p, with: .color(color.opacity(lit)), style: StrokeStyle(lineWidth: stroke, lineCap: .butt))
        }

        // Outer ticks: a calm ring at rest, a live radial spectrum while audio flows.
        let ticks = 48
        let audio = mode == .listening || mode == .speaking
        for i in 0..<ticks {
            guard Double(i) / Double(ticks) <= power else { continue }
            let a = Double(i) / Double(ticks) * 2 * .pi - .pi / 2
            var len = r * 0.06
            if audio && !Motion.reduce {
                let n = 0.5 + 0.5 * sin(t * (5 + Double(i % 7)) + Double(i) * 1.7)
                len += r * 0.22 * level * n
            }
            let inner = r * 0.86
            let ca = CGFloat(Foundation.cos(a)), sa = CGFloat(Foundation.sin(a))
            var p = Path()
            p.move(to: CGPoint(x: c.x + ca * inner, y: c.y + sa * inner))
            p.addLine(to: CGPoint(x: c.x + ca * (inner + len), y: c.y + sa * (inner + len)))
            ctx.stroke(p, with: .color(color.opacity(audio ? 0.85 : (i % 4 == 0 ? 0.55 : 0.25))),
                       lineWidth: max(0.8, r * 0.025))
        }

        // Working: two arcs orbiting in opposite directions.
        if mode == .thinking {
            for (k, dir) in [(0.0, 1.0), (1.0, -1.3)] {
                let start = t * 2.2 * dir + k * .pi
                var p = Path()
                p.addArc(center: c, radius: r * (0.8 + 0.06 * k), startAngle: .radians(start),
                         endAngle: .radians(start + 0.9), clockwise: false)
                ctx.stroke(p, with: .color(color.opacity(0.9)), style: StrokeStyle(lineWidth: stroke * 0.8, lineCap: .round))
            }
        }
    }
}

/// Reactor + what Wren is doing, in one row. Leads every open state.
struct HeroRow: View {
    var mode: ReactorMode
    var color: Color
    var title: String
    var subtitle: String?
    var readout: String?
    var titleLines = 2
    var subtitleLines = 1
    var running = true
    var quiet = false          // answers: the question steps back, the answer leads
    /// Shared with `PageHeader` (Pages.swift): moving to Agents or Shelf shrinks this row into the compact header.
    var ns: Namespace.ID? = nil
    /// One line at header size (the eyes mark, the title, the subtitle beside it): the sheet is out of room.
    var compact = false
    /// IslandMorph: after an answer, the mark flies back to the ear at rest (`MorphID.ear` in this namespace).
    var ear: Namespace.ID? = nil
    var toEar = false

    var body: some View {
        if compact { compactBody } else { fullBody }
    }

    private var compactBody: some View {
        HStack(alignment: .firstTextBaseline, spacing: IslandMetrics.rowGap) {
            Reactor(mode: mode, color: color, size: IslandMetrics.headerMark, running: false)
                .matched(PageHeaderID.mark, in: ns)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + IslandMetrics.gap }
            HStack(alignment: .firstTextBaseline, spacing: IslandMetrics.rowGap) {
                Text(title).font(Typo.title).foregroundColor(.white.opacity(0.96)).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(Typo.meta.monospacedDigit()).foregroundColor(color.opacity(0.85)).lineLimit(1)
                }
            }
            .matched(PageHeaderID.title, in: ns)
            Spacer(minLength: 0)
        }
        .frame(height: IslandMetrics.headerMark)
    }

    private var fullBody: some View {
        HStack(alignment: .center, spacing: IslandMetrics.pad) {
            Reactor(mode: mode, color: color, size: quiet ? IslandMetrics.heroMarkQuiet : IslandMetrics.heroMark, running: running)
                .matched(PageHeaderID.mark, in: ns)
                .morph(MorphID.ear, in: ear, toEar)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(quiet ? Typo.body : Typo.title)
                    .foregroundColor(.white.opacity(quiet ? 0.55 : 0.96))
                    .lineLimit(quiet ? 1 : titleLines)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(Typo.meta.monospacedDigit())
                        .foregroundColor(color.opacity(0.85))
                        .lineLimit(subtitleLines)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(subtitle)
                        .transition(.swap)   // "Thinking…" gives way to "From your calendar", never on top of it
                }
            }
            .morphMoving(PageHeaderID.title, in: ns)   // moves into place at its own width (no reflow on the way)
            Spacer(minLength: 0)
            if let readout {
                Text(readout)
                    .font(Typo.meta.monospacedDigit())
                    .foregroundColor(.white.opacity(0.4))
            }
        }
    }
}

/// The name: lowercase "wren" in the serif voice. The one wordmark; every surface uses this view.
struct Wordmark: View {
    var color: Color
    var body: some View {
        Text(HUDType.wordmarkText)
            .font(.hudWordmark)
            .tracking(HUDType.wordmarkTracking)
            .foregroundColor(color.opacity(0.95))
            .accessibilityLabel("Wren")
    }
}

/// A live clock for the right ear: tabular figures, updated once a minute.
struct ClockReadout: View {
    var body: some View {
        TimelineView(.everyMinute) { tl in
            Text(tl.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundColor(.white.opacity(0.55))
        }
    }
}

/// The power-on moment: one soft scan line sweeps down the panel when it opens.
struct ScanSweep: View {
    var color: Color
    var trigger: Bool
    @State private var y: CGFloat = -0.1
    @State private var alpha: Double = 0

    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [color.opacity(0), color.opacity(0.22), color.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 44)
                .offset(y: y * g.size.height - 22)
                .opacity(alpha)
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) { _, on in
            guard on, !Motion.reduce else { return }
            y = -0.1; alpha = 1
            withAnimation(Motion.sweep) { y = 1.1 }
            withAnimation(Motion.sweepFade) { alpha = 0 }
        }
    }
}

/// A divider with a small leading tick, like an instrument scale.
struct HUDRule: View {
    var color: Color = .clear    // kept for callers; the rule is neutral (a state-coloured tick read as a stray dash)
    var body: some View {
        Rectangle().fill(IslandMetrics.fill1).frame(height: IslandMetrics.keylineWidth)
    }
}

/// What Wren has done this turn, live: finished steps ticked, the current one pulsing.
struct TraceList: View {
    var steps: [NotchActivity]
    var color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if steps.isEmpty {
                row(NotchActivity(symbol: "sparkles", text: "Thinking"), current: true)
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                row(s, current: i == steps.count - 1)
            }
        }
    }

    private func row(_ a: NotchActivity, current: Bool) -> some View {
        HStack(spacing: 9) {
            ZStack {
                if current {
                    Circle().stroke(color.opacity(0.35), lineWidth: 1.5).frame(width: 14, height: 14)
                    Circle().fill(color).frame(width: 6, height: 6)
                } else {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundColor(color.opacity(0.8))
                }
            }
            .frame(width: 16)
            Image(systemName: a.symbol).font(.system(size: 11, weight: .semibold))
                .foregroundColor(.white.opacity(current ? 0.85 : 0.4))
            if current {
                Shimmer(text: a.text, base: .white.opacity(0.8), size: 12.5)
            } else {
                Text(a.text).font(.system(size: 12.5)).foregroundColor(.white.opacity(0.45)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}


/// Real frosted glass (behind-window blur), dark, for the open sheet.
struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = NSAppearance(named: .vibrantDark)
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Black where it meets the notch, frosted glass as it opens downward.
struct NotchSurface: View {
    var open: Bool
    var body: some View {
        ZStack {
            Color.black
            if open {
                Glass().transition(.opacity)
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.9), location: 0.12),
                                       .init(color: .black.opacity(0.55), location: 0.45), .init(color: .black.opacity(0.62), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
    }
}
