// UIRender — `ClaudeVoice --render-ui <dir>` writes PNGs of the floating card and the focus HUD
// without putting anything on screen (layout checks during development).

import AppKit
import SwiftUI

enum UIRender {
    @MainActor static func png<V: View>(_ v: V, size: CGSize, to path: String) {
        let r = ImageRenderer(content: v.frame(width: size.width, height: size.height).background(Color(white: 0.12)))
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff), let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }

    static let sampleStage = """
    {"title":"How a monthly payroll cycle runs","subtitle":"Acme · typical 30-day cycle","blocks":[
     {"type":"steps","title":"The cycle","beat":0,"items":["Lock attendance and leave","Collect inputs: arrears, reimbursements","Process and verify payroll","Publish payslips, release bank file","File statutory returns, post to books"]},
     {"type":"chart","title":"Where the days go","kind":"bar","beat":1,"labels":["Lock","Inputs","Process","Verify","Pay","File"],"series":[{"name":"Days","values":[2,5,3,2,1,4]}]},
     {"type":"stat","label":"Payroll accuracy target","value":"99.8%","note":"Re-runs cost about a day each","beat":2},
     {"type":"compare","title":"Manual vs Acme","beat":3,"columns":[{"title":"Manual","points":["Spreadsheet inputs","Late LOP corrections"]},{"title":"Acme","points":["Attendance auto-locked","One-click bank file"]}]}
    ]}
    """

    static func run(to dir: String, model: NotchModel) {
        MainActor.assumeIsolated {
            let sm = StageModel()
            if let o = try? JSONSerialization.jsonObject(with: Data(sampleStage.utf8)) as? [String: Any] {
                sm.title = o["title"] as? String ?? ""; sm.subtitle = o["subtitle"] as? String
                sm.blocks = ((o["blocks"] as? [Any]) ?? []).enumerated().compactMap { i, b in (b as? [String: Any]).flatMap { StageBlock.parse($0, index: i) } }
                sm.beat = 1
            }
            StageView.rendering = true
            png(StageView(model: sm, onClose: {}, onPin: {}, onExport: { _ in }), size: CGSize(width: 900, height: 600), to: dir + "/stage.png")
            PermissionCenter.shared.refresh()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            for it in PermissionCenter.shared.items { print("permission: \(it.name) → \(it.status)") }
            png(PermissionView(center: PermissionCenter.shared), size: CGSize(width: 560, height: 900), to: dir + "/permissions.png")
            let cc = CommandCenterModel(); cc.reload(); print("command center: \(cc.exchanges.count) exchanges, \(cc.meetings.count) meetings, \(cc.radar.count) radar")
            VoiceStatus.shared.listening = true; VoiceStatus.shared.echoCancelling = true; VoiceStatus.shared.hasVoiceprint = true
            VoiceStatus.shared.lastMatch = 0.74
            sm.revealAll = true
            png(CommandCenterView(model: cc, stage: sm, voice: VoiceStatus.shared, accent: Color(red: 0.55, green: 0.62, blue: 1.0), ask: { _ in }),
                size: CGSize(width: 1240, height: 780), to: dir + "/command-center.png")
            let b = Briefing.compose(inCall: false, drafts: 2, timers: [])
            let card = CardModel(title: "What's next today?", body: b.speech, widgets: b.widget.map { [$0] } ?? [], pinned: true)
            png(GlassCard(model: card, onClose: {}, onPin: {}), size: CGSize(width: 380, height: 520), to: dir + "/card.png")
            let pm = PillModel()
            pm.lines = WritingAssist.compose(text: "Hi Jordan, can you share the CL status for the NFR session and the QBR deck? We need the PRD reviewed too.",
                                             windowTitle: "Chat | Jordan Park | Microsoft Teams", appName: "Microsoft Teams")
            png(PillView(model: pm, onClose: {}), size: CGSize(width: 330, height: 170), to: dir + "/pill.png")
            var ws: [JarvisWidget] = []
            let news = Array(NuggetStore.news().prefix(3))
            ws.append(JarvisWidget(type: "list", title: "The world this morning", items: news.map {
                WidgetItem(title: $0.line, subtitle: $0.meta, url: $0.url, icon: "globe") }))
            if let w = NuggetStore.ofTheDay() { ws.append(JarvisWidget(type: "quote", title: w.label, body: "\(w.text)\n— \(w.cite)")) }
            let digest = CardModel(title: "Morning brief", body: "", widgets: ws, pinned: false)
            png(GlassCard(model: digest, onClose: {}, onPin: {}), size: CGSize(width: 380, height: 520), to: dir + "/digest.png")
            RadarStore.shared.reload(force: true)
            print("radar items:", RadarStore.shared.items.count, RadarStore.shared.items.prefix(3).map { "\($0.lane) \($0.meta)" })
            model.reply = ""
            let data = FocusData.load(model: model)
            FocusView.rendering = true
            png(FocusView(model: model, data: data, onAsk: { _ in }, onClose: {}), size: CGSize(width: 1680, height: 1050), to: dir + "/hud.png")
            png(FocusView(model: model, data: data, onAsk: { _ in }, onClose: {}), size: CGSize(width: 1440, height: 900), to: dir + "/hud-1440.png")
            // The resting pill on a screen without a notch (what sits in the menu bar between turns).
            let rest = NotchModel()
            rest.noNotch = true; rest.barHeight = 30; rest.nextUp = "18:30 Standup"
            png(Island(model: rest, onCopy: {}, onToggle: {}, onDismiss: {}, onCard: { _ in }, onCloseCard: { _ in },
                       onDraft: { _, _ in }, onAsk: { _ in })
                    .frame(width: 520, height: 44, alignment: .top).background(Color(white: 0.85)),
                size: CGSize(width: 520, height: 44), to: dir + "/notch-rest.png")
            renderNotchStates(dir)
            let line = NotchModel(); line.noNotch = true; line.barHeight = 30
            png(Island(model: line, onCopy: {}, onToggle: {}, onDismiss: {}, onCard: { _ in }, onCloseCard: { _ in },
                       onDraft: { _, _ in }, onAsk: { _ in })
                    .frame(width: 640, height: 44, alignment: .top).background(Color(white: 0.85)),
                size: CGSize(width: 640, height: 44), to: dir + "/notch-restline.png")
            rest.nextUp = nil
            png(Island(model: rest, onCopy: {}, onToggle: {}, onDismiss: {}, onCard: { _ in }, onCloseCard: { _ in },
                       onDraft: { _, _ in }, onAsk: { _ in })
                    .frame(width: 520, height: 44, alignment: .top).background(Color(white: 0.85)),
                size: CGSize(width: 520, height: 44), to: dir + "/notch-rest-empty.png")
        }
    }

    /// Every open notch state, with sample content: --render-ui <dir> writes notch-<state>.png.
    @MainActor static func renderNotchStates(_ dir: String) {
        func island(_ name: String, _ setup: (NotchModel) -> Void) {
            let m = NotchModel()
            m.noNotch = false; m.notchWidth = 200; m.barHeight = 32
            m.daySummary = "Tue 24 Nov · 3 meetings left"
            setup(m)
            png(Island(model: m, onCopy: {}, onToggle: {}, onDismiss: {}, onCard: { _ in }, onCloseCard: { _ in },
                       onDraft: { _, _ in }, onAsk: { _ in })
                    .frame(width: 760, height: 520, alignment: .top).background(Color(white: 0.16)),
                size: CGSize(width: 760, height: 520), to: dir + "/notch-\(name).png")
        }
        island("listening") { m in m.phase = .listening; m.heard = "What did we decide in the payroll sync" }
        island("working") { m in
            m.phase = .thinking; m.heard = "What did we decide in the payroll sync?"
            m.trace = [NotchActivity(symbol: "calendar", text: "Found Payroll sync, 11:00"),
                       NotchActivity(symbol: "waveform", text: "Reading the Meetily notes"),
                       NotchActivity(symbol: "sparkle", text: "Pulling out the decisions")]
            m.activity = m.trace.last
        }
        island("answer") { m in
            m.phase = .done; m.heard = "What did we decide in the payroll sync?"
            m.reply = "Three things: arrears move to the next cycle, Tara owns the LOP fix by Friday, and the bank file goes out a day earlier."
            m.widgets = [JarvisWidget(type: "list", title: "Decisions", items: [
                WidgetItem(title: "Arrears move to the next cycle", meta: "Omar"),
                WidgetItem(title: "LOP fix by Friday", meta: "Tara"),
                WidgetItem(title: "Bank file a day earlier", meta: "Finance")])]
        }
        island("hover") { m in
            m.phase = .rest; m.hovering = true; m.reply = "The bank file goes out a day earlier."
            m.cards = [NotchCard(id: "a", kind: "meeting", title: "Standup in 12 min", subtitle: "Teams · 4 people", body: nil, url: nil, expires: nil, draft: nil, action: nil, state: nil),
                       NotchCard(id: "b", kind: "jira", title: "Follow-up to Tara: LOP fix", subtitle: "Draft · Teams", body: "Hi Tara, as agreed in the payroll sync…", url: nil, expires: nil, draft: "d1", action: "Send", state: nil)]
        }
        island("attention") { m in m.phase = .attention("Jarvis needs Accessibility access to type for you. Menu → Fix Accessibility…") }
        island("dictating") { m in m.phase = .dictating; m.dictApp = "Microsoft Teams" }
        let meet = NotchCard(id: "m", kind: "meeting", title: "In 6 min · Payroll sync", subtitle: "Tara, Omar · Teams", body: nil,
                             url: "https://teams.microsoft.com/l/meetup-join/x", expires: nil, draft: nil, action: nil, state: nil)
        let draft = NotchCard(id: "d", kind: "draft", title: "Follow-up to Tara: LOP fix", subtitle: "Draft · Teams", body: "Hi Tara…",
                              url: nil, expires: nil, draft: "d1", action: "Send", state: nil)
        png(VStack(spacing: 6) { CardRow(card: meet, open: false, onTap: {}, onClose: {}); CardRow(card: draft, open: false, onTap: {}, onClose: {}) }
                .padding(12).frame(width: 420).background(Color.black),
            size: CGSize(width: 420, height: 150), to: dir + "/notch-cards.png")
    }
}
