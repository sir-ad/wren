// FocusHUD — ⌥⌘J turns the screen into Jarvis's workspace (the "workbench" moment).
// A dark room over the whole screen: the reactor and greeting, a big ask field whose answer appears
// right here as reading text, today's timeline and the radar, and a rail with what's waiting, this
// meeting, the world and a thought for the day. Esc, the close button or a click on empty space closes
// it. It refuses to open during a share.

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
    static var rendering = false   // --render-ui: no scroll view or live glass (ImageRenderer can't draw them)

    // One room, read top to bottom: who and when (hero), the ask, then a reading column (the answer, the day,
    // the radar) beside a narrow rail (what's waiting, this meeting, the world, a thought). Sections are
    // hairline rules, not boxes. The backdrop is nearly opaque so the work behind it doesn't show through.
    var body: some View {
        ZStack {
            if !Self.rendering { Glass() }
            Color.black.opacity(Self.rendering ? 0.92 : 0.84)
            RadialGradient(colors: [accent.opacity(0.18), .clear], center: .top, startRadius: 0, endRadius: 900)
            Color.clear.contentShape(Rectangle()).onTapGesture { onClose() }

            VStack(spacing: 0) {
                topBar
                if Self.rendering { page } else { ScrollView(showsIndicators: false) { page } }
            }
            .scaleEffect(appeared || Motion.reduce || Self.rendering ? 1 : 0.985)
            .opacity(appeared || Self.rendering ? 1 : 0)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .onAppear {
            RadarStore.shared.reload(force: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { RadarStore.shared.markSeen() }   // you've looked
            withAnimation(Motion.reduce ? .easeOut(duration: 0.15) : .spring(response: 0.5, dampingFraction: 0.9)) { appeared = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { focused = true }
        }
    }

    private var page: some View {
                    VStack(alignment: .leading, spacing: 30) {
                        hero
                        askField
                        HStack(alignment: .top, spacing: 56) {
                            VStack(alignment: .leading, spacing: 34) {
                                answerArea
                                if let t = data.timeline { section("Today") { WidgetView(widget: t) } }   // empty: "Now" already says so
                                RadarBoard(accent: accent, onAsk: onAsk, boxed: false)
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            VStack(alignment: .leading, spacing: 34) {
                                section("Waiting on you") { waiting }
                                if !model.insights.isEmpty { section("From this meeting") { insights } }
                                if !data.news.isEmpty { section("The world") { world } }
                                section("A thought for today") { QuoteView(quote: data.quote, size: 15, dim: false) }
                            }
                            .frame(width: 360, alignment: .topLeading)
                        }
                    }
                    .frame(maxWidth: 1180, alignment: .topLeading)
                    .padding(.horizontal, 40)
                    .padding(.bottom, 48)
                    .frame(maxWidth: .infinity)
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: 12) {
            Text("JARVIS").font(.system(size: 11, weight: .bold)).tracking(3.2).foregroundColor(accent)
            Rectangle().fill(accent.opacity(0.35)).frame(width: 22, height: 1)
            Text("Focus").font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.72))
            Spacer()
            TimelineView(.periodic(from: .now, by: 30)) { tl in
                Text(tl.date, style: .time).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundColor(.white.opacity(0.62))
            }
            Button(action: onClose) {
                HStack(spacing: 6) {
                    Text("esc").font(.system(size: 10.5, weight: .semibold)).foregroundColor(.white.opacity(0.62))
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.25), lineWidth: 0.6))
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundColor(.white.opacity(0.8))
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
            .accessibilityLabel("Close Focus")
        }
        .padding(.horizontal, 40).padding(.top, 26).padding(.bottom, 22)
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 22) {
            Reactor(mode: reactorMode, color: accent, size: 84)
            VStack(alignment: .leading, spacing: 6) {
                Text(data.greeting).font(.system(size: 34, weight: .light)).foregroundColor(.white.opacity(0.96))
                Text(data.summary).font(.system(size: 14, weight: .medium).monospacedDigit()).foregroundColor(accent.opacity(0.92))
            }
        }
        .padding(.top, 8)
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

    /// A rule with the accent tick (DESIGN.md "Rule"), the title, then the content. No box.
    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Rectangle().fill(accent).frame(width: 10, height: 1.5)
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.85)).lineLimit(1)
                Rectangle().fill(Color.white.opacity(0.09)).frame(height: 0.6)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: The ask and the answer

    private var askField: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "sparkle").font(.system(size: 16, weight: .semibold)).foregroundColor(accent)
                TextField("Ask Jarvis anything", text: $question, onCommit: submit)
                    .textFieldStyle(.plain).font(.system(size: 19)).foregroundColor(.white)
                    .focused($focused)
                Text("\u{23CE}").font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(question.isEmpty ? 0.25 : 0.7))
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(accent.opacity(focused ? 0.55 : 0.25), lineWidth: 0.9))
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

    /// The answer is the page: reading text at a comfortable measure, not a card.
    @ViewBuilder private var answerArea: some View {
        if model.phase == .thinking {
            section(model.heard.isEmpty ? "Working" : model.heard) { TraceList(steps: model.trace, color: accent) }
        } else if !model.reply.isEmpty {
            section(model.heard.isEmpty ? "Jarvis" : model.heard) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(model.reply).font(.system(size: 17)).foregroundColor(.white.opacity(0.94))
                        .lineSpacing(5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .frame(maxWidth: 680, alignment: .leading)
                    if !model.widgets.isEmpty { WidgetStack(widgets: model.widgets) }
                }
            }
        } else {
            section("Now") {
                Text(data.speech).font(.system(size: 17)).foregroundColor(.white.opacity(0.9))
                    .lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 680, alignment: .leading)
            }
        }
    }

    // MARK: The rail

    /// Neutral one-liners with outlets and age; a tap asks for a short, sourced brief.
    private var world: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(data.news.prefix(model.insights.isEmpty ? 3 : 2).enumerated()), id: \.offset) { _, n in
                Button { onAsk(NuggetEngine.newsAsk(n)) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(n.line).font(.system(size: 13)).foregroundColor(.white.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        Text(n.meta).font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.55))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Asks Jarvis for a short, sourced brief")
            }
        }
    }

    @ViewBuilder private var waiting: some View {
        let asks = RadarStore.shared.lane("waiting")
        if data.drafts.isEmpty && model.liveItems.isEmpty && asks.isEmpty {
            Text("Nothing waiting. Enjoy it.").font(.system(size: 14)).foregroundColor(.white.opacity(0.62))
        } else {
            VStack(alignment: .leading, spacing: 11) {
                ForEach(asks.prefix(3)) { it in
                    Button { onAsk(it.draftReply) } label: {
                        row(symbol: "hourglass", tint: it.tint, it.title)
                    }
                    .buttonStyle(.plain)
                    .help("\(it.meta) · click to draft a reply")
                }
                ForEach(data.drafts.prefix(4)) { c in row(symbol: "square.and.pencil", tint: accent, c.title) }
                ForEach(model.liveItems) { it in
                    HStack(spacing: 10) {
                        Image(systemName: it.kind == .timer ? "timer" : it.kind == .awake ? "cup.and.saucer.fill" : "bell.fill").foregroundColor(.orange).font(.system(size: 12)).frame(width: 16)
                        Text(it.label).font(.system(size: 13.5)).foregroundColor(.white.opacity(0.88))
                        Spacer()
                        Text(it.end, style: .timer).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundColor(.orange)
                    }
                }
                let more = max(0, asks.count - 3) + max(0, data.drafts.count - 4)
                if more > 0 {
                    Button { onAsk("What's waiting on me? Go through all of it, most urgent first.") } label: {
                        Text("\(more) more").font(.system(size: 12, weight: .medium)).foregroundColor(accent.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func row(symbol: String, tint: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundColor(tint).font(.system(size: 12)).frame(width: 16)
            Text(text).font(.system(size: 13.5)).foregroundColor(.white.opacity(0.88)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private var insights: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.insights.prefix(4)) { ins in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: ins.symbol).foregroundColor(accent).font(.system(size: 12)).frame(width: 16)
                    Text(ins.text).font(.system(size: 13.5)).foregroundColor(.white.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
