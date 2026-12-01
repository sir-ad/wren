// Jev — TypeSafe's System One model: typed judgments (yes/no, choice, score, box) with calibrated
// probabilities, ~0.5 s per request from here, many questions answered in parallel in one request.
//
// Wren uses it where an LLM's guess isn't good enough on its own:
// • meetings: drop speech-to-text garbage before it reaches the transcript, and check every
//   insight against what was actually said (or the knowledge base) before it's shown;
// • dictation: reject a "polish" that changed what you said;
// • images: anything above can also look at a screenshot or camera frame (Box finds where).
// It never writes text; generation stays with Claude / the local model.
//
// Opt-in. Off until the user adds their own key (Welcome → About you, or `wren-jev key` in Terminal); it's never assumed.
// Key: ~/.config/typesafe/key (0600, outside ~/.wren so voice turns can't read it).
// Data sent: the text (or image) being judged, nothing else. Off switch: Settings → Intelligence.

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
        get { UserDefaults.standard.object(forKey: "jev.enabled") as? Bool ?? false }   // opt-in
        set { UserDefaults.standard.set(newValue, forKey: "jev.enabled") }
    }

    /// Pinned on purpose: TypeSafe says outputs can change between releases, and every threshold in
    /// this app was calibrated against this version. Move it only after re-running the calibration
    /// cases. Override for a trial with: defaults write io.github.sir-ad.wren jev.model jev-latest
    static var model: String { UserDefaults.standard.string(forKey: "jev.model") ?? "jev-1.14.0" }

    static let keyPath = NSString(string: "~/.config/typesafe/key").expandingTildeInPath
    /// Read when needed (a key the user adds or removes applies at once, with no relaunch).
    private static var apiKey: String? {
        guard let s = try? String(contentsOfFile: keyPath, encoding: .utf8) else { return nil }
        let k = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return k.isEmpty ? nil : k
    }
    static var hasKey: Bool { apiKey != nil }

    /// The user's own key, entered by them: saved privately (folder 700, file 600) and Jev switched on.
    /// An empty key removes it and switches Jev off.
    static func saveKey(_ raw: String) {
        let k = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        if k.isEmpty {
            try? fm.removeItem(atPath: keyPath)
            enabled = false
            wrenLog("jev: key removed, Jev off")
            return
        }
        let dir = (keyPath as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard fm.createFile(atPath: keyPath, contents: Data((k + "\n").utf8), attributes: [.posixPermissions: 0o600]) else {
            wrenLog("jev: couldn't save the key"); return
        }
        enabled = true
        wrenLog("jev: key added by the user, Jev on")
    }

    static var isAvailable: Bool { enabled && apiKey != nil && !offline }

    /// After repeated failures, stay quiet for a while instead of adding latency to everything.
    /// Per purpose: a burst of failing Muse checks must not switch off voice-command routing (it used to).
    /// A real outage still trips the global breaker, after 6 failures in a row across purposes.
    private static var failures: [String: Int] = [:]
    private static var pausedUntil: [String: Date] = [:]
    private static var globalFailures = 0
    private static var globalOfflineUntil = Date.distantPast
    private static var offline: Bool { Date() < globalOfflineUntil }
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
                    timeout: TimeInterval = 4, purpose: String, sortedKeys: Bool = false) -> [String: Answer]? {
        guard isAvailable, let key = apiKey, !questions.isEmpty else { return nil }
        lock.lock(); let paused = (pausedUntil[purpose] ?? .distantPast) > Date(); lock.unlock()
        if paused { return nil }
        var body: [String: Any] = ["model": model, "state": state, "questions": questions]
        if !images.isEmpty {
            body["assets"] = images.mapValues { d -> [String: Any] in
                ["type": "image", "format": d.starts(with: [0x89, 0x50]) ? "png" : "jpg", "data_base64": d.base64EncodedString()]
            }
        }
        // sortedKeys: a fixed option order (Jev leans toward the first option, and Swift dictionaries come out
        // in a different order every launch). Off by default so the calibrated checks keep behaving as before.
        guard let json = try? JSONSerialization.data(withJSONObject: body, options: sortedKeys ? [.sortedKeys] : []) else { return nil }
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
        var (out, status) = attempt(req, timeout: timeout)
        // One retry, only for a fast failure (connection reset, 5xx): the checks are pure judgments, so
        // repeating one is safe. A full timeout is not retried: that would double the wait.
        var retried = false
        if out == nil, status == 0 || (500...599).contains(status) {
            let spent = Date().timeIntervalSince(started)
            if spent < timeout * 0.4 {
                retried = true
                Thread.sleep(forTimeInterval: 0.15)
                var again = req
                again.timeoutInterval = max(0.8, timeout - spent - 0.15)
                (out, status) = attempt(again, timeout: again.timeoutInterval)
            }
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        var pausedNote: String?
        lock.lock()
        if out == nil {
            let n = (failures[purpose] ?? 0) + 1
            failures[purpose] = n
            if n >= 3 {
                // Short pauses: a 15 s network blip (13:47 on 2026-11-22) should not cost 10 minutes of Jev.
                pausedUntil[purpose] = Date().addingTimeInterval(120); failures[purpose] = 0
                pausedNote = "jev: pausing \(purpose) for 2 min after 3 failures in a row"
            }
            globalFailures += 1
            if globalFailures >= 6 {
                globalOfflineUntil = Date().addingTimeInterval(45); globalFailures = 0
                pausedNote = "jev: pausing everything for 45 s after 6 failures in a row"
            }
        } else { failures[purpose] = 0; globalFailures = 0 }
        lock.unlock()
        wrenLog("jev: \(purpose) · \(questions.count) q · \(ms) ms\(retried ? " · retried" : "")\(out == nil ? " · failed (\(status))" : "")")
        // The local calibration record (no wording of the questions; inputs cut short; never leaves the Mac).
        var rec: [String: Any] = ["kind": "ask", "purpose": purpose, "model": model, "ms": ms, "status": status,
                                  "retried": retried, "state": JevLog.clip(state)]
        if !images.isEmpty { rec["images"] = images.count }
        if let out { rec["answers"] = JevLog.answers(out) }
        JevLog.record(rec)
        if let pausedNote { wrenLog(pausedNote) }
        return out
    }

    /// One HTTP round trip. Returns the parsed answers (nil on any failure) and the status (0 = no response).
    private static func attempt(_ req: URLRequest, timeout: TimeInterval) -> ([String: Answer]?, Int) {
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
        return (out, status)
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

// MARK: - The checks Wren uses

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
                qs["s\(i)"] = noul("Do the `knowledge_base` sections directly show that `insights[\(i)]` is true about \(WorkProfile.companyOrGeneric)?")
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

// MARK: - Lane shadow (measures a future router; changes nothing)

extension Jev {
    /// Shadow mode: for each turn that goes to Claude, Jev also guesses which lane the request belongs to, and
    /// the guess is written next to the turn's `trace:` line. Nothing acts on it. The aim is real accuracy data
    /// (speech-recognition errors included) before any lane router is built.
    ///
    /// Privacy: this sends the words of the question to TypeSafe, which questions to Claude never did before.
    /// Never sent: anything while a meeting is on, the screen is shared or locked, or text is selected; and only
    /// the spoken words, never context or page text. Off switch: `defaults write io.github.sir-ad.wren
    /// jev.shadowLanes -bool false` (also off when "Use Jev checks" is off).
    static var shadowEligible: Bool {
        isAvailable && (UserDefaults.standard.object(forKey: "jev.shadowLanes") as? Bool ?? true)
    }

    private static let lanes: [String: String] = [
        "mac": "Control the Mac itself right now: open or quit an app, volume, music playback, dark mode, lock the screen, screenshot, Wi-Fi, a window, a timer, a reminder or a note",
        "agenda": "Ask about today's schedule or what is next or what is waiting: today's meetings, free time today, drafts waiting",
        "calendar_mail": "Look something up in Outlook, mail, Teams chats, people or SharePoint: other days' calendar, emails, messages, availability, files",
        "jira": "Look something up in Jira or Confluence: tickets, sprints, epics, specs, pages",
        "kb": "Ask how the user's own product works: features, settings, workflows, modules, capabilities, known gaps",
        "web": "Needs current information from the public internet: news, prices, versions, weather, competitors, a website",
        "meetings": "Ask about a recorded meeting or call: what was decided, said, promised, action items, key points",
        "screen": "Ask about what is on the screen right now, or to click, scroll, type or point at something in an app",
        "chat": "Small talk, thanks, a reaction or an acknowledgement with no request",
        "quick": "A quick calculation, or the current time, date or day",
        "deep": "Needs real thinking or writing: analysis, strategy, comparison, a draft, advice, planning, critique",
    ]

    /// Blocking (call off the main thread). The lane, its probability and the time taken, or nil.
    static func shadowLane(_ heard: String) -> (lane: String, p: Double, ms: Int)? {
        let text = String(heard.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !text.isEmpty else { return nil }
        let t0 = Date()
        let q = choice("A user said `utterance` to a voice assistant on their Mac. Which kind of request is it?", lanes)
        guard let a = ask(state: ["utterance": text], questions: ["lane": q], timeout: 2.5,
                          purpose: "lane shadow", sortedKeys: true),
              let c = a["lane"]?.choice else { return nil }
        return (c, a["lane"]?.probabilities[c] ?? 0, Int(Date().timeIntervalSince(t0) * 1000))
    }
}
