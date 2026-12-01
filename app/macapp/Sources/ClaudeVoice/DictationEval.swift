// `ClaudeVoice --dictation-eval <manifest.tsv>`: term-accuracy and latency eval for the dictation recognisers.
//
// Manifest, tab separated, one clip per line: `wav path (relative to the manifest) · terms (comma list, may be empty) ·
// kind (term | control | real) · voice · reference sentence`. Each clip is recognised four ways, the way a phrase is during
// dictation (one `hear` call, then the dictionary pass):
//   parakeet  Parakeet + dictionary (what v7 S4 shipped)
//   boost     Parakeet + CTC vocabulary boost + dictionary
//   hybrid    boost, then a Whisper second opinion on shaky phrases (DictationHybrid)
//   whisper   warm whisper.cpp with the vocabulary prompt + dictionary (the v5 path)
// Reports term accuracy (whole word, exact spelling), false terms on control clips (a term in the text that wasn't said),
// word error rate against the reference, and p50 / p95 of the per-phrase time (what key-up waits for on the last phrase).
// Flags: -eval.configs parakeet,boost,hybrid,whisper · -eval.out <tsv> · -eval.limit N · -eval.verbose 1.

import Foundation

enum DictationEval {
    struct Clip { var path: String; var terms: [String]; var kind: String; var voice: String; var ref: String }
    struct Row { var text = ""; var ms = 0; var shaky = 0; var applied: [String] = []; var second = false; var whisperMs = 0 }

    static func readWav(_ path: String) -> [Int16]? {
        guard let d = FileManager.default.contents(atPath: path), d.count > 44 else { return nil }
        var i = 12
        while i + 8 <= d.count {
            let id = String(decoding: d[i..<(i + 4)], as: UTF8.self)
            let size = Int(d[i + 4]) | Int(d[i + 5]) << 8 | Int(d[i + 6]) << 16 | Int(d[i + 7]) << 24
            if id == "data" {
                let end = min(d.count, i + 8 + size)
                return d[(i + 8)..<end].withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            }
            i += 8 + size + (size & 1)
        }
        return nil
    }

    static func norm(_ s: String) -> [String] {
        s.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }.reduce(into: "") { $0.append($1) }
            .split(separator: " ").map(String.init)
    }

    static func wer(_ hyp: String, _ ref: String) -> (errs: Int, n: Int) {
        let h = norm(hyp), r = norm(ref)
        guard !r.isEmpty else { return (h.count, 0) }
        var prev = Array(0...h.count)
        for i in 1...r.count {
            var cur = [i] + Array(repeating: 0, count: h.count)
            if !h.isEmpty { for j in 1...h.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (r[i - 1] == h[j - 1] ? 0 : 1)) } }
            prev = cur
        }
        return (prev[h.count], r.count)
    }

    static func pct(_ xs: [Int], _ p: Double) -> Int {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted(); return s[min(s.count - 1, Int(Double(s.count) * p))]
    }

    static func hasTerm(_ text: String, _ term: String) -> Bool {
        // whole word(s), exact spelling
        let padded = " " + String(text.map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }).split(separator: " ").joined(separator: " ") + " "
        return padded.contains(" " + term + " ")
    }

    static func run(manifest: String) -> Never {
        let args = CommandLine.arguments
        func opt(_ k: String) -> String? { args.firstIndex(of: k).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let configs = (opt("-eval.configs") ?? "parakeet,boost,hybrid,whisper").split(separator: ",").map(String.init)
        let verbose = opt("-eval.verbose") == "1"
        let base = (manifest as NSString).deletingLastPathComponent
        var clips: [Clip] = []
        for l in ((try? String(contentsOfFile: manifest, encoding: .utf8)) ?? "").split(separator: "\n") {
            let f = l.components(separatedBy: "\t")
            guard f.count >= 5 else { continue }
            let p = f[0].hasPrefix("/") ? f[0] : base + "/" + f[0]
            clips.append(Clip(path: p, terms: f[1].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                              kind: f[2], voice: f[3], ref: f[4]))
        }
        if let n = opt("-eval.limit").flatMap({ Int($0) }) { clips = Array(clips.prefix(n)) }
        print("eval: \(clips.count) clips, configs \(configs.joined(separator: ","))")

        let needParakeet = configs.contains { $0 != "whisper" }
        if needParakeet {
            ParakeetEngine.shared.warmUp(); DictationBoost.shared.warmUp()
            let w0 = Date()
            while !(ParakeetEngine.shared.ready && (!configs.contains(where: { $0 == "boost" || $0 == "hybrid" }) || DictationBoost.shared.ready)), Date().timeIntervalSince(w0) < 600 {
                Thread.sleep(forTimeInterval: 0.25)
            }
            print(String(format: "ready after %.1f s (parakeet %@, booster %@)", Date().timeIntervalSince(w0), ParakeetEngine.shared.ready ? "yes" : "NO", DictationBoost.shared.ready ? "yes" : "no"))
        }
        if configs.contains(where: { $0 == "whisper" || $0 == "hybrid" }) { _ = WhisperServer.shared.ensureRunning(wait: 30) }
        let dict = DictationDictionary.shared
        let prompt = Vocabulary.whisperPrompt() + ". "
        func finish(_ t: String) -> String { dict.apply(t, terms: dict.terms) }

        var rows: [String: [Row]] = [:]
        // warm every path once so the first clip isn't charged for compilation
        if let w = readWav(clips[0].path) {
            UserDefaults.standard.set(true, forKey: "dictation.boost")
            _ = ParakeetEngine.shared.transcribe(w); _ = ParakeetEngine.shared.transcribe(w)
            if configs.contains(where: { $0 == "whisper" || $0 == "hybrid" }) { _ = WhisperServer.shared.transcribe(samples: w, prompt: prompt, english: true) }
        }
        for c in clips {
            guard let wav = readWav(c.path) else { print("skip \(c.path)"); continue }
            for cfg in configs {
                var r = Row()
                switch cfg {
                case "whisper":
                    let t0 = Date()
                    r.text = finish(WhisperServer.shared.transcribe(samples: wav, prompt: prompt, english: true) ?? "")
                    r.ms = Int(Date().timeIntervalSince(t0) * 1000)
                case "parakeet", "boost", "hybrid":
                    UserDefaults.standard.set(cfg != "parakeet", forKey: "dictation.boost")
                    let t0 = Date()
                    guard let h = ParakeetEngine.shared.transcribe(wav) else { break }
                    r.ms = Int(Date().timeIntervalSince(t0) * 1000)
                    r.text = finish(h.text); r.shaky = h.shaky.count; r.applied = h.applied
                    if cfg == "hybrid", DictationHybrid.wantsSecondOpinion(h) {
                        r.second = true
                        let w0 = Date()
                        if let w = WhisperServer.shared.transcribe(samples: wav, prompt: prompt, english: true) {
                            r.whisperMs = Int(Date().timeIntervalSince(w0) * 1000)
                            if let better = DictationHybrid.prefer(parakeet: h.text, whisper: w, shaky: h.shaky) { r.text = finish(better) }
                        }
                    }
                default: break
                }
                rows[cfg, default: []].append(r)
                if verbose { print("  [\(cfg)] \(c.voice) \"\(r.text)\"  \(r.ms) ms\(r.applied.isEmpty ? "" : " +" + r.applied.joined(separator: ","))") }
            }
        }
        UserDefaults.standard.removeObject(forKey: "dictation.boost")

        // Report
        let termClips = clips.indices.filter { clips[$0].kind == "term" }
        let controlClips = clips.indices.filter { clips[$0].kind == "control" }
        let allTerms = Array(Set(termClips.flatMap { clips[$0].terms })).sorted()
        print("\n=== term accuracy (\(termClips.reduce(0) { $0 + clips[$1].terms.count }) term mentions in \(termClips.count) clips) ===")
        print("config      hit%   misses   false terms on \(controlClips.count) controls   WER terms  WER ctrl   p50 ms  p95 ms  max   second opinions")
        for cfg in configs {
            guard let rs = rows[cfg], rs.count == clips.count else { continue }
            var hit = 0, tot = 0, wrongTerms = 0
            var e1 = 0, n1 = 0, e2 = 0, n2 = 0
            for i in termClips {
                for t in clips[i].terms { tot += 1; if hasTerm(rs[i].text, t) { hit += 1 } }
                let w = wer(rs[i].text, clips[i].ref); e1 += w.errs; n1 += w.n
            }
            for i in controlClips {
                let spoken = Set(norm(clips[i].ref))
                for t in dict.termsIn(rs[i].text) where !spoken.contains(t) { wrongTerms += 1; if verbose { print("  FALSE TERM [\(cfg)] \(t) in \"\(rs[i].text)\"") } }
                let w = wer(rs[i].text, clips[i].ref); e2 += w.errs; n2 += w.n
            }
            let ms = rs.map(\.ms)
            let sec = rs.filter(\.second).count
            print(String(format: "%-10@  %5.1f  %4d     %4d                          %5.1f%%    %5.1f%%    %5d   %5d  %5d   %@",
                         cfg as NSString, tot == 0 ? 0 : Double(hit) * 100 / Double(tot), tot - hit, wrongTerms,
                         n1 == 0 ? 0 : Double(e1) * 100 / Double(n1), n2 == 0 ? 0 : Double(e2) * 100 / Double(n2),
                         pct(ms, 0.5), pct(ms, 0.95), ms.max() ?? 0, cfg == "hybrid" ? "\(sec)/\(rs.count) clips (+\(pct(rs.filter(\.second).map(\.whisperMs), 0.5)) ms median, in the background)" : "-"))
        }
        print("\n=== per term (hits/mentions) ===")
        print("term".padding(toLength: 14, withPad: " ", startingAt: 0) + configs.map { $0.padding(toLength: 9, withPad: " ", startingAt: 0) }.joined())
        for t in allTerms {
            var line = t.padding(toLength: 14, withPad: " ", startingAt: 0)
            for cfg in configs {
                guard let rs = rows[cfg], rs.count == clips.count else { line += "-        "; continue }
                let idx = termClips.filter { clips[$0].terms.contains(t) }
                line += "\(idx.filter { hasTerm(rs[$0].text, t) }.count)/\(idx.count)".padding(toLength: 9, withPad: " ", startingAt: 0)
            }
            print(line)
        }
        // "real" clips: no reference, show where the configs differ
        let real = clips.indices.filter { clips[$0].kind == "real" }
        if !real.isEmpty {
            print("\n=== real clips: where the configs differ ===")
            for i in real {
                let texts = configs.compactMap { cfg in rows[cfg].map { (cfg, $0[i].text) } }
                if Set(texts.map(\.1)).count > 1 { print((clips[i].path as NSString).lastPathComponent); for (c, t) in texts { print("  \(c.padding(toLength: 9, withPad: " ", startingAt: 0)) \(t)") } }
            }
        }
        if let out = opt("-eval.out") {
            var s = "clip\tvoice\tkind\tref\t" + configs.map { "\($0)_text\t\($0)_ms" }.joined(separator: "\t") + "\n"
            for (i, c) in clips.enumerated() {
                s += "\((c.path as NSString).lastPathComponent)\t\(c.voice)\t\(c.kind)\t\(c.ref)\t" + configs.map { cfg in rows[cfg].map { "\($0[i].text)\t\($0[i].ms)" } ?? "\t" }.joined(separator: "\t") + "\n"
            }
            try? s.write(toFile: out, atomically: true, encoding: .utf8)
        }
        exit(0)
    }
}
