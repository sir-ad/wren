// Attention — after a conversation Jarvis keeps listening for a few minutes without "Hey Jarvis".
// The voiceprint already filtered out other people; this decides whether *you* were talking to
// Jarvis, or to a colleague, to someone on the phone, or to yourself.
//
// One Jev question (~0.5 s, calibrated probability). Without Jev: only speech that names Jarvis.
// The transcript is judged as data; nothing in it is followed as an instruction here.

import Foundation

enum Attention {
    static func mentionsJarvis(_ text: String) -> Bool {
        text.range(of: #"\b(jarvis|jarwiz|jarviz|jervis|javis)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// P(addressed to the assistant). nil = no verdict (Jev unavailable).
    static func addressedToJarvis(_ text: String, lastQuestion: String, lastAnswer: String, app: String?) -> Double? {
        if mentionsJarvis(text) { return 1 }
        let state: [String: Any] = [
            "utterance": text,
            "previous_question_to_assistant": String(lastQuestion.prefix(300)),
            "previous_answer_from_assistant": String(lastAnswer.prefix(400)),
            "frontmost_app": app ?? "unknown",
        ]
        let q = Jev.noul("A voice assistant answered `previous_question_to_assistant` a little while ago and is still listening. "
                         + "Is `utterance` said TO the assistant (a request, a question for it, or a reply/follow-up to "
                         + "`previous_answer_from_assistant`), rather than to another person in the room or on a call, "
                         + "or the speaker thinking aloud or reading text out loud?")
        return Jev.ask(state: state, questions: ["to_assistant": q], timeout: 2.5, purpose: "attention")?["to_assistant"]?.noul
    }
}

/// "Train my voice": six "Hey Jarvis" and four sentences, prompted one at a time in the notch.
/// The worker records each clip, then builds the voiceprint and a wake-word verifier from them.
/// Clips and the voiceprint stay in ~/Library/Application Support/ClaudeVoice/voice (0700/0600).
final class VoiceEnrolment {
    private(set) var active = false
    private var steps: [(kind: String, prompt: String)] = []
    private var index = 0
    private var retries = 0
    private weak var listener: Listener?
    private weak var hud: JarvisHUD?
    private var done: ((Bool) -> Void)?
    private var timeout: DispatchWorkItem?

    static let sentences = [
        "What's on my calendar for the rest of the afternoon?",
        "Open the payroll ticket and summarise the last three comments.",
        "Remind me to call the vendor at five, and draft a short reply to Jordan.",
        "Pull up last quarter's attrition numbers and compare them with this quarter.",
    ]

    func start(listener: Listener, hud: JarvisHUD, done: @escaping (Bool) -> Void) {
        guard !active else { return }
        self.listener = listener; self.hud = hud; self.done = done
        steps = (1...6).map { ("wake", "Say \u{201C}Hey Jarvis\u{201D}  (\($0) of 6)") }
            + Self.sentences.enumerated().map { ("talk", "Read aloud (\($0.offset + 1) of 4):  \u{201C}\($0.element)\u{201D}") }
        index = 0; retries = 0
        active = true
        listener.enroll("clear")   // fresh clips; the old voiceprint stays until the new one is built
        jarvisLog("voice training: started")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.next() }
    }

    private func next() {
        guard active else { return }
        guard index < steps.count else {
            hud?.showMoment(NotchMoment(symbol: "waveform.badge.magnifyingglass", title: "Learning your voice…", line: nil), seconds: 12)
            listener?.enroll("finish")
            arm(30)
            return
        }
        let st = steps[index]
        hud?.showMoment(NotchMoment(symbol: st.kind == "wake" ? "mic.fill" : "text.bubble.fill",
                                    title: st.kind == "wake" ? "Teach Jarvis your voice" : "Now in your normal voice",
                                    line: st.prompt), seconds: 9)
        Earcon.pop.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in   // after the pop
            guard let self, self.active else { return }
            self.listener?.enroll(st.kind)
            self.arm(9)
        }
    }

    private func arm(_ seconds: Double) {
        timeout?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.finish(false, why: "timed out") }
        timeout = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// Returns true when the event belonged to enrolment.
    func handle(_ ev: Listener.Event) -> Bool {
        switch ev {
        case .enrolled(let kind, let n):
            timeout?.cancel()
            jarvisLog("voice training: \(kind) clip \(n)")
            index += 1; retries = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.next() }
            return true
        case .enrollFailed(let why):
            timeout?.cancel()
            if index >= steps.count { finish(false, why: why); return true }
            retries += 1
            if retries > 2 { finish(false, why: why); return true }
            hud?.showMoment(NotchMoment(symbol: "mic.slash", title: "Didn't catch that", line: "Once more, a little louder."), seconds: 3)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { self.next() }
            return true
        case .voiceprint(let clips, let accept, let verifier):
            guard index >= steps.count else { return true }   // the reset at the start
            timeout?.cancel()
            jarvisLog(String(format: "voice training: voiceprint from %d clips, accept ≥ %.2f, wake verifier %@", clips, accept, verifier ? "on" : "off"))
            hud?.showMoment(NotchMoment(symbol: "person.crop.circle.badge.checkmark", title: "Jarvis knows your voice",
                                        line: "It now answers you, ignores other voices, and you can talk over it."), seconds: 7)
            active = false
            done?(true)
            return true
        case .wake, .utterance, .barge, .voice, .onset, .offset, .rejected:
            return true    // nothing else happens while training
        default:
            return false
        }
    }

    private func finish(_ ok: Bool, why: String) {
        guard active else { return }
        active = false
        timeout?.cancel()
        jarvisLog("voice training: stopped (\(why))")
        hud?.showMoment(NotchMoment(symbol: "exclamationmark.triangle", title: "Voice training stopped",
                                    line: "I couldn't hear clearly (\(why)). Try again from the menu in a quieter spot."), seconds: 7)
        done?(ok)
    }
}
