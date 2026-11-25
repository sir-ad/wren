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
