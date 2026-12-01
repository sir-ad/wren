// Command Center — Jarvis's own room (⌥⌘K, menu, or "Jarvis, open your room").
//
//   left    today's conversation (voice and typed), newest first; click a line to ask it again
//   centre  the Stage, docked (the last scene), or the reactor at rest; type to Jarvis underneath
//   right   live context: now / next meetings, timers, cards, what's waiting, radar headlines
//   bottom  the ears: live level, whether it knows it's you, echo cancellation, attention mode
//
// Same HUD language as the notch: pure black, one daylight accent, hairlines that emit light.
// Never captured in screenshots or shares (sharingType = none).

import AppKit
import SwiftUI

/// What the ears are doing, for the Command Center's status strip (main thread).
final class VoiceStatus: ObservableObject {
    static let shared = VoiceStatus()
    @Published var lastMatch: Double?          // last voice-match score (−1…1)
    @Published var lastVerdict = ""
    @Published var lastHeardAt: Date?
    @Published var attending = false
    @Published var echoCancelling = false
    @Published var headphones = false
    @Published var hasVoiceprint = false
    @Published var listening = false

    func refresh(listening: Bool) {
        self.listening = listening
        echoCancelling = AudioCore.shared.echoCancelling
        headphones = AudioCore.outputIsPrivate()
        hasVoiceprint = Listener.hasVoiceprint
    }
}

struct CCExchange: Identifiable { let id = UUID(); let time: String; let how: String; let q: String; let a: String }
struct CCMeeting: Identifiable { let id = UUID(); let title: String; let start: Date; let end: Date }
struct CCRadar: Identifiable { let id = UUID(); let lane: String; let title: String }

final class CommandCenterModel: ObservableObject {
    @Published var exchanges: [CCExchange] = []
    @Published var meetings: [CCMeeting] = []
    @Published var radar: [CCRadar] = []
    @Published var drafts = 0
    @Published var now = Date()
    @Published var draft = ""

    func reload() {
        now = Date()
        // Today's conversation from the daily memory log ("- 23:06 [claude] Q: … → A: …").
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let path = NSString(string: "~/.jarvis/memory/\(f.string(from: Date())).md").expandingTildeInPath
        let txt = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let re = try? NSRegularExpression(pattern: #"^- (\d{1,2}:\d{2}) \[([^\]]+)\] Q: (.*?) → A: (.*)$"#)
        exchanges = txt.split(separator: "\n").compactMap { line -> CCExchange? in
            let l = String(line)
            guard let m = re?.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)), m.numberOfRanges == 5 else { return nil }
            func g(_ i: Int) -> String { Range(m.range(at: i), in: l).map { String(l[$0]) } ?? "" }
            return CCExchange(time: g(1), how: g(2), q: g(3), a: g(4))
        }.reversed()
        // Agenda (pre-flight cache).
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = FileManager.default.contents(atPath: NSString(string: "~/.jarvis/preflight/agenda.json").expandingTildeInPath),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            meetings = ((j["meetings"] as? [[String: Any]]) ?? []).compactMap { m in
                guard let t = m["title"] as? String, let s = (m["start"] as? String).flatMap(iso.date), let e = (m["end"] as? String).flatMap(iso.date) else { return nil }
                return CCMeeting(title: t, start: s, end: e)
            }.filter { $0.end > Date() && Calendar.current.isDateInToday($0.start) }.sorted { $0.start < $1.start }
        }
        if let d = FileManager.default.contents(atPath: NSString(string: "~/.jarvis/state/radar.json").expandingTildeInPath),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            radar = ((j["items"] as? [[String: Any]]) ?? []).prefix(6).compactMap { i in
                (i["title"] as? String).map { CCRadar(lane: (i["lane"] as? String) ?? "", title: $0) }
            }
        }
        drafts = Nudges.pendingDrafts()
    }
}

final class CommandCenter {
    static let shared = CommandCenter()
    let model = CommandCenterModel()
    private var window: NSWindow?
    private var timer: Timer?
    var ask: (String) -> Void = { _ in }
    var hud: NotchModel?

    var isVisible: Bool { window?.isVisible ?? false }

    func toggle() { isVisible ? close() : open() }

    func open() {
        model.reload()
        if window == nil { build() }
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.model.reload() }
    }

    func close() {
        timer?.invalidate(); timer = nil
        window?.orderOut(nil)
    }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.backgroundColor = .black
        w.appearance = NSAppearance(named: .darkAqua)
        w.sharingType = .none
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 980, height: 620)
        w.collectionBehavior = [.fullScreenPrimary]
        let accent = hud?.dayPhase.accent ?? Color(red: 0.42, green: 0.84, blue: 1.0)
        w.contentView = NSHostingView(rootView: CommandCenterView(model: model, stage: Stage.shared.model, voice: VoiceStatus.shared,
                                                                  accent: accent, ask: { [weak self] q in self?.ask(q) }))
        w.center()
        w.setFrameAutosaveName("JarvisCommandCenter")
        window = w
    }
}

struct CommandCenterView: View {
    @ObservedObject var model: CommandCenterModel
    @ObservedObject var stage: StageModel
    @ObservedObject var voice: VoiceStatus
    var accent: Color
    var ask: (String) -> Void
    @FocusState private var typing: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RadialGradient(colors: [accent.opacity(0.10), .clear], center: .top, startRadius: 0, endRadius: 700).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                HStack(alignment: .top, spacing: 16) {
                    conversation.frame(width: 300)
                    centre.frame(maxWidth: .infinity)
                    contextRail.frame(width: 290)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
                ears
            }
        }
        .preferredColorScheme(.dark)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Text("JARVIS").font(.system(size: 11, weight: .bold)).tracking(3.4).foregroundColor(accent)
            Rectangle().fill(accent.opacity(0.3)).frame(width: 22, height: 1)
            Text("Command Center").font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.7))
            Spacer()
            Text(model.now, style: .time).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundColor(.white.opacity(0.6))
        }
        .padding(.leading, 84).padding(.trailing, 20).frame(height: 44)
    }

    private func panel<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Rectangle().fill(accent).frame(width: 10, height: 1.5)
                Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundColor(accent.opacity(0.9))
            }
            c()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(accent.opacity(0.16), lineWidth: 0.6))
    }

    private var conversation: some View {
        panel("Today") {
            if model.exchanges.isEmpty {
                Text("Nothing yet. Say \u{201C}Hey Jarvis\u{201D}.").font(.system(size: 12.5)).foregroundColor(.white.opacity(0.55))
            }
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.exchanges) { e in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(e.time).font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundColor(.white.opacity(0.55))
                                Text(e.how).font(.system(size: 9.5, weight: .bold)).foregroundColor(accent.opacity(0.7))
                            }
                            Text(e.q).font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white.opacity(0.9)).lineLimit(3)
                            Text(e.a).font(.system(size: 12)).foregroundColor(.white.opacity(0.62)).lineLimit(4)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.draft = e.q; typing = true }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Puts this question back in the box to ask again")
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var centre: some View {
        VStack(spacing: 12) {
            ZStack {
                if stage.hasScene {
                    StageView(model: stage, onClose: { stage.blocks = [] }, onPin: { stage.pinned.toggle() },
                              onExport: { app in DispatchQueue.global(qos: .userInitiated).async { _ = Stage.shared.export(to: app) } })
                } else {
                    VStack(spacing: 18) {
                        Reactor(mode: voice.attending ? .listening : .idle, color: accent, size: 150)
                        Text(voice.attending ? "Listening for you" : "Ask anything, or say \u{201C}Hey Jarvis\u{201D}")
                            .font(.system(size: 14, weight: .medium)).foregroundColor(.white.opacity(0.55))
                        Text("Explanations with shape build here as Jarvis talks.")
                            .font(.system(size: 12)).foregroundColor(.white.opacity(0.5))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(HoloBackdrop(accent: accent))
                }
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 10) {
                Image(systemName: "sparkle").foregroundColor(accent)
                TextField("Type to Jarvis (answers silently on screen)", text: $model.draft)
                    .textFieldStyle(.plain).font(.system(size: 14)).focused($typing)
                    .onSubmit { let q = model.draft.trimmingCharacters(in: .whitespaces); guard !q.isEmpty else { return }; model.draft = ""; ask(q) }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(accent.opacity(typing ? 0.5 : 0.15), lineWidth: 0.8))
        }
    }

    private var contextRail: some View {
        VStack(spacing: 12) {
            panel("Now and next") {
                if model.meetings.isEmpty {
                    Text("No more meetings today.").font(.system(size: 12.5)).foregroundColor(.white.opacity(0.55))
                }
                ForEach(model.meetings.prefix(5)) { m in
                    let live = m.start <= model.now && m.end > model.now
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(m.start, style: .time).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .foregroundColor(live ? Color(red: 0.15, green: 0.8, blue: 0.25) : accent.opacity(0.85)).frame(width: 46, alignment: .leading)
                        Text(m.title).font(.system(size: 12.5, weight: live ? .semibold : .regular)).foregroundColor(.white.opacity(0.85)).lineLimit(2)
                    }
                }
            }
            panel("Waiting on you") {
                HStack(spacing: 6) {
                    Text("\(model.drafts)").font(.system(size: 22, weight: .light, design: .rounded)).foregroundColor(.white)
                    Text(model.drafts == 1 ? "draft to approve" : "drafts to approve").font(.system(size: 12)).foregroundColor(.white.opacity(0.55))
                }
            }
            panel("Radar") {
                if model.radar.isEmpty { Text("Quiet.").font(.system(size: 12.5)).foregroundColor(.white.opacity(0.55)) }
                ForEach(model.radar) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.title).font(.system(size: 12)).foregroundColor(.white.opacity(0.85)).lineLimit(2)
                        Text(r.lane.prefix(1).uppercased() + r.lane.dropFirst()).font(.system(size: 10.5, weight: .medium)).foregroundColor(accent.opacity(0.8))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var ears: some View {
        HStack(spacing: 18) {
            CCMeterBars(accent: accent).frame(width: 120, height: 22)
            chip(voice.listening ? (voice.attending ? "Listening for you" : "Waiting for \u{201C}Hey Jarvis\u{201D}") : "Ears off",
                 on: voice.listening, symbol: "ear")
            chip(voice.hasVoiceprint ? (voice.lastMatch.map { String(format: "Knows your voice · last %.2f", $0) } ?? "Knows your voice") : "Voice not trained",
                 on: voice.hasVoiceprint, symbol: "person.wave.2")
            chip(voice.headphones ? "Headphones" : (voice.echoCancelling ? "Echo cancelling" : "No echo cancelling"),
                 on: voice.headphones || voice.echoCancelling, symbol: "waveform.badge.minus")
            Spacer()
            spend
            Text("⌥⌘K").font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.45)).help("Show or hide the Command Center")
        }
        .padding(.horizontal, 20).frame(height: 46)
        .background(Color.white.opacity(0.03))
        .overlay(Rectangle().fill(accent.opacity(0.18)).frame(height: 0.6), alignment: .top)
    }

    /// Today's model spend: Claude turns vs requests answered without Claude (Jev, shortcuts, instant).
    private var spend: some View {
        let t = Spend.today
        let answers = t.claudeTurns + t.skipped
        let summary = answers == 0 ? "No answers yet today"
            : "\(answers) \(answers == 1 ? "answer" : "answers") today · \(t.skipped) without Claude · " + String(format: "$%.2f", t.claude + t.jev)
        return Text(summary)
            .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundColor(.white.opacity(0.55))
            .help(String(format: "Claude: %d turns, $%.3f\nJev: %d calls, $%.4f\nAnswered without Claude: %d",
                         t.claudeTurns, t.claude, t.jevCalls, t.jev, t.skipped))
            .id(model.now)
    }

    private func chip(_ text: String, on: Bool, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(text).font(.system(size: 11.5, weight: .medium))
        }
        .foregroundColor(on ? accent : .white.opacity(0.55))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill((on ? accent : .white).opacity(0.08)))
    }
}

/// The live input level as a small spectrum.
struct CCMeterBars: View {
    var accent: Color
    @ObservedObject private var meter = LevelMeter.shared
    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<14, id: \.self) { i in
                let shape = 0.35 + 0.65 * abs(sin(Double(i) * 0.9 + 0.4))
                Capsule().fill(accent.opacity(0.35 + 0.6 * Double(meter.level)))
                    .frame(width: 4, height: max(3, 22 * CGFloat(shape) * max(0.12, meter.level)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: meter.level)
    }
}
