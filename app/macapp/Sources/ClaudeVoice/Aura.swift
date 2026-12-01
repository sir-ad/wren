// Aura — the thinking aura (plans/v6-island.md §4, D6): an Apple-Intelligence-style glow around the island
// while Jarvis is thinking or speaking.
//
// Four stacked strokes of one rotating AngularGradient along the island's outline:
//   widths   ×1.5 / 0.8 / 0.3 / 0.1 of 4 pt    → 6, 3.2, 1.2, 0.4 pt
//   opacity  0.15 / 0.30 / 0.70 / 0.95
//   blur     12 / 8 / 2 / 0
// One TimelineView at 30 fps, a 5 s lap. It only exists while the phase is thinking or speaking, and it
// stops by itself after 60 s (a safety stop). Colours come from the current glow style (LightCue, T11).
// Reduce Motion: no rotation, only an opacity pulse.

import SwiftUI

struct ThinkingAura: View {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    @State private var expired = false

    private static let widths: [CGFloat] = [6, 3.2, 1.2, 0.4]
    private static let opacities: [Double] = [0.15, 0.30, 0.70, 0.95]
    private static let blurs: [CGFloat] = [12, 8, 2, 0]
    private static let lap: Double = 5
    private static let safetyStop: UInt64 = 60_000_000_000   // ns

    /// Aurora runs violet → ion → mint → amber → coral (the T11 default). Other styles use their own colours.
    static func palette() -> [Color] {
        let base = [LightCue.ack, .done, .needsYou, .error].map { $0.color }   // ion, mint, amber, coral (Aurora)
        if GlowStyle.current == .aurora { return [violet] + base + [violet] }
        return base + [base[0]]
    }

    var body: some View {
        Group {
            if !expired {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { tl in
                    layers(tl.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .allowsHitTesting(false)
        .task {
            // Safety stop: a thinking turn that runs past a minute stops glowing (the state is still shown).
            do { try await Task.sleep(nanoseconds: Self.safetyStop) } catch { return }   // cancelled: the phase ended
            expired = true
            jarvisLog("aura: off (60 s safety stop)")
        }
        .onAppear { jarvisLog("aura: on") }
        .onDisappear { jarvisLog("aura: off") }
    }

    private func layers(_ t: Double) -> some View {
        let colors = Self.palette()
        let angle = Motion.reduce ? 0 : (t.truncatingRemainder(dividingBy: Self.lap) / Self.lap) * 360
        // Reduce Motion: the glow breathes in place instead of turning.
        let pulse = Motion.reduce ? 0.6 + 0.4 * sin(t * 2 * .pi / 2.5) : 1
        return ZStack {
            ForEach(0..<4, id: \.self) { i in
                NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
                    .stroke(AngularGradient(colors: colors, center: .center, angle: .degrees(angle)),
                            lineWidth: Self.widths[i])
                    .blur(radius: Self.blurs[i])
                    .opacity(Self.opacities[i] * pulse)
            }
        }
    }
}
