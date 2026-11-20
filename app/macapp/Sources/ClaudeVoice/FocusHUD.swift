// FocusHUD — ⌥⌘J turns the screen into Jarvis's workspace (the "workbench" moment).
// Full-screen dark glass: reactor + greeting, today's timeline, what's waiting on you, live
// timers and meeting insights, the quote of the day, and a big ask field whose answer appears
// right here. Esc or a click on empty space closes it. It refuses to open during a share.

import AppKit
import SwiftUI

final class FocusHUD {
    private var panel: KeyablePanel?
    private let model: NotchModel
    var onAsk: (String) -> Void = { _ in }
    var onVisibility: (Bool) -> Void = { _ in }
    var isOpen: Bool { panel?.isVisible == true }

    init(model: NotchModel) { self.model = model }

    func toggle() { isOpen ? close() : open() }

    func open() {
        // Already up: focus it. Building a second panel orphans the first (it can never be closed).
        if let p = panel { p.makeKey(); return }
        guard !model.sharing, let screen = NSScreen.main else { Earcon.error.play(); return }
        let data = FocusData.load(model: model)
        let view = FocusView(model: model, data: data, onAsk: { [weak self] q in self?.onAsk(q) },
                             onClose: { [weak self] in self?.close() })
        let p = KeyablePanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.sharingType = .none
        p.onEscape = { [weak self] in self?.close() }
        let host = FirstClickHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: screen.frame.size)
        p.contentView = host
        p.alphaValue = 0
        p.setFrame(screen.frame, display: true)
        p.orderFrontRegardless()
        onVisibility(true)
        p.makeKey()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.reduce ? 0.12 : 0.28
            p.animator().alphaValue = 1
        }
        panel = p
        jarvisLog("focus HUD: open")
    }

    func close() {
        guard let p = panel else { return }
        panel = nil
        onVisibility(false)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
    }
}

/// A snapshot of the day for the HUD (cheap: local files only).
struct FocusData {
    var greeting: String
    var summary: String
    var timeline: JarvisWidget?
    var speech: String
    var drafts: [NotchCard]
    var quote: Quote
    var news: [NewsNugget] = []

    static func load(model: NotchModel) -> FocusData {
        let b = Briefing.compose(inCall: model.meeting.active, drafts: Nudges.pendingDrafts(), timers: model.liveItems)
        let name = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return FocusData(greeting: Daylight.shared.phase().greeting + (name.isEmpty ? "" : ", \(name)"),
                         summary: model.daySummary, timeline: b.widget, speech: b.speech,
                         drafts: model.cards.filter { $0.draft != nil },
                         quote: NuggetStore.ofTheDay().map { Quote(text: $0.text, author: $0.cite) } ?? Quotes.ofTheDay(),
                         news: Array(NuggetStore.news().prefix(4)))
    }
}

struct FocusView: View {
    @ObservedObject var model: NotchModel
    var data: FocusData
    var onAsk: (String) -> Void
    var onClose: () -> Void
    @State private var question = ""
    @State private var appeared = false
    @FocusState private var focused: Bool

    private var accent: Color { model.dayPhase.accent }

    var body: some View {
        ZStack {
            // Backdrop: frosted glass, darkened, with a soft accent light from the top.
            Glass()
            Color.black.opacity(0.55)
            RadialGradient(colors: [accent.opacity(0.22), .clear], center: .top, startRadius: 0, endRadius: 700)
            Color.clear.contentShape(Rectangle()).onTapGesture { onClose() }

            VStack(spacing: 28) {
                header
                HStack(alignment: .top, spacing: 24) {
                    panelBox(title: "Today") {
                        if let t = data.timeline { WidgetView(widget: t) } else {
                            Text("Nothing else on the calendar.").font(.system(size: 14)).foregroundColor(.white.opacity(0.6))
                        }
                    }
                    .frame(width: 400)
                    VStack(spacing: 18) {
                        answerArea
                        askField
                        RadarBoard(accent: accent, onAsk: onAsk)
                    }
                    .frame(maxWidth: 560)
                    VStack(spacing: 18) {
                        panelBox(title: "Waiting on you") { waiting }
                        if !model.insights.isEmpty { panelBox(title: "From this meeting") { insights } }
                        if !data.news.isEmpty { panelBox(title: "The world") { world } }
                        panelBox(title: "Thought for the day") {
                            QuoteView(quote: data.quote, size: 15, dim: false)
                        }
                    }
                    .frame(width: 340)
                }
                Text("Esc to close").font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.35))
            }
            .padding(48)
            .scaleEffect(appeared || Motion.reduce ? 1 : 0.98)
            .opacity(appeared ? 1 : 0)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .onAppear {
            RadarStore.shared.reload(force: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { RadarStore.shared.markSeen() }   // you've looked
            withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { appeared = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { focused = true }
        }
    }

    /// Neutral one-liners with outlets and age; a tap asks for a short, sourced brief.
    private var world: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(data.news.prefix(model.insights.isEmpty ? 4 : 2).enumerated()), id: \.offset) { _, n in
                Button { onAsk(NuggetEngine.newsAsk(n)) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(n.line).font(.system(size: 12.5)).foregroundColor(.white.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        Text(n.meta).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.4))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Reactor(mode: reactorMode, color: accent, size: 132)
            Text(data.greeting).font(.system(size: 30, weight: .light)).foregroundColor(.white.opacity(0.95))
            Text(data.summary).font(.system(size: 14, weight: .medium).monospacedDigit()).foregroundColor(accent.opacity(0.9))
        }
    }

    private var reactorMode: ReactorMode {
        switch model.phase {
        case .thinking, .transcribing: return .thinking
        case .speaking: return .speaking
        case .listening: return .listening
        case .done: return .done
        default: return .idle
        }
    }

    @ViewBuilder private var answerArea: some View {
        if model.phase == .thinking {
            panelBox(title: model.heard.isEmpty ? "Working" : model.heard) {
                TraceList(steps: model.trace, color: accent)
            }
        } else if !model.reply.isEmpty {
            panelBox(title: model.heard.isEmpty ? "Jarvis" : model.heard) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(model.reply).font(.system(size: 16)).foregroundColor(.white.opacity(0.92))
                        .lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if !model.widgets.isEmpty { WidgetStack(widgets: model.widgets) }
                }
            }
        } else {
            panelBox(title: "Now") {
                Text(data.speech).font(.system(size: 16)).foregroundColor(.white.opacity(0.88))
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var askField: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "sparkle").foregroundColor(accent)
                TextField("Ask Jarvis anything…", text: $question, onCommit: submit)
                    .textFieldStyle(.plain).font(.system(size: 17)).foregroundColor(.white)
                    .focused($focused)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(accent.opacity(0.35), lineWidth: 0.8))
            HStack(spacing: 8) {
                ForEach(["Prep my next meeting", "What's waiting on me?", "Risks this week", "Brief me on the roadmap"], id: \.self) { q in
                    SuggestionChip(text: q) { onAsk(q) }
                }
            }
        }
    }

    private func submit() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        question = ""
        onAsk(q)
    }

    @ViewBuilder private var waiting: some View {
        let asks = RadarStore.shared.lane("waiting")
        if data.drafts.isEmpty && model.liveItems.isEmpty && asks.isEmpty {
            Text("Nothing waiting. Enjoy it.").font(.system(size: 13.5)).foregroundColor(.white.opacity(0.6))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(asks.prefix(3)) { it in
                    Button { onAsk(it.draftReply) } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "hourglass").foregroundColor(it.tint).font(.system(size: 12))
                            Text(it.title).font(.system(size: 13.5)).foregroundColor(.white.opacity(0.88)).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("\(it.meta) · click to draft a reply")
                }
                ForEach(data.drafts.prefix(4)) { c in
                    HStack(spacing: 9) {
                        Image(systemName: "square.and.pencil").foregroundColor(accent).font(.system(size: 12))
                        Text(c.title).font(.system(size: 13.5)).foregroundColor(.white.opacity(0.88)).lineLimit(1)
                    }
                }
                ForEach(model.liveItems) { it in
                    HStack(spacing: 9) {
                        Image(systemName: it.kind == .timer ? "timer" : "bell.fill").foregroundColor(.orange).font(.system(size: 12))
                        Text(it.label).font(.system(size: 13.5)).foregroundColor(.white.opacity(0.88))
                        Spacer()
                        Text(it.end, style: .timer).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundColor(.orange)
                    }
                }
            }
        }
    }

    private var insights: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(model.insights.prefix(4)) { ins in
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: ins.symbol).foregroundColor(accent).font(.system(size: 12))
                    Text(ins.text).font(.system(size: 13)).foregroundColor(.white.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func panelBox<C: View>(title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Rectangle().fill(accent).frame(width: 10, height: 1.5)
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.8)).lineLimit(1)
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.6))
    }
}
