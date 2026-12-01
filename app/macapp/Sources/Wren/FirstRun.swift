import SwiftUI
import AppKit
import Combine

/// "Meet Wren": a three-step tour in the expanded notch, shown once (`firstRunDone` in UserDefaults).
/// Show the gesture, don't explain it. Skip works at every step.
///   1. Hold Right ⌥ (animated keycap) → advances on a real hold.
///   2. "Ask about your day." → sends "What's on my day?" down the normal typed path.
///   3. "It lights up when it needs you." → amber (.needsYou) then green (.done).
/// `Wren --first-run` forces the tour at launch; `Wren --first-run-do next|skip|replay`
/// nudges a running instance (for testing). Nothing here loops unless the tour is on screen.
final class FirstRun: ObservableObject {
    static let shared = FirstRun()
    static let doneKey = "firstRunDone"
    static let notification = Notification.Name("io.github.sir-ad.wren.firstrun")
    static let question = "What's on my day?"

    @Published private(set) var step = 0            // 0 = not showing, else 1…3
    @Published private(set) var nudge: String?      // a short hint under step 1 ("Hold a little longer.")
    @Published private(set) var finished = false    // last frame: "You're set."
    @Published private(set) var replayTick = 0      // restarts the keycap loop

    private weak var hud: WrenHUD?
    private var model: NotchModel? { hud?.model }
    private var ask: ((String) -> Void)?
    private var bag = Set<AnyCancellable>()
    private var observer: NSObjectProtocol?
    private var downAt: Date?
    private var asked = false, sawTurn = false

    static var forced: Bool { CommandLine.arguments.contains("--first-run") }
    static var done: Bool { UserDefaults.standard.bool(forKey: doneKey) }

    /// `--first-run-do next|skip|replay` from a terminal: posts to the running app and exits.
    static func postFromCommandLine() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--first-run-do") else { return }
        let what = i + 1 < args.count ? args[i + 1] : ""
        DistributedNotificationCenter.default().postNotificationName(notification, object: what, userInfo: nil, deliverImmediately: true)
        exit(0)
    }

    /// Wire in at launch. Shows the tour once, a few seconds after start so the notch exists.
    func start(hud: WrenHUD, ask: @escaping (String) -> Void) {
        self.hud = hud; self.ask = ask
        if observer == nil {
            observer = DistributedNotificationCenter.default().addObserver(forName: Self.notification, object: nil, queue: .main) { [weak self] n in
                switch n.object as? String {
                case "next": self?.advance("test")
                case "skip": self?.skip()
                case "replay": self?.replayGesture()
                case "show": self?.show()
                default: break
                }
            }
        }
        // Step 2 → 3 when the question's answer has been seen and the notch settles back to rest.
        hud.model.$phase.receive(on: DispatchQueue.main).sink { [weak self] p in self?.phaseChanged(p) }.store(in: &bag)
        if Self.forced || (!Self.done && Welcome.done) {   // a new install sees Welcome.swift first; it starts the tour
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.step == 0 else { return }
                if let m = self.model, m.sharing || m.meeting.active { wrenLog("firstrun: held back (share/call)"); return }
                self.show()
            }
        }
    }

    /// Menu: "Replay intro".
    func show() {
        guard step == 0, let model else { return }
        asked = false; sawTurn = false; finished = false; nudge = nil
        model.tourOn = true
        go(1)
    }

    // MARK: Steps

    private func go(_ n: Int) {
        withAnimation(Motion.state) { step = n; nudge = nil }
        wrenLog("firstrun: step \(n) shown")
        if n == 3 {
            model?.fire(.needsYou)          // amber, held until the user clears it
        }
        hud?.refreshTour()
    }

    private func advance(_ why: String) {
        guard step > 0, !finished else { return }
        wrenLog("firstrun: step \(step) advanced (\(why))")
        if step == 3 { finishDemo(); return }
        go(step + 1)
    }

    func skip() {
        guard step > 0 else { return }
        wrenLog("firstrun: step \(step) skipped")
        end()
    }

    private func end() {
        model?.clearHold()
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        withAnimation(Motion.close) { step = 0; finished = false; nudge = nil }
        model?.tourOn = false
        hud?.refreshTour()
        wrenLog("firstrun: done")
    }

    func replayGesture() { replayTick += 1; nudge = nil }

    /// Step 1 button (also reachable without the key): "Next".
    func next() { advance("button") }

    /// Step 2: ask the real question; the answer shows in the notch, then the tour picks up again.
    func askDay() {
        guard step == 2, !asked else { return }
        asked = true
        wrenLog("firstrun: step 2 asked")
        ask?(Self.question)
    }

    /// Step 3: the user cleared the amber cue → green, then wrap up.
    func clearAmber() {
        guard step == 3, !finished else { return }
        advance("cleared")
    }

    private func finishDemo() {
        model?.clearHold()
        model?.fire(.done)                  // green
        withAnimation(Motion.state) { finished = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self, self.finished else { return }
            self.end()
        }
    }

    private func phaseChanged(_ p: NotchPhase) {
        guard step == 2, asked else { return }
        if p != .rest { sawTurn = true; return }
        if sawTurn { advance("answered") }
    }

    // MARK: Push-to-talk (called from main.swift's pttDown/pttUp)

    /// True while step 1 is showing: the hold belongs to the tour, not to a real question.
    func pttDown() -> Bool {
        guard step == 1 else { return false }
        downAt = Date()
        return true
    }
    func pttUp() {
        guard step == 1, let t = downAt else { return }
        downAt = nil
        if Date().timeIntervalSince(t) >= 0.4 { advance("held ⌥") }
        else { withAnimation(Motion.state) { nudge = "Hold a little longer, then let go." } }
    }
}

// MARK: - View

struct FirstRunView: View {
    @ObservedObject var tour: FirstRun
    var keyName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch tour.step {
            case 1: stepOne
            case 2: stepTwo
            case 3: stepThree
            default: EmptyView()
            }
            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    ForEach(1...3, id: \.self) { i in
                        Capsule().fill(i == tour.step ? ion : Color.white.opacity(0.22)).frame(width: i == tour.step ? 16 : 6, height: 6)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(tour.step) of 3")
                Spacer()
                if tour.step == 1 {
                    link("Replay the gesture") { tour.replayGesture() }
                    link("Next") { tour.next() }
                }
                link(tour.finished ? "Close" : "Skip the tour") { tour.skip() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func link(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundColor(.white.opacity(0.6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: 15.5, weight: .semibold)).foregroundColor(.white.opacity(0.95))
    }
    private func line(_ s: String) -> some View {
        Text(s).font(.system(size: 12.5)).foregroundColor(.white.opacity(0.66)).fixedSize(horizontal: false, vertical: true)
    }

    private var stepOne: some View {
        HStack(alignment: .center, spacing: 18) {
            KeycapLoop(label: keyName, tick: tour.replayTick)
            VStack(alignment: .leading, spacing: 6) {
                title("Hold to talk. Let go to send.")
                line(tour.nudge ?? "Try it now: hold \(keyName).")
            }
        }
    }

    private var stepTwo: some View {
        VStack(alignment: .leading, spacing: 8) {
            title("Ask about your day.")
            line("Wren reads your calendar. Nothing leaves your Mac except the question.")
            Button { tour.askDay() } label: {
                Text("Ask “\(FirstRun.question)”").font(.system(size: 12.5, weight: .semibold)).foregroundColor(.black.opacity(0.85))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(ion))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ask what's on my day")
        }
    }

    private var stepThree: some View {
        VStack(alignment: .leading, spacing: 8) {
            if tour.finished {
                title("You're set.")
                line("Hold \(keyName) any time. Green means done.")
            } else {
                title("It lights up when it needs you.")
                line("Amber means Wren is waiting on you. Clear it and it turns green.")
                Button { tour.clearAmber() } label: {
                    Text("Clear the amber").font(.system(size: 12.5, weight: .semibold)).foregroundColor(.black.opacity(0.85))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(amber))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the amber light")
            }
        }
    }
}

/// A keycap that presses down and comes back up, repeating every 1.6 s while it's on screen.
/// The loop lives in `.task`, so it stops the moment the view leaves. Reduce Motion: a still, pressed keycap.
private struct KeycapLoop: View {
    var label: String
    var tick: Int
    @State private var down = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.5)).frame(width: 74, height: 50).offset(y: 3)
            RoundedRectangle(cornerRadius: 9)
                .fill(LinearGradient(colors: [Color.white.opacity(down ? 0.16 : 0.26), Color.white.opacity(down ? 0.10 : 0.16)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(down ? ion.opacity(0.85) : Color.white.opacity(0.25), lineWidth: 1))
                .overlay(Text(label).font(.system(size: 14, weight: .semibold)).foregroundColor(.white.opacity(down ? 1 : 0.8)))
                .frame(width: 74, height: 50)
                .offset(y: down ? 3 : 0)
                .shadow(color: ion.opacity(down ? 0.5 : 0), radius: 8)
        }
        .frame(width: 80, height: 58)
        .task(id: tick) {
            if Motion.reduce { down = true; return }
            down = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)         // rest
                if Task.isCancelled { break }
                withAnimation(.easeOut(duration: 0.14)) { down = true }
                try? await Task.sleep(nanoseconds: 800_000_000)         // held
                if Task.isCancelled { break }
                withAnimation(.easeOut(duration: 0.2)) { down = false }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        .accessibilityLabel("The \(label) key, pressed and released")
    }
}
