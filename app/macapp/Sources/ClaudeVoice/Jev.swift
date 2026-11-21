// Jev — TypeSafe's System One model: typed judgments (yes/no, choice, score, box) with calibrated
// probabilities, ~0.5 s per request from here, many questions answered in parallel in one request.
//
// Jarvis uses it where an LLM's guess isn't good enough on its own:
// • meetings: drop speech-to-text garbage before it reaches the transcript, and check every
//   insight against what was actually said (or the knowledge base) before it's shown;
// • dictation: reject a "polish" that changed what you said;
// • images: anything above can also look at a screenshot or camera frame (Box finds where).
// It never writes text; generation stays with Claude / the local model.
//
// Key: ~/.config/typesafe/key (0600, outside ~/.jarvis so voice turns can't read it).
// Data sent: the text (or image) being judged, nothing else. Off switch: menu "Use Jev checks".

import Foundation

enum Jev {
    struct Answer {
        var noul: Double?                    // P(yes) for a Noul
        var choice: String?                  // Choice
        var score: Double?                   // Score (0…levels-1)
        var probabilities: [String: Double] = [:]
        var confidence: Double?
        var box: (top: Double, bottom: Double, left: Double, right: Double)?
    }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "jev.enabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "jev.enabled") }
    }

    private static let keyPath = NSString(string: "~/.config/typesafe/key").expandingTildeInPath
    private static let apiKey: String? = {
        guard let s = try? String(contentsOfFile: keyPath, encoding: .utf8) else { return nil }
        let k = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return k.isEmpty ? nil : k
    }()

    static var isAvailable: Bool { enabled && apiKey != nil && !offline }

    /// After repeated failures, stay quiet for a while instead of adding latency to everything.
    private static var failures = 0
    private static var offlineUntil = Date.distantPast
    private static var offline: Bool { Date() < offlineUntil }
    private static let lock = NSLock()

    // MARK: Question builders

    static func noul(_ instructions: String) -> [String: Any] { ["type": "noul", "instructions": instructions] }
    static func choice(_ instructions: String, _ criteria: [String: String]) -> [String: Any] {
        ["type": "choice", "instructions": instructions, "criteria": criteria]
    }
    static func score(_ instructions: String, _ levels: [String]) -> [String: Any] {
        ["type": "score", "instructions": instructions, "criteria": levels]
    }
    static func box(_ instructions: String) -> [String: Any] { ["type": "box", "instructions": instructions] }

    // MARK: Request

    /// Blocking (call off the main thread). `images`: reference → JPEG/PNG bytes; write the reference
    /// anywhere in `state` or a question and Jev sees the picture there. nil = unavailable or failed.
    static func ask(state: Any, questions: [String: [String: Any]], images: [String: Data] = [:],
                    timeout: TimeInterval = 4, purpose: String) -> [String: Answer]? {
        guard isAvailable, let key = apiKey, !questions.isEmpty else { return nil }
        var body: [String: Any] = ["model": "jev-latest", "state": state, "questions": questions]
        if !images.isEmpty {
            body["assets"] = images.mapValues { d -> [String: Any] in
                ["type": "image", "format": d.starts(with: [0x89, 0x50]) ? "png" : "jpg", "data_base64": d.base64EncodedString()]
            }
        }
        guard let json = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: URL(string: "https://api.typesafe.ai/v1/systemone")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !images.isEmpty || questions.values.contains(where: { $0["type"] as? String == "box" }) {
            req.setValue("true", forHTTPHeaderField: "TypeSafe-Danger-Zone-Images")
        }
        req.httpBody = json
        req.timeoutInterval = timeout
        let started = Date()
        let sem = DispatchSemaphore(value: 0)
        var out: [String: Answer]?
        var status = 0
        URLSession.shared.dataTask(with: req) { d, r, _ in
            status = (r as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let answers = j["answers"] as? [String: [String: Any]] {
                out = answers.mapValues(parse)
                // $0.042 per million input tokens (TypeSafe's published rate, as Jev Browser uses).
                if let u = j["usage"] as? [String: Any], let t = u["input_tokens"] as? Int { Spend.add(jev: Double(t) / 1e6 * 0.042) }
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 0.5)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        lock.lock()
        if out == nil {
            failures += 1
            if failures >= 3 { offlineUntil = Date().addingTimeInterval(600); failures = 0 }
        } else { failures = 0 }
        lock.unlock()
        jarvisLog("jev: \(purpose) · \(questions.count) q · \(ms) ms\(out == nil ? " · failed (\(status))" : "")")
        return out
    }

    private static func parse(_ a: [String: Any]) -> Answer {
        var x = Answer()
        x.noul = a["noul"] as? Double
        x.choice = a["choice"] as? String
        x.score = a["score"] as? Double
        x.confidence = a["confidence"] as? Double
        x.probabilities = (a["probabilities"] as? [String: Double]) ?? [:]
        if let b = a["box"] as? [String: Double], let t = b["top"], let bo = b["bottom"], let l = b["left"], let r = b["right"] {
            x.box = (t, bo, l, r)
        }
        return x
    }
}

// MARK: - The checks Jarvis uses

extension Jev {
    /// Probability each chunk is real meeting speech (not Whisper garbage). nil = no verdict (keep).
    /// Calibrated on a real Hinglish call: garbage ≤0.56 (one short outlier), real lines ≥0.73.
    static func speechIsReal(_ chunks: [String]) -> [Double]? {
        guard !chunks.isEmpty else { return [] }
        var qs: [String: [String: Any]] = [:]
        for i in chunks.indices {
            qs["c\(i)"] = noul("Is `chunks[\(i)]` a faithful transcript of real work-meeting speech (English, Hindi or Hinglish), "
                               + "as opposed to speech-recognition garbage: unrelated or nonsensical phrases strung together, "
                               + "loops, or text that doesn't follow from itself?")
        }
        guard let a = ask(state: ["chunks": chunks], questions: qs, purpose: "transcript check") else { return nil }
        return chunks.indices.map { a["c\($0)"]?.noul ?? 1 }
    }

    /// Is each insight supported (said in the transcript, or for a fact, shown by the knowledge base
    /// and tied to what's being discussed)? Returns P(show) per insight; show at ≥ 0.6. nil = no verdict.
    /// Calibration (synthetic Hinglish call, 3 runs): true action 0.87 vs invented 0.01, true decision 0.69,
    /// over-reaching restatement 0.28; true KB fact 0.63–0.81 vs off-topic fact 0.00. Usefulness barely separates them, so it's only a floor, not a multiplier.
    static func insightsHold(_ insights: [MeetingInsight], transcript: String, kb: String) -> [Double]? {
        guard !insights.isEmpty else { return [] }
        var qs: [String: [String: Any]] = [:]
        for (i, ins) in insights.enumerated() {
            if ins.kind == "fact" {
                qs["s\(i)"] = noul("Do the `knowledge_base` sections directly show that `insights[\(i)]` is true about Acme?")
                qs["r\(i)"] = noul("Is `insights[\(i)]` about something the people in `transcript` were actually discussing in its last few lines?")
                qs["q\(i)"] = noul("Does `insights[\(i)]` answer or inform a question, request or claim made in `transcript`?")
            } else {
                qs["x\(i)"] = noul("Does `insights[\(i)]` add anything (an owner, action, date or promise) that is not in `transcript`?")
                qs["q\(i)"] = noul("Is `insights[\(i)]` a faithful English restatement of a commitment or decision someone made in `transcript` (which may be in Hindi or Hinglish)?")
            }
            qs["u\(i)"] = score("How useful would `insights[\(i)]` be to a product leader in this meeting right now?",
                                ["Useless or obvious", "Mildly useful", "Clearly useful now"])
        }
        let state: [String: Any] = ["transcript": String(transcript.suffix(6000)), "knowledge_base": String(kb.prefix(6000)),
                                    "insights": insights.map { "\($0.kind): \($0.text)" }]
        guard let a = ask(state: state, questions: qs, timeout: 5, purpose: "insight check") else { return nil }
        return insights.enumerated().map { i, ins in
            func n(_ k: String) -> Double { a[k + "\(i)"]?.noul ?? 0 }
            guard (a["u\(i)"]?.score ?? 0) >= 0.5 else { return 0 }        // useless or obvious: never interrupt
            // Actions/decisions: a faithful restatement that adds nothing. "Adds anything?" is the sharpest
            // signal (true 0.09 vs invented 0.95, stable across runs); faithful-restatement covers Hinglish.
            return ins.kind == "fact" ? min(n("s"), max(n("r"), n("q"))) : n("q") * (1 - n("x"))
        }
    }

    /// Did the polished dictation keep exactly what was said? nil = no verdict.
    static func polishIsFaithful(raw: String, polished: String) -> Double? {
        let a = ask(state: ["dictated": raw, "cleaned": polished],
                    questions: ["same": noul("Does `cleaned` say the same thing as `dictated`, only with fixed punctuation, casing, "
                                             + "filler words or obvious speech-to-text slips, and nothing added, dropped or reworded in meaning?")],
                    timeout: 1.2, purpose: "dictation check")
        return a?["same"]?.noul
    }
}
