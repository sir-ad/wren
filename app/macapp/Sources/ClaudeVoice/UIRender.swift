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

    static func run(to dir: String, model: NotchModel) {
        MainActor.assumeIsolated {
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
            png(FocusView(model: model, data: data, onAsk: { _ in }, onClose: {}), size: CGSize(width: 1680, height: 1050), to: dir + "/hud.png")
        }
    }
}
