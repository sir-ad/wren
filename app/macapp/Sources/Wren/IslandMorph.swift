// IslandMorph: one island that changes shape, not a set of views that swap (Phase 3, step 3).
//
// The island's outline was already one shape (NotchShape: animatable corner radii; width and height follow the
// content under `Motion`). What swapped was what's inside it: the listening pill's eyes and words faded out as the
// sheet's hero row faded in. Now the parts that carry through a turn keep their identity and move:
//   - the eyes (the Reactor): the pill's 24 pt mark grows into the hero row's mark, and after the answer it flies
//     back to the ear at rest (`MorphID.mark`, `MorphID.ear`);
//   - your question: the live captions in the pill become the hero row's title (`MorphID.title`).
// Under Reduce Motion nothing moves: the state change is the tokens' short fade.
//
// `--island-gallery --morph <dir>` renders each transition of a turn as a frame strip (real views, real animation,
// captured mid-flight) so the motion can be looked at like any other state.

import AppKit
import SwiftUI

enum MorphID {
    /// The eyes: the pill's mark ↔ the hero row's mark (the same id as the page header's, so Agents/Shelf still glide).
    static let mark = PageHeaderID.mark
    /// The question: the live captions ↔ the hero row's title.
    static let title = PageHeaderID.title
    /// The ear at rest (the RestAvatar's id): where the hero's mark goes when the answer folds away.
    static let ear = "avatar"
}

extension View {
    /// Matched geometry for the island's morph. When `on` is false the view keeps the modifier with an id of its own,
    /// so turning the morph on or off never changes the view's identity (that would cross-fade it instead of moving
    /// it). Reduce Motion turns every morph off.
    @ViewBuilder func morph(_ id: String, in ns: Namespace.ID?, _ on: Bool = true) -> some View {
        if let ns {
            matchedGeometryEffect(id: on && !Motion.reduce ? id : id + ".still", in: ns)
        } else { self }
    }
}

extension View {
    /// Matched geometry that moves a block without resizing it: text keeps its own width on the way, so it never
    /// wraps into a narrower box mid-flight (the question flying from the pill into the hero row).
    @ViewBuilder func morphMoving(_ id: String, in ns: Namespace.ID?) -> some View {
        if let ns { matchedGeometryEffect(id: id, in: ns, properties: .position) } else { self }
    }
}

extension NotchPhase {
    /// A voice turn, from your first word to the answer: the phases whose marks morph into each other.
    var isTurn: Bool {
        switch self {
        case .listening, .transcribing, .thinking, .speaking, .done: return true
        default: return false
        }
    }
}

extension Motion {
    /// A hover tint coming on or off.
    static var hover: Animation { .easeOut(duration: reduce ? 0.1 : 0.12) }
    /// The light of the moment changing (dawn → day …): slow enough that you don't notice it happen.
    static var ambient: Animation { reduce ? .easeOut(duration: 0.15) : .easeInOut(duration: 1.2) }
    /// The power-on scan: the line's travel, and its fade at the end.
    static var sweep: Animation { .easeOut(duration: 0.75) }
    static var sweepFade: Animation { .easeIn(duration: 0.3).delay(0.5) }
    /// One block giving way to another in the same place (the trace to the answer, "Listening" to your words): the old
    /// one is gone before the new one arrives, so two texts are never on top of each other.
    static var swapOut: Animation { .easeIn(duration: 0.08) }
    static var swapIn: Animation { .easeOut(duration: reduce ? 0.12 : 0.18).delay(0.08) }
}

extension AnyTransition {
    /// See `Motion.swapOut` / `swapIn`.
    static var swap: AnyTransition {
        .asymmetric(insertion: .opacity.animation(Motion.swapIn), removal: .opacity.animation(Motion.swapOut))
    }
}

// MARK: - Playback

/// `--island-gallery --play`: plays a turn's transitions in a window at the top left of the screen, one every
/// `MorphPlay.every` seconds, then quits. Real views and real animation, so the motion can be recorded and looked at
/// frame by frame (`screencapture -v -R <rect>`; the rect is printed). Gallery stills can't show motion, and an
/// in-process capture shows Core Animation's end values, not what's on screen.
@MainActor
enum MorphPlay {
    static var requested: Bool { CommandLine.arguments.contains("--play") }
    static let size = CGSize(width: 680, height: 260)
    static let every: Double = 1.5
    static let holdSeconds: Double = 14
    private static var window: NSWindow?

    static func play() {
        let q = "What's left on the payroll release?"
        let step = NotchActivity(symbol: "calendar", text: "Reading your calendar")
        let answer = "Two things: the tax table update, which Leo ships Thursday, and sign-off from finance."
        let m = GalleryFixtures.model(GalleryFixtures.inputs()) { m in m.hovering = false; m.turnStart = Date() }
        let host = NSHostingView(rootView: GalleryDesk(notch: GalleryFixtures.notch, bar: GalleryFixtures.bar) {
            GalleryFixtures.island(m)
        }.frame(width: size.width, height: size.height))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = host
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]   // shows over a full-screen app too
        w.ignoresMouseEvents = true
        let screen = NSScreen.main?.frame ?? .zero
        let top: CGFloat = 80, left: CGFloat = 40
        w.setFrame(NSRect(x: screen.minX + left, y: screen.maxY - top - size.height, width: size.width, height: size.height), display: true)
        w.orderFrontRegardless()
        window = w
        print("island-morph: rect \(Int(left)),\(Int(top)),\(Int(size.width)),\(Int(size.height)) every \(every)s")

        // The changes, the way NotchHUD makes them: the content first (no animation), then the phase in Motion.open
        // (or Motion.close when it folds away).
        let steps: [(Bool, (NotchModel) -> Void, (NotchModel) -> Void)] = [
            (false, { _ in }, { $0.phase = .listening }),
            (false, { $0.heard = q; $0.level = 0.6 }, { _ in }),
            (false, { $0.activity = step; $0.trace = [step] }, { $0.phase = .thinking }),
            (false, { $0.activity = nil; $0.reply = answer }, { $0.phase = .speaking }),
            (false, { _ in }, { $0.phase = .done }),
            (true, { _ in }, { $0.phase = .rest }),
        ]
        // `--hold <listening|thinking|speaking|attention|rest>`: stay in one state for `holdSeconds`, with a voice-like
        // level fed at 20 Hz for the voice states, so its cost can be measured (`ps -o cputime`).
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--hold"), i + 1 < a.count {
            let hold = a[i + 1]
            m.heard = q; m.activity = step; m.trace = [step]
            if hold == "speaking" { m.activity = nil; m.reply = answer }
            switch hold {
            case "listening": m.phase = .listening
            case "thinking": m.phase = .thinking
            case "speaking": m.phase = .speaking
            case "attention": m.phase = .attention(ModelRouter.signInHelp)
            default: m.phase = .rest; m.hovering = true
            }
            if hold == "listening" || hold == "speaking" {
                let t0 = Date()
                Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                    let t = Date().timeIntervalSince(t0)
                    LevelMeter.shared.level = CGFloat(max(0, 0.45 + 0.35 * sin(t * 9) * sin(t * 2.3)))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + holdSeconds) { exit(0) }
            return
        }
        for (i, s) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + every * Double(i + 1)) {
                s.1(m)
                withAnimation(s.0 ? Motion.close : Motion.open) { s.2(m) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + every * Double(steps.count + 1) + 0.5) { exit(0) }
    }
}
