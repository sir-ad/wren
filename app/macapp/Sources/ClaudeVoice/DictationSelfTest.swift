// `ClaudeVoice --dictation-selftest`: rule checks for the dictation pieces that need no microphone or model.

import Foundation

enum DictationSelfTest {
    static func run() -> Never {
        var fails = 0
        func eq(_ got: String, _ want: String, _ what: String) {
            if got == want { print("ok   \(what)") } else { fails += 1; print("FAIL \(what)\n     got:  \(got)\n     want: \(want)") }
        }
        // stutters
        eq(DictationCleanup.stutter("It's it's good and the the plan"), "It's good and the plan", "stutter collapses")
        eq(DictationCleanup.stutter("I knew that that was it"), "I knew that that was it", "stutter keeps that that")
        // stitching phrases
        let gap = 16000 / 4, far = 16000
        eq(DictationPipeline.join(["What more could we do for people?", "For people who work."], spans: [(0, 100), (100 + gap, 900)]),
           "What more could we do for people? For people who work.", "join: a question mark is never removed")
        eq(DictationPipeline.join(["We should ship on Friday.", "And then test it."], spans: [(0, 100), (100 + gap, 900)]),
           "We should ship on Friday and then test it.", "join: short gap + 'And' = one sentence")
        eq(DictationPipeline.join(["We should ship on Friday.", "And then test it."], spans: [(0, 100), (100 + far, 900)]),
           "We should ship on Friday. And then test it.", "join: long gap keeps the sentence break")
        eq(DictationPipeline.join(["Ask Max.", "Max knows."], spans: [(0, 100), (100 + gap, 900)]),
           "Ask Max. Max knows.", "join: a name is never lowercased")
        // field context
        eq(DictationContext.fitStart("Thanks a lot", before: "Hello Freya, "), "Thanks a lot", "fit: after comma+space, not a continuer: unchanged")
        eq(DictationContext.fitStart("And I will send it", before: "I will check, "), "and I will send it", "fit: continuer lowercased after a comma")
        eq(DictationContext.fitStart("then we ship", before: "Done."), " Then we ship", "fit: sentence end: capital and a space")
        eq(DictationContext.fitStart("then we ship", before: "Done.\n"), "Then we ship", "fit: after a line break: capital, no space")
        eq(DictationContext.fitStart("Max agrees", before: "I think"), " Max agrees", "fit: a name keeps its capital, space added")
        eq(DictationContext.fitStart("hello", before: nil), "hello", "fit: no field text, no change")
        // dictionary
        eq(DictationDictionary.key("Jarvis"), DictationDictionary.key("Charvis"), "sounds-like: Jarvis ~ Charvis")
        eq("\(DictationDictionary.distance("jarvis", "charvis"))", "2", "distance jarvis/charvis")
        eq(DictationCleanup.understand("Mm better UX. Mm, okay then").text, "Better UX. Okay then", "sentence-initial Mm removed")
        // guard
        eq(DictationGuard.reject(input: "so we ship friday", output: "We ship on Friday.", names: "") ?? "ok", "ok", "guard accepts a clean-up")
        eq(DictationGuard.reject(input: "so we should ship the leave module on friday right", output: "Sure! Here is the cleaned text: we should ship the leave module on Friday.", names: "") ?? "ok",
           "looks like a reply", "guard rejects a reply")
        eq(DictationGuard.reject(input: "we should ship the leave module on friday", output: "We should ship the leave module on Friday after approval from legal and finance teams.", names: "") ?? "ok",
           "too long (86 vs 41)", "guard rejects an addition (length)")
        eq(DictationGuard.reject(input: "we should ship the leave module on friday soon", output: "We should launch the payroll rollout on Friday morning.", names: "") ?? "ok".prefix(9).description,
           "new words: launch,payroll,rollout,morning", "guard rejects new words")
        // meaning invariant (audit F05): numbers, negators and dictionary names must survive a refine; every flip below
        // passed the old guard
        let dict: Set<String> = ["tara", "freya", "vanderberg"]
        func inv(_ rules: String, _ refined: String) -> String { DictationGuard.reject(input: rules, output: refined, names: "Tara, Freya", nameTokens: dict) ?? "ok" }
        eq(inv("i do not want the leave module on friday", "I do want the leave module on Friday."), "negation changed", "flip: do not want → do want")
        eq(inv("please transfer 15000 rupees to the vendor today", "Please transfer 50000 rupees to the vendor today."), "number changed", "flip: 15000 → 50000")
        eq(inv("we should not ship the leave module on friday", "We should ship the leave module on Friday."), "negation changed", "flip: should not ship → should ship")
        eq(inv("the meeting is on fifteen march at noon", "The meeting is on fifty March at noon."), "number changed", "flip: fifteen march → fifty march")
        eq(inv("don't approve Tara's leave request today", "Approve Tara's leave request today."), "negation changed", "flip: don't approve → approve")
        eq(inv("tell Tara and Freya about the leave request", "Tell Freya about the leave request."), "name changed", "flip: a dropped name")
        eq(inv("send it to Freya sorry Tara", "Send it to Freya."), "name changed", "flip: dropped corrected name")
        eq(inv("so we should ship the leave module on friday", "So we should ship the leave module on Friday."), "ok", "invariant passes: case and punctuation")
        eq(inv("um so we should ship the leave module on friday", "So we should ship the leave module on Friday."), "ok", "invariant passes: a filler removed")
        eq(inv("move it to fifteen march and pay twenty five percent", "Move it to 15 March and pay 25%."), "ok", "invariant passes: spoken numbers as digits")
        eq(inv("we do not want to ship on friday", "We don't want to ship on Friday."), "ok", "invariant passes: do not → don't")
        eq(inv("ask Tara to pay one hundred and twenty rupees", "Ask Tara to pay 120 rupees."), "ok", "invariant passes: one hundred and twenty → 120")
        eq(inv("call me at three thirty pm", "Call me at 3:30 pm."), "ok", "invariant passes: three thirty pm → 3:30 pm")
        eq("\(DictationInvariant.onlyCosmetic("um so we ship on friday right", "So we ship on Friday, right?"))", "true", "cosmetic: case, punctuation, filler")
        eq("\(DictationInvariant.onlyCosmetic("we ship friday", "We ship on Friday."))", "false", "cosmetic: an added word is not cosmetic")
        do {   // latency: no regex, no model; budget is microseconds a phrase
            let a = "so we should not ship the fifteen leave modules on friday for Tara and Freya because it is not ready", b = "So we should not ship the 15 leave modules on Friday for Tara and Freya, because it isn't ready."
            let n = 2000, t0 = Date()
            for _ in 0..<n { _ = DictationGuard.reject(input: a, output: b, names: "", nameTokens: dict) }
            let us = Date().timeIntervalSince(t0) * 1e6 / Double(n)
            print(String(format: "     guard + invariant: %.1f µs a phrase", us))
            eq(us < 200 ? "fast" : "slow \(us)", "fast", "invariant stays under 200 µs a phrase")
        }
        // sounds-like pass (words and neighbouring pairs; never an ordinary word)
        let K = DictationDictionary.key
        let ph = [K("Jarvis"): ["Jarvis"], K("Vanderberg"): ["Vanderberg"], K("Mariah"): ["Mariah"]]
        let wordRx = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])[A-Za-z]{3,}(?![\\p{L}\\p{N}])")
        func sl(_ t: String) -> String { DictationDictionary.soundsLike(t, word: wordRx, map: [:], ph: ph) }
        eq(sl("Ask Charvis to open it"), "Ask Jarvis to open it", "sounds-like: Charvis → Jarvis")
        eq(sl("The credit card charges were high"), "The credit card charges were high", "sounds-like: 'charges' is a word, left alone")
        eq(sl("Ask Vander berg about it"), "Ask Vanderberg about it", "sounds-like: pair 'Vander berg' → Vanderberg")
        eq(sl("Maria and Rohan met"), "Mariah and Rohan met", "sounds-like: Maria → Mariah")
        eq(sl("it is a jar visit"), "it is a jar visit", "sounds-like: two ordinary words are never merged")
        print(fails == 0 ? "all dictation checks passed" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
