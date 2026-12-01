// Stage — Jarvis's own world: a holographic panel that builds the explanation while Jarvis says it.
//
// Claude ends a structured answer with a ```stage block (JSON, the same spec `jarvis-show` turns into
// Notes / Numbers / Pages / Keynote). Each block can carry a "beat": the index of the spoken sentence
// it belongs to (default: its position). Blocks materialise as their sentence starts, and the block
// being spoken glows. Typed (silent) answers show everything at once.
//
// Look: dark glass, a faint grid, accent hairlines with a soft emitted glow, one scan line when it
// opens, depth by parallax on the pointer. Reduce Motion → fades. Never shown during a call or share.
// "Put that in Numbers" (or the buttons) turns the current scene into a real document.

import AppKit
import Charts
import SwiftUI

// MARK: - Model

struct StageBlock: Identifiable {
    let id = UUID()
    var type: String
    var title: String?
    var text: String?
    var items: [String] = []
    var columns: [String] = []
    var rows: [[String]] = []
    var compare: [(title: String, points: [String])] = []
    var timeline: [(when: String, what: String)] = []
    var chartKind = "bar"
    var labels: [String] = []
    var series: [(name: String, values: [Double])] = []
    var label: String?
    var value: String?
    var note: String?
    var cite: String?
    var beat: Int

    static func parse(_ d: [String: Any], index: Int) -> StageBlock? {
        guard let type = (d["type"] as? String)?.lowercased() else { return nil }
        func str(_ k: String) -> String? { (d[k] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? (d[k] as? NSNumber)?.stringValue }
        var b = StageBlock(type: type, beat: (d["beat"] as? Int) ?? index)
        b.title = str("title"); b.text = str("text"); b.label = str("label"); b.value = str("value")
        b.note = str("note"); b.cite = str("cite")
        b.chartKind = str("kind") ?? "bar"
        if let items = d["items"] as? [Any] {
            for it in items.prefix(12) {
                if let s = it as? String { b.items.append(s) }
                else if let o = it as? [String: Any] {
                    if type == "timeline" { b.timeline.append(((o["when"] as? String) ?? "", (o["what"] as? String) ?? "")) }
                    else { b.items.append((o["text"] as? String) ?? (o["title"] as? String) ?? "") }
                }
            }
        }
        if let cols = d["columns"] as? [Any] {
            for c in cols.prefix(6) {
                if let s = c as? String { b.columns.append(s) }
                else if let o = c as? [String: Any] {
                    b.compare.append(((o["title"] as? String) ?? "", ((o["points"] as? [Any]) ?? []).compactMap { $0 as? String }.prefix(6).map { $0 }))
                }
            }
        }
        b.rows = ((d["rows"] as? [Any]) ?? []).prefix(14).compactMap { r in
            (r as? [Any]).map { $0.prefix(6).map { v in (v as? String) ?? (v as? NSNumber)?.stringValue ?? "" } }
        }
        b.labels = ((d["labels"] as? [Any]) ?? []).prefix(14).map { ($0 as? String) ?? "\($0)" }
        b.series = ((d["series"] as? [Any]) ?? []).prefix(4).compactMap { s in
            guard let o = s as? [String: Any] else { return nil }
            let vals = ((o["values"] as? [Any]) ?? []).map { v -> Double in (v as? NSNumber)?.doubleValue ?? Double("\(v)") ?? 0 }
            return ((o["name"] as? String) ?? "", vals)
        }
        return b
    }
}

final class StageModel: ObservableObject {
    @Published var title = ""
    @Published var subtitle: String?
    @Published var blocks: [StageBlock] = []
    @Published var beat = 0            // highest spoken sentence index so far
    @Published var revealAll = false
    @Published var accent: Color = Color(red: 0.42, green: 0.84, blue: 1.0)
    @Published var savedLine: String?
    @Published var pinned = false
    var rawSpec: [String: Any] = [:]

    var hasScene: Bool { !blocks.isEmpty }

    func visible(_ b: StageBlock) -> Bool { revealAll || b.beat <= beat }
    func current(_ b: StageBlock) -> Bool { !revealAll && b.beat == beat }
}

// MARK: - Controller (window)

final class Stage {
    static let shared = Stage()
    let model = StageModel()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    /// Last scene's spec, for "put that in Numbers".
    private(set) var lastSpec: [String: Any]?
    var isBlocked: () -> Bool = { false }      // calls, shares
    var accent: () -> Color = { Color(red: 0.42, green: 0.84, blue: 1.0) }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "stage.enabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "stage.enabled") }
    }

    /// A ```stage block arrived (main thread). `spoken`: sync the reveal to speech.
    func present(json: String, spoken: Bool) {
        guard Self.enabled,
              let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            jarvisLog("stage: couldn't read the scene"); return
        }
        let blocks = ((obj["blocks"] as? [Any]) ?? []).enumerated().compactMap { i, b in
            (b as? [String: Any]).flatMap { StageBlock.parse($0, index: i) }
        }
        guard !blocks.isEmpty else { return }
        lastSpec = obj
        model.rawSpec = obj
        model.title = (obj["title"] as? String) ?? ""
        model.subtitle = obj["subtitle"] as? String
        model.savedLine = nil
        model.accent = accent()
        model.beat = 0
        model.revealAll = !spoken
        withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { model.blocks = blocks }
        jarvisLog("stage: \(blocks.count) block(s) · \(model.title)")
        if !isBlocked() { show() }
    }

    /// The speaker started sentence `index` of this answer.
    func spoke(sentence index: Int) {
        guard model.hasScene, !model.revealAll, index > model.beat else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { model.beat = index }
    }

    /// The answer finished speaking: everything stays, then the stage steps back unless held.
    func answerFinished() {
        guard model.hasScene else { return }
        withAnimation(.easeOut(duration: 0.4)) { model.revealAll = true }
        scheduleHide(after: 40)
    }

    /// The Stage grows out of the notch: it starts as a sliver at the top centre and unfolds down.
    func show() {
        if panel == nil { build() }
        guard let panel, let s = NSScreen.main ?? NSScreen.screens.first else { return }
        hideWork?.cancel()
        let wasVisible = panel.isVisible
        place()
        let target = panel.frame
        if wasVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = wasVisible ? panel.alphaValue : 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
            return
        }
        let notch = NSRect(x: s.frame.midX - 110, y: s.frame.maxY - 38, width: 220, height: 34)
        panel.setFrame(notch, display: false)
        panel.alphaValue = 0.35
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.46
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
    }

    /// …and folds back into it.
    func hide() {
        hideWork?.cancel()
        guard let panel, panel.isVisible else { return }
        let s = panel.screen ?? NSScreen.main
        let notch = s.map { NSRect(x: $0.frame.midX - 110, y: $0.frame.maxY - 38, width: 220, height: 34) } ?? panel.frame
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = reduce ? 0.18 : 0.32
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            if !reduce { panel.animator().setFrame(notch, display: true) }
            panel.animator().alphaValue = 0
        }) { panel.orderOut(nil) }
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    private func scheduleHide(after s: Double) {
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.model.pinned || (self.panel.map { $0.frame.contains(NSEvent.mouseLocation) } ?? false) {
                self.scheduleHide(after: 10); return
            }
            self.hide()
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    /// The spoken text of the answer that drew the current scene (empty when unknown). Capture it when the
    /// scene arrives, not at export time: "put that in Keynote" is itself a new answer. The ```stage block
    /// ends the answer, so the reply text is complete then, e.g. in widgetParser.onStage:
    ///     let said = self.hud.model.reply; Stage.shared.answerText = { said }
    /// Export hands each block the sentences said for its beat, so a Keynote deck arrives with
    /// presenter notes in Jarvis's own words.
    var answerText: () -> String = { "" }

    /// Sentences the way the speaker counts beats: a sentence ends at . ! ? … before a space, or a line break.
    static func spokenSentences(_ text: String) -> [String] {
        var out: [String] = [], cur = ""
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            if ch == "\n" {
                let t = cur.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) }; cur = ""; continue
            }
            cur.append(ch)
            if ".!?…".contains(ch), i + 1 < chars.count, chars[i + 1].isWhitespace {
                let t = cur.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) }; cur = ""
            }
        }
        let t = cur.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) }
        return out
    }

    /// The spec with "say" filled in: each block gets the sentences from its beat up to the next block's
    /// beat; sentences before the first beat go to the deck ("say" at the top). Blocks that already
    /// carry "say" keep it; with no answer text the spec is returned unchanged.
    static func withSpeech(_ spec: [String: Any], answer: String) -> [String: Any] {
        let sentences = spokenSentences(answer)
        guard !sentences.isEmpty, var blocks = spec["blocks"] as? [Any] else { return spec }
        var out = spec
        let beats: [Int] = blocks.enumerated().map { i, b in ((b as? [String: Any])?["beat"] as? Int) ?? i }
        let distinct = Array(Set(beats)).sorted()
        func said(_ from: Int, _ to: Int) -> String {
            let lo = max(0, from), hi = min(sentences.count, to)
            return lo < hi ? sentences[lo..<hi].joined(separator: " ") : ""
        }
        if out["say"] == nil, let first = distinct.first, first > 0 {
            let intro = said(0, first)
            if !intro.isEmpty { out["say"] = intro }
        }
        for (i, b) in blocks.enumerated() {
            guard var d = b as? [String: Any], d["say"] == nil else { continue }
            let beat = beats[i]
            let next = distinct.first(where: { $0 > beat }) ?? sentences.count
            let text = said(beat, next)
            if !text.isEmpty { d["say"] = text; blocks[i] = d }
        }
        out["blocks"] = blocks
        return out
    }

    /// "Put that in Numbers": hand the scene to jarvis-show. Returns the spoken line.
    func export(to app: String) -> String {
        guard let scene = lastSpec else { return "There's nothing on the stage to save yet." }
        let spec = Self.withSpeech(scene, answer: answerText())
        guard let data = try? JSONSerialization.data(withJSONObject: spec) else {
            return "There's nothing on the stage to save yet."
        }
        let tool = NSString(string: "~/.local/bin/jarvis-show").expandingTildeInPath
        guard FileManager.default.isExecutableFile(atPath: tool) else { return "The document tool isn't installed." }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-stage-\(UUID().uuidString).json")
        try? data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let r = runProcess(tool, [app, "--spec", "@" + tmp.path], timeout: 90)
        let line = r.out.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first ?? ""
        DispatchQueue.main.async { self.model.savedLine = line.isEmpty ? nil : line }
        return r.code == 0 ? (line.isEmpty ? "Done." : line) : (line.isEmpty ? "That didn't work." : line)
    }

    private func build() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 860, height: 560),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.sharingType = .none                      // never in screenshots or shares
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        let view = StageView(model: model,
                             onClose: { [weak self] in self?.model.pinned = false; self?.hide() },
                             onPin: { [weak self] in self?.model.pinned.toggle() },
                             onExport: { [weak self] app in
                                 DispatchQueue.global(qos: .userInitiated).async { _ = self?.export(to: app) }
                             })
        p.contentView = NSHostingView(rootView: view)
        panel = p
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak p] _ in
            guard let p, p.isVisible, p.alphaValue > 0.9, p.frame.width > 300 else { return }
            UserDefaults.standard.set(NSStringFromRect(p.frame), forKey: "stage.frame")
        }
    }

    private func place() {
        guard let panel, let s = NSScreen.main ?? NSScreen.screens.first else { return }
        // Where you last dragged it (UX audit: a big panel over your work should go where you want it).
        if let saved = UserDefaults.standard.string(forKey: "stage.frame").map(NSRectFromString), saved.width > 300,
           NSScreen.screens.contains(where: { $0.visibleFrame.intersects(saved) }) {
            panel.setFrame(saved, display: true); return
        }
        let w: CGFloat = min(900, s.visibleFrame.width - 80)
        let h: CGFloat = min(600, s.visibleFrame.height - 120)
        panel.setFrame(NSRect(x: s.visibleFrame.midX - w / 2, y: s.visibleFrame.maxY - h - 36, width: w, height: h), display: true)
    }
}

// MARK: - Views

struct StageView: View {
    @ObservedObject var model: StageModel
    var onClose: () -> Void
    var onPin: () -> Void
    var onExport: (String) -> Void
    @State private var drawn = false
    @State private var sweep: CGFloat = -0.1
    @State private var hover = CGSize.zero
    private let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    static var rendering = false   // --render-ui snapshots

    var body: some View {
        ZStack {
            HoloBackdrop(accent: model.accent)
            VStack(alignment: .leading, spacing: 14) {
                header
                // Two balanced columns (a scene is 2–6 blocks; nothing to scroll).
                HStack(alignment: .top, spacing: 14) {
                    ForEach(0..<2, id: \.self) { col in
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(model.blocks.enumerated()).filter { $0.offset % 2 == col }, id: \.element.id) { _, b in
                                if model.visible(b) {
                                    HoloCard(accent: model.accent, current: model.current(b)) {
                                        StageBlockView(block: b, accent: model.accent, live: model.current(b))
                                    }
                                    .transition(reduce ? .opacity : .asymmetric(
                                        insertion: .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(y: 14)),
                                        removal: .opacity))
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                footer
            }
            .padding(22)
            // The authored moment: one scan line sweeps down as the stage powers on.
            if !reduce {
                GeometryReader { g in
                    LinearGradient(colors: [.clear, model.accent.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 60)
                        .offset(y: sweep * g.size.height)
                        .blendMode(.plusLighter)
                        .allowsHitTesting(false)
                }
            }
        }
        .rotation3DEffect(.degrees(reduce ? 0 : Double(hover.width) * 2.2), axis: (x: 0, y: 1, z: 0))
        .rotation3DEffect(.degrees(reduce ? 0 : Double(-hover.height) * 1.6), axis: (x: 1, y: 0, z: 0))
        .onContinuousHover { phase in
            guard !reduce else { return }
            if case .active(let p) = phase {
                withAnimation(.easeOut(duration: 0.25)) { hover = CGSize(width: (p.x - 430) / 430, height: (p.y - 280) / 280) }
            } else { withAnimation(.easeOut(duration: 0.4)) { hover = .zero } }
        }
        .opacity(drawn || StageView.rendering ? 1 : 0)
        .onAppear {
            withAnimation(.easeOut(duration: 0.35)) { drawn = true }
            if !reduce { sweep = -0.1; withAnimation(.easeInOut(duration: 1.1)) { sweep = 1.05 } }
        }
        .onChange(of: model.title) { _ in
            if !reduce { sweep = -0.1; withAnimation(.easeInOut(duration: 1.1)) { sweep = 1.05 } }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("JARVIS").font(.system(size: 10.5, weight: .bold)).tracking(3.2).foregroundColor(model.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).font(.system(size: 20, weight: .semibold)).foregroundColor(.white.opacity(0.95)).lineLimit(2)
                if let s = model.subtitle, !s.isEmpty {
                    Text(s).font(.system(size: 12.5, weight: .medium)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                }
            }
            Spacer()
            StageButton(symbol: model.pinned ? "pin.fill" : "pin", help: "Keep it up", action: onPin)
            StageButton(symbol: "xmark", help: "Close", action: onClose)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Rectangle().fill(model.accent.opacity(0.22)).frame(width: 18, height: 1)
            if let s = model.savedLine {
                Text(s).font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.6)).lineLimit(1)
            } else {
                Text("Say \u{201C}put that in Numbers\u{201D} to keep it").font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
            }
            Spacer()
            ForEach([("Notes", "notes", "note.text"), ("Numbers", "numbers", "tablecells"),
                     ("Pages", "pages", "doc.richtext"), ("Keynote", "keynote", "play.rectangle")], id: \.1) { item in
                Button { onExport(item.1) } label: {
                    Label(item.0, systemImage: item.2).font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                        .overlay(Capsule().stroke(model.accent.opacity(0.25), lineWidth: 0.5))
                        .foregroundColor(.white.opacity(0.8))
                }.buttonStyle(.plain)
            }
        }
    }
}

struct HoloBackdrop: View {
    var accent: Color
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.black.opacity(0.86))
            // Faint grid: the room the hologram stands in.
            Canvas { ctx, size in
                let step: CGFloat = 28
                var p = Path()
                var x: CGFloat = 0
                while x < size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)); x += step }
                var y: CGFloat = 0
                while y < size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += step }
                ctx.stroke(p, with: .color(accent.opacity(0.045)), lineWidth: 0.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            RadialGradient(colors: [accent.opacity(0.16), .clear], center: .top, startRadius: 10, endRadius: 520)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(LinearGradient(colors: [accent.opacity(0.55), accent.opacity(0.08), accent.opacity(0.3)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        }
        .shadow(color: accent.opacity(0.18), radius: 30)
    }
}

struct HoloCard<Content: View>: View {
    var accent: Color
    var current: Bool
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(current ? 0.075 : 0.045)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(accent.opacity(current ? 0.75 : 0.18), lineWidth: current ? 1.2 : 0.6))
            .shadow(color: accent.opacity(current ? 0.35 : 0), radius: current ? 16 : 0)
            .animation(.easeOut(duration: 0.3), value: current)
    }
}

struct StageButton: View {
    var symbol: String
    var help: String
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(hover ? 0.16 : 0.08)))
                .foregroundColor(.white.opacity(0.8))
        }.buttonStyle(.plain).help(help).onHover { hover = $0 }
        .accessibilityLabel(help)
    }
}

struct StageBlockView: View {
    var block: StageBlock
    var accent: Color
    var live: Bool

    private func heading(_ s: String?) -> some View {
        Group {
            if let s, !s.isEmpty {
                HStack(spacing: 7) {
                    Rectangle().fill(accent).frame(width: 10, height: 1.5)
                    Text(s).font(.system(size: 12.5, weight: .semibold)).foregroundColor(accent.opacity(0.95))
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            heading(block.title)
            switch block.type {
            case "stat":
                VStack(alignment: .leading, spacing: 3) {
                    Text(block.value ?? "").font(.system(size: 40, weight: .light, design: .rounded)).monospacedDigit()
                        .foregroundColor(.white).shadow(color: accent.opacity(0.6), radius: live ? 10 : 4)
                    Text(block.label ?? "").font(.system(size: 13, weight: .medium)).foregroundColor(.white.opacity(0.7))
                    if let n = block.note { Text(n).font(.system(size: 11.5)).foregroundColor(.white.opacity(0.45)) }
                }
            case "list", "steps", "checklist":
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(block.items.enumerated()), id: \.offset) { i, it in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            if block.type == "steps" {
                                Text("\(i + 1)").font(.system(size: 11, weight: .bold, design: .rounded))
                                    .frame(width: 20, height: 20).background(Circle().stroke(accent.opacity(0.7), lineWidth: 1))
                                    .foregroundColor(accent)
                            } else {
                                Circle().fill(accent.opacity(0.8)).frame(width: 5, height: 5).offset(y: -2)
                            }
                            Text(it).font(.system(size: 13.5)).foregroundColor(.white.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            case "table":
                StageTable(columns: block.columns, rows: block.rows, accent: accent)
            case "chart":
                StageChart(block: block, accent: accent)
            case "compare":
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(block.compare.enumerated()), id: \.offset) { _, col in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(col.title).font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
                            Rectangle().fill(accent.opacity(0.3)).frame(height: 0.6)
                            ForEach(Array(col.points.enumerated()), id: \.offset) { _, p in
                                Text("· " + p).font(.system(size: 12.5)).foregroundColor(.white.opacity(0.78))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            case "timeline":
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(block.timeline.enumerated()), id: \.offset) { i, t in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(spacing: 0) {
                                Circle().stroke(accent, lineWidth: 1.2).frame(width: 9, height: 9)
                                if i < block.timeline.count - 1 { Rectangle().fill(accent.opacity(0.3)).frame(width: 1, height: 26) }
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.when).font(.system(size: 11, weight: .semibold)).foregroundColor(accent.opacity(0.9))
                                Text(t.what).font(.system(size: 13)).foregroundColor(.white.opacity(0.85))
                            }
                        }
                    }
                }
            case "quote":
                VStack(alignment: .leading, spacing: 4) {
                    Text(block.text ?? "").font(.custom("New York", size: 16).italic()).foregroundColor(.white.opacity(0.9))
                    if let c = block.cite { Text("— " + c).font(.system(size: 11.5)).foregroundColor(.white.opacity(0.5)) }
                }
            default:
                Text(block.text ?? block.items.joined(separator: "\n")).font(.system(size: 14.5))
                    .foregroundColor(.white.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct StageTable: View {
    var columns: [String]
    var rows: [[String]]
    var accent: Color
    var body: some View {
        VStack(spacing: 0) {
            if !columns.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, c in
                        Text(c).font(.system(size: 11, weight: .semibold)).foregroundColor(accent.opacity(0.9))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.bottom, 6)
                Rectangle().fill(accent.opacity(0.25)).frame(height: 0.6)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                HStack(spacing: 8) {
                    ForEach(Array(r.enumerated()), id: \.offset) { _, v in
                        Text(v).font(.system(size: 12.5)).monospacedDigit().foregroundColor(.white.opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .leading).lineLimit(2)
                    }
                }
                .padding(.vertical, 5)
                .background(i % 2 == 1 ? Color.white.opacity(0.03) : .clear)
            }
        }
    }
}

struct StageChart: View {
    var block: StageBlock
    var accent: Color
    @State private var grown = false

    private struct Point: Identifiable { let id = UUID(); let label: String; let series: String; let value: Double; let order: Int }
    private var points: [Point] {
        block.series.flatMap { s in
            s.values.enumerated().compactMap { i, v in i < block.labels.count ? Point(label: block.labels[i], series: s.name, value: v, order: i) : nil }
        }
    }

    var body: some View {
        Chart(points) { p in
            if block.chartKind == "line" {
                LineMark(x: .value("", p.label), y: .value("", grown ? p.value : 0))
                    .foregroundStyle(by: .value("Series", p.series)).interpolationMethod(.catmullRom)
                PointMark(x: .value("", p.label), y: .value("", grown ? p.value : 0)).foregroundStyle(by: .value("Series", p.series))
            } else {
                BarMark(x: .value("", p.label), y: .value("", grown ? p.value : 0))
                    .foregroundStyle(by: .value("Series", p.series))
                    .position(by: .value("Series", p.series))
                    .cornerRadius(3)
                    .annotation(position: .top) {
                        if grown, block.series.count == 1 {
                            Text(p.value.formatted(.number.precision(.fractionLength(0...1))))
                                .font(.system(size: 9.5, weight: .semibold)).foregroundColor(.white.opacity(0.7))
                        }
                    }
            }
        }
        .chartForegroundStyleScale(range: [accent, accent.opacity(0.55), Color(red: 1, green: 0.74, blue: 0.3), Color(red: 0.45, green: 0.9, blue: 0.62)])
        .chartLegend(block.series.count > 1 ? .visible : .hidden)
        // Labels truncate rather than running into each other in a narrow column.
        .chartXAxis { AxisMarks { _ in AxisValueLabel(collisionResolution: .truncate).font(.system(size: 10.5)).foregroundStyle(Color.white.opacity(0.65)) } }
        .chartYAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(accent.opacity(0.12)); AxisValueLabel().foregroundStyle(Color.white.opacity(0.55)) } }
        .frame(height: 170)
        .onAppear {
            if Motion.reduce || StageView.rendering { grown = true }
            else { withAnimation(.spring(response: 0.9, dampingFraction: 0.8).delay(0.1)) { grown = true } }
        }
    }
}
