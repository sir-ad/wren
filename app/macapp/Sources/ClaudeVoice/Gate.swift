// Gate — "sure before speaking" (plans/next-level.md §8). Decides what Jarvis does with a short or garbled
// request *before* any spoken reply, so speech that wasn't meant for Jarvis never gets an answer out loud.
//
// Why: a spoken "Didn't catch that. Again?" leaves the floor open for a follow-up, the room's next sound is
// heard as one, declined out loud again, and so on: 2026-11-22 13:13–13:18 ("Gets Goat", "Ajar Mishram",
// "you", "Arm", "Jermes, Compte", "Teej Arvis", "Sous-Tit"), all from attention mode with no wake word.
//
// The rule: a fragment from a turn you started on purpose (the key, typing, or the wake word) is answered;
// a fragment from hands-free listening (attention, follow-up, talking over) is dropped without a sound.

import Foundation

enum Gate {
    enum Decision: Equatable {
        case pass                 // a real request: route it
        case reply(String)        // a deliberate turn that said too little: answer briefly
        case listenAgain          // the wake word, then a fragment: keep listening, say nothing
        case hint(String)         // a follow-up fragment: show it on screen, say nothing, don't reopen the floor
        case drop(String)         // hands-free noise: silence (the reason is logged)
    }

    /// `source`: "key", "typed", "wake", "attend", "follow" or "barge".
    static func decide(_ text: String, source: String, hasSelection: Bool) -> Decision {
        let t = Briefing.clean(text)
        let words = t.split(whereSeparator: { $0 == " " })
        let handsFree = source == "attend" || source == "follow" || source == "barge"
        let unheard = "Didn't catch that."
        // Whisper continuing its vocabulary prompt ("Shredho, Banaai, Tool, Jarvis,"): never a request.
        if AppDelegate.echoesPrompt(text) {
            return source == "follow" ? .hint(unheard) : handsFree ? .drop("prompt echo") : .reply("Didn't catch that. Again?")
        }
        guard words.count <= 2, !hasSelection else { return .pass }
        if t.range(of: #"\b(listening|open|close|quit|play|pause|show|translate|summari[sz]e|explain|rewrite|status|agenda|next|help|weather|news|search|google|call|remind|timer|note)\b"#,
                   options: .regularExpression) != nil { return .pass }
        // Answers to "Shall I…?" go to Claude, which knows what was offered.
        if t.range(of: #"^(yes|yeah|yep|sure|ok(ay)?,? (go|do it)|go ahead|do it|please do|yes please|sounds good)\b"#,
                   options: .regularExpression) != nil { return .pass }
        // Right after an answer you may well be talking to Jarvis: say so on screen, silently.
        if source == "follow" { return words.isEmpty ? .drop("empty follow-up") : .hint(unheard) }
        if handsFree { return .drop("fragment (\(words.count) word(s))") }
        if source == "wake" { return .listenAgain }
        let closing = t.range(of: #"^(no|nope|nothing|never ?mind|cancel|stop|thanks|thank you|ok|okay|cool|fine)$"#,
                              options: .regularExpression) != nil
        return .reply(closing ? "Okay." : "Didn't catch that. Again?")
    }

    /// Replies that say Jarvis didn't get it. They must not reopen the floor for a follow-up (from any lane,
    /// Claude included: "Your message cut off after 'Zero'").
    static func isNonAnswer(_ reply: String) -> Bool {
        reply.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"(?i)^(sorry,? )?(i )?(didn'?t|did not) (quite )?catch (that|it)|^your (message|question) (cut off|got cut)|^unlock and i'?ll tell you|^could you (say|repeat) (that|it) again"#,
                   options: .regularExpression) != nil
    }

    // MARK: Counts for the energy panel (today only)

    private static let d = UserDefaults.standard
    private static func key(_ k: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return "gate.\(f.string(from: Date())).\(k)"
    }
    /// Speech dropped without a reply (noise, other voices, not addressed to Jarvis, fragments).
    static func dropped() { d.set(d.integer(forKey: key("dropped")) + 1, forKey: key("dropped")) }
    static var droppedToday: Int { d.integer(forKey: key("dropped")) }

    // MARK: Replay check (--gate-check <memory log>…)

    /// Replays logged questions ("- HH:MM [how] Q: … → A: …") through the gate, as if each came from hands-free
    /// attention (the worst case). Turns an earlier lane answered (fast actions, small talk, briefings) never reach
    /// the gate, so they're counted apart: only fragment replies and model turns are re-decided.
    static func replay(_ paths: [String]) {
        var earlier = 0, routed = 0, silenced: [String] = [], lost: [String] = []
        let fragmentReplies: Set<String> = ["Didn't catch that. Again?", "Okay."]
        for p in paths {
            guard let txt = try? String(contentsOfFile: p, encoding: .utf8) else { continue }
            for line in txt.split(separator: "\n") {
                guard let qr = line.range(of: "Q: "), let ar = line.range(of: " → A: ", range: qr.upperBound..<line.endIndex) else { continue }
                let q = String(line[qr.upperBound..<ar.lowerBound]).trimmingCharacters(in: .whitespaces)
                let a = String(line[ar.upperBound...]).trimmingCharacters(in: .whitespaces)
                let how = line.range(of: "[action]") != nil ? "action" : "model"
                if how == "action", !fragmentReplies.contains(a) { earlier += 1; continue }
                switch decide(AppDelegate.stripWakePhrase(q), source: "attend", hasSelection: false) {
                case .pass: routed += 1
                default:
                    // Was it a real request that got a real answer from a model before?
                    if how == "model", !isNonAnswer(a) { lost.append("\(q)  →  \(a.prefix(60))") } else { silenced.append(q) }
                }
            }
        }
        print("Silenced (spoken non-answers or noise before, silence now): \(silenced.count)")
        for q in silenced { print("  · " + String(q.prefix(70))) }
        print("Real answers the gate would now drop if heard hands-free: \(lost.count)")
        for q in lost { print("  ! " + q) }
        print("Answered by an earlier lane (unchanged): \(earlier) · routed on to the models: \(routed)")
    }
}
