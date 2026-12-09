import SwiftUI
import AppKit

/// The notch's light language: short glows on the island's edge. Fire from anywhere:
/// `model.fire(.done)`, or from a shell: `Wren --cue done` (distributed notification `io.github.sir-ad.wren.cue`).
enum LightCue: String, CaseIterable, Equatable {
    case ack, done, needsYou, copied, captured, charging, error

    enum Shape { case flash, breathe }

    var color: Color { GlowStyle.current.color(self) }
    /// Seconds a flash stays lit. needsYou holds until `clearHold()`.
    var duration: Double {
        switch self {
        case .ack: return 0.35
        case .copied, .captured: return 0.45
        case .done, .error: return 0.6
        case .charging: return 0.8
        case .needsYou: return .infinity
        }
    }
    var shape: Shape { self == .needsYou ? .breathe : .flash }
    var holds: Bool { duration.isInfinite }

    static let notification = Notification.Name("io.github.sir-ad.wren.cue")

    /// `Wren --cue <name>` from a terminal: posts the cue to the running app and exits.
    static func postFromCommandLine() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--cue") else { return }
        let name = i + 1 < args.count ? args[i + 1] : ""
        guard LightCue(rawValue: name) != nil || name == "clear" else {
            FileHandle.standardError.write(Data("cues: \(LightCue.allCases.map(\.rawValue).joined(separator: " ")) clear\n".utf8)); exit(2)
        }
        DistributedNotificationCenter.default().postNotificationName(notification, object: name, userInfo: nil, deliverImmediately: true)
        exit(0)
    }
}

/// The glow's personality (setting `glowStyle`): Aurora is today's colours, Ember is warm, Mono is white.
enum GlowStyle: String, CaseIterable {
    case aurora, ember, mono

    var label: String {
        switch self { case .aurora: return "Aurora"; case .ember: return "Ember"; case .mono: return "Mono" }
    }

    /// Set only while the Settings swatch is hovered, so the preview cue shows that style without saving it.
    static var preview: GlowStyle?

    static var current: GlowStyle {
        if let preview { return preview }
        return GlowStyle(rawValue: UserDefaults.standard.string(forKey: "glowStyle") ?? "") ?? .aurora
    }

    func color(_ c: LightCue) -> Color {
        switch self {
        case .aurora:
            switch c {
            case .ack: return ion
            case .done, .charging: return mint
            case .needsYou: return amber
            case .copied, .captured: return Color.white.opacity(0.6)
            case .error: return coral
            }
        case .ember:
            switch c {
            case .ack: return Color(red: 1.0, green: 0.62, blue: 0.30)
            case .done, .charging: return Color(red: 1.0, green: 0.80, blue: 0.35)     // warm gold
            case .needsYou: return Color(red: 1.0, green: 0.42, blue: 0.12)            // deep orange
            case .copied, .captured: return Color(red: 1.0, green: 0.90, blue: 0.78).opacity(0.6)
            case .error: return Color(red: 0.95, green: 0.20, blue: 0.22)              // red
            }
        case .mono:
            switch c {
            case .ack: return Color.white.opacity(0.7)
            case .done, .charging: return Color.white.opacity(0.8)
            case .needsYou: return Color(red: 1.0, green: 0.85, blue: 0.55)           // warm, keeps "needs you" distinct
            case .copied, .captured: return Color.white.opacity(0.45)
            case .error: return Color.white.opacity(0.6)
            }
        }
    }
}

private var cueWork: DispatchWorkItem?
private var lingerWork: DispatchWorkItem?
private var cueObserver: NSObjectProtocol?

extension NotchModel {
    /// A new cue replaces an older one; a held needsYou isn't displaced by a flash.
    /// While the cue lasts (+0.3 s) the resting island is kept visible (`cueLinger`); the usual hide rules
    /// (full screen, screen share) still win, so there it's a no-op. It never opens the HUD.
    func fire(_ c: LightCue) {
        if cue == .needsYou && c != .needsYou { return }
        cueWork?.cancel(); lingerWork?.cancel()
        if cue == c { cue = nil }                      // re-fire the same cue: restart the pulse
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.cueLinger = true
            self.cue = c
            guard !c.holds else { return }
            let w = DispatchWorkItem { [weak self] in if self?.cue == c { self?.cue = nil } }
            cueWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + c.duration, execute: w)
            self.endLinger(after: c.duration + 0.3)
        }
    }

    func clearHold() {
        guard cue == .needsYou else { return }
        cueWork?.cancel(); cue = nil
        endLinger(after: 0.3)
    }

    private func endLinger(after s: Double) {
        lingerWork?.cancel()
        let w = DispatchWorkItem { [weak self] in if self?.cue == nil { self?.cueLinger = false } }
        lingerWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    /// Listen for `io.github.sir-ad.wren.cue` (the CLI hook). Event-driven, no polling.
    func listenForCues() {
        guard cueObserver == nil else { return }
        cueObserver = DistributedNotificationCenter.default().addObserver(forName: LightCue.notification, object: nil, queue: .main) { [weak self] n in
            guard let name = n.object as? String else { return }
            if name == "clear" { self?.clearHold(); return }
            if let c = LightCue(rawValue: name) { self?.fire(c) }
        }
    }
}

/// 1.5 pt stroke on the island edge plus a soft glow. Reduce Motion: a plain 0.15 s fade, no breathe.
private struct LightCueGlow<S: Shape>: ViewModifier {
    let cue: LightCue?
    let active: Bool          // island visible; the breathe only runs while it is
    let shape: S
    @State private var last: LightCue = .ack
    @State private var lastColor: Color = .clear   // frozen at fire time, so a hover preview can't flip it mid-flash
    @State private var lit = false
    /// The breathe settles to a steady light after its first second (Phase 3 decision: steady amber when something
    /// needs you). An agent can wait for hours; a loop for all that time was one of Wren's bigger idle costs.
    @State private var settled = false
    @State private var fireID = 0

    func body(content: Content) -> some View {
        content.overlay(
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !(cue?.shape == .breathe && active && !Motion.reduce && !settled))) { tl in
                let breathing = cue?.shape == .breathe && !Motion.reduce && !settled
                let k = breathing ? 0.65 + 0.35 * sin(tl.date.timeIntervalSinceReferenceDate * .pi) : 1   // 2 s cycle
                ZStack {
                    shape.stroke(lastColor, lineWidth: 6).blur(radius: 6).opacity(0.55)
                    shape.stroke(lastColor, lineWidth: 1.5)
                }
                .opacity(lit && active ? k : 0)
            }
            .allowsHitTesting(false)
        )
        .onChange(of: cue) { _, c in
            if let c { last = c; lastColor = c.color }
            settled = false
            fireID += 1
            if c?.shape == .breathe {
                let id = fireID
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if id == fireID { withAnimation(Motion.content) { settled = true } } }
            }
            withAnimation(Motion.reduce ? .easeInOut(duration: 0.15) : (c == nil ? .easeIn(duration: 0.25) : .easeOut(duration: 0.1))) { lit = c != nil }
        }
    }
}

extension View {
    func lightCue<S: Shape>(_ cue: LightCue?, active: Bool = true, in shape: S) -> some View {
        modifier(LightCueGlow(cue: cue, active: active, shape: shape))
    }
}
