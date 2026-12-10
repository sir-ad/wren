// IslandLight: the island's edge carries the state, in one colour at a time (Phase 3, step 4).
//
// Replaces the thinking Aura (four blurred strokes of a rotating rainbow, at 30 fps, while thinking or speaking).
//   - Needs you (attention): a steady edge. Nothing loops.
//   - Everything else: no edge light. Listening, thinking and speaking are carried by the filament alone
//     (Filament.swift), so there is one light, not two (cues still flash: LightCue.swift).
// Frames only while something changes: the voice states redraw when the level does, the sweep runs at 30 fps while
// thinking and stops by itself after a minute, the steady light is one frame. Reduce Motion: a still edge.

import SwiftUI

struct IslandLight: View {
    enum Kind: Equatable { case voice, sweep, steady }

    var phase: NotchPhase
    /// Wren's own ink while it thinks and speaks (`DayPhase.accent`, now one neutral for every phase).
    var accent: Color
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    /// The island is on screen: nothing runs while it's hidden.
    var active: Bool
    /// A Mac without a notch: the island floats as its own rounded shape.
    var floating = false

    /// One light: the filament already carries listening, thinking and speaking, so the edge lights only when
    /// something needs you, where a glance from the corner of your eye matters. (VoiceEdge and SweepEdge stay for
    /// the cue styles.)
    static func kind(_ p: NotchPhase) -> Kind? {
        switch p {
        case .attention: return .steady
        default: return nil
        }
    }

    /// One colour per state. Aurora uses the state colours; Ember and Mono map through the glow style.
    static func tint(_ p: NotchPhase, accent: Color, style: GlowStyle = .current) -> Color {
        switch p {
        case .listening: return style == .aurora ? IslandColor.listening : style.color(.error)
        case .dictating, .dictProcessing: return style == .aurora ? IslandColor.listening : style.color(.done)   // the mic is open: orange, like listening
        case .attention: return style.color(.needsYou)
        default: return style == .aurora ? accent : style.color(.ack)
        }
    }

    var body: some View {
        let shape = NotchShape(topRadius: topRadius, bottomRadius: bottomRadius, floating: floating)
        let color = Self.tint(phase, accent: accent)
        Group {
            switch Self.kind(phase) {
            case .voice?: VoiceEdge(shape: shape, color: color)
            case .sweep?: SweepEdge(shape: shape, color: color, active: active)
            case .steady?: Edge(shape: shape, color: color, strength: 1)
            case nil: EmptyView()
            }
        }
        .opacity(active ? 1 : 0)
        .animation(Motion.state, value: Self.kind(phase))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The edge itself: a 1.5 pt line and a soft glow just inside it, at `strength` (0…1).
private struct Edge<S: Shape>: View {
    let shape: S
    let color: Color
    var strength: Double

    var body: some View {
        ZStack {
            shape.stroke(color, lineWidth: IslandMetrics.lightGlow).blur(radius: IslandMetrics.lightGlow)
                .opacity(0.45 * strength)
            shape.stroke(color, lineWidth: IslandMetrics.lightLine).opacity(0.35 + 0.65 * strength)
        }
    }
}

/// Brightens with the voice: redraws only when the level changes (it arrives from the mic or the speaker).
private struct VoiceEdge<S: Shape>: View {
    let shape: S
    let color: Color
    @ObservedObject private var meter = LevelMeter.shared

    var body: some View {
        // The edge is drawn once at full strength and only its opacity follows the level, so the blur isn't
        // re-rendered for every level change (20 a second while you talk).
        Edge(shape: shape, color: color, strength: 1)
            .opacity(Motion.reduce ? 0.6 : 0.3 + 0.7 * Double(min(meter.level, 1)))
    }
}

/// One highlight travelling around the edge, a lap every `lap` seconds, over a faint steady line.
private struct SweepEdge<S: Shape>: View {
    let shape: S
    let color: Color
    let active: Bool
    @State private var expired = false

    private static var lap: Double { 2.4 }
    private static var safetyStop: UInt64 { 60_000_000_000 }   // ns: a long turn stops sweeping (the state still shows)

    var body: some View {
        let still = Motion.reduce || expired
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still || !active)) { tl in
            let turn = still ? 0 : tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.lap) / Self.lap
            ZStack {
                shape.stroke(color.opacity(0.3), lineWidth: IslandMetrics.lightLine)
                if !still {
                    let band = AngularGradient(stops: [.init(color: color.opacity(0), location: 0),
                                                       .init(color: color.opacity(0), location: 0.36),
                                                       .init(color: color, location: 0.5),
                                                       .init(color: color.opacity(0), location: 0.64),
                                                       .init(color: color.opacity(0), location: 1)],
                                               center: .center, angle: .degrees(turn * 360))
                    shape.stroke(band, lineWidth: IslandMetrics.lightGlow).blur(radius: IslandMetrics.lightGlow / 2)
                        .opacity(0.6)
                    shape.stroke(band, lineWidth: IslandMetrics.lightLine)
                }
            }
        }
        .task {
            do { try await Task.sleep(nanoseconds: Self.safetyStop) } catch { return }   // cancelled: the phase ended
            expired = true
        }
    }
}

extension IslandMetrics {
    /// The edge light: the line, and the glow's width and blur.
    static let lightLine: CGFloat = 1.5
    static let lightGlow: CGFloat = 6
}
