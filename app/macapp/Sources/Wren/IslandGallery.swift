// IslandGallery — a normal, capturable window that renders every island component in every state
//. The real notch panel is excluded from screen capture; this window is not.
//
//   Wren --island-gallery                      open the window (resizable, scrolls)
//   Wren --island-gallery --png <file> [--scale 2]
//                                                      render the whole gallery to a PNG and exit
//                                                      (offscreen: no window, no Screen Recording permission)
//
// Every tile is the REAL component fed a fixture, never a mock: closed islands are `Island` with a model whose
// island state came from `Moment.rank` over fixture inputs; open ones are the same `Island` with the pointer "on".
// Other threads add tiles through `GalleryProvider`: define a final NSObject subclass with
// `@objc(WrenGallery<Name>)` that conforms to it, and list the class name in `IslandGallery.providerNames`.
// The gallery finds it at launch by name, so no file here has to know about the file there.

import AppKit
import SwiftUI

/// What a thread adds to the gallery: a titled group of tiles.
protocol GalleryProvider: AnyObject {
    init()
    var galleryTitle: String { get }
    @MainActor func galleryTiles() -> [GalleryTile]
}

struct GalleryTile: Identifiable {
    var id: String { title }
    var title: String
    var size: CGSize
    var content: AnyView
    init<V: View>(_ title: String, size: CGSize, @ViewBuilder _ content: () -> V) {
        self.title = title; self.size = size; self.content = AnyView(content())
    }
}

enum IslandGallery {
    static var requested: Bool { CommandLine.arguments.contains("--island-gallery") }

    /// Objective-C names of providers other threads register (see the header). S3: avatar moods, agent rows.
    static let providerNames = ["WrenGalleryVoice", "WrenGalleryAvatar", "WrenGalleryAgents", "WrenGalleryContextChips", "WrenGalleryFindable", "WrenGalleryFilament"]

    private static var window: NSWindow?

    static func show() { MainActor.assumeIsolated { present() } }

    @MainActor private static func present() {
        NSApp.setActivationPolicy(.regular)
        let args = CommandLine.arguments
        let scale = args.firstIndex(of: "--scale").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 1
        if MorphPlay.requested { MorphPlay.play(); return }   // IslandMorph.swift: a turn's transitions, to record
        if let i = args.firstIndex(of: "--png"), i + 1 < args.count {
            renderPNG(to: args[i + 1], scale: scale)
            exit(0)
        }
        let host = NSHostingView(rootView: GalleryView(scale: scale))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 900),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Island Gallery"            // a normal window: sharingType stays at its default, so it can be captured
        w.contentView = host
        w.backgroundColor = .black
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }

    /// Renders the gallery (fully laid out, not scrolled) to a PNG. It is drawn by the real view system in a borderless
    /// window parked off screen and read back with `cacheDisplay`, so AppKit-backed controls (the ask field,
    /// materials) render too; `ImageRenderer` shows those as placeholders. Needs no Screen Recording permission.
    @MainActor static func renderPNG(to path: String, scale: Double) {
        let host = NSHostingView(rootView: GalleryView(scale: scale, expanded: true).frame(width: 1460))
        let size = host.fittingSize
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = host
        w.setFrame(NSRect(x: -20_000, y: 0, width: size.width, height: size.height), display: true)   // off screen
        w.orderFrontRegardless()
        host.frame = NSRect(origin: .zero, size: size)
        for _ in 0..<20 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)); host.layoutSubtreeIfNeeded() }   // settle
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            FileHandle.standardError.write(Data("island-gallery: no bitmap\n".utf8)); return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
        print("island-gallery: wrote \(path) (\(rep.pixelsWide)×\(rep.pixelsHigh))")
    }
}

// MARK: - The grid

struct GalleryView: View {
    var scale: Double = 1
    /// Offscreen rendering: no ScrollView, the grid at its full height.
    var expanded = false

    @MainActor private var sections: [(String, [GalleryTile])] {
        // `--only <Provider>` (e.g. `--only WrenGalleryFilament`) renders one provider in seconds, not the whole gallery.
        let args = CommandLine.arguments
        let only = args.firstIndex(of: "--only").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        // …or a built-in section whose title starts with it (e.g. `--only "Open:"`).
        var out = GalleryFixtures.sections().filter { only == nil || $0.0.hasPrefix(only!) }
        for name in IslandGallery.providerNames where only == nil || name == only {
            guard let cls = NSClassFromString(name) as? GalleryProvider.Type else { continue }
            let p = cls.init()
            out.append((p.galleryTitle, p.galleryTiles()))
        }
        return out
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 28) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 10) {
                    Text(section.0).typoMicro()
                    FlowGrid(spacing: 18) {
                        ForEach(section.1) { tile in GalleryCell(tile: tile, scale: scale) }
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        if expanded { content } else { ScrollView { content } }
    }
}

struct GalleryCell: View {
    let tile: GalleryTile
    var scale: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tile.title).typoMeta()
            tile.content
                .frame(width: tile.size.width, height: tile.size.height, alignment: .top)
                .clipShape(RoundedRectangle(cornerRadius: IslandMetrics.rowRadius, style: .continuous))
        }
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: tile.size.width * scale, height: (tile.size.height + 22) * scale, alignment: .topLeading)
    }
}

/// Left-to-right, wrapping rows (the tiles have different widths).
struct FlowGrid: Layout {
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(proposal.width ?? 1200, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let l = layout(bounds.width, subviews)
        for (i, p) in l.origins.enumerated() { subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
    private func layout(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        var origins: [CGPoint] = []
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += sz.width + spacing; rowH = max(rowH, sz.height); maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: maxX, height: y + rowH), origins)
    }
}

// MARK: - Fixtures

/// The desktop an island sits on: a dim wallpaper, the menu bar and the hardware notch, so the island's
/// black merges with the notch the way it does on a real Mac.
struct GalleryDesk<Content: View>: View {
    var notch: CGFloat
    var bar: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [HUDColor.violet.opacity(0.55), HUDColor.ion.opacity(0.35), HUDColor.violet.opacity(0.18)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Color.black.opacity(0.35)
            // The menu bar: a darker strip than the wallpaper, so the "shoulders" beside an open island read as the bar.
            Rectangle().fill(Color.black.opacity(0.55)).frame(height: bar).frame(maxHeight: .infinity, alignment: .top)
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: IslandMetrics.keylineWidth)
                .frame(maxHeight: .infinity, alignment: .top).offset(y: bar - IslandMetrics.keylineWidth)
            NotchShape(topRadius: IslandMetrics.restTop, bottomRadius: IslandMetrics.restBottom)
                .fill(Color.black).frame(width: notch, height: bar)
            content().frame(maxWidth: .infinity, alignment: .top)
        }
    }
}

@MainActor
enum GalleryFixtures {
    nonisolated static let notch: CGFloat = 186
    nonisolated static let bar: CGFloat = 32
    nonisolated static let closedSize = CGSize(width: 560, height: 78)
    nonisolated static let openSize = CGSize(width: 680, height: 330)
    nonisolated static let tallSize = CGSize(width: 680, height: 420)

    static func session(_ id: String, _ project: String, _ state: AgentSession.State, title: String? = nil,
                        activity: String? = nil, agent: String? = nil, steps: Int? = nil, tool: String? = nil,
                        preview: String? = nil, age: TimeInterval = 40) -> AgentSession {
        AgentSession(id: id, project: project, state: state, term: "com.apple.Terminal", ts: Date().addingTimeInterval(-age),
                     message: nil, tool: tool, preview: preview, agent: agent, title: title, activity: activity, steps: steps)
    }

    /// A stand-in cover: a warm gradient with a disc, so the glow and the 20 pt crop have something to show.
    static let sampleArt: NSImage = {
        let img = NSImage(size: NSSize(width: 96, height: 96))
        img.lockFocus()
        NSGradient(colors: [NSColor(srgbRed: 0.96, green: 0.42, blue: 0.20, alpha: 1), NSColor(srgbRed: 0.55, green: 0.12, blue: 0.45, alpha: 1)])?
            .draw(in: NSRect(x: 0, y: 0, width: 96, height: 96), angle: 315)
        NSColor(white: 1, alpha: 0.85).setFill()
        NSBezierPath(ovalIn: NSRect(x: 30, y: 30, width: 36, height: 36)).fill()
        img.unlockFocus()
        return img
    }()

    static func upcoming(_ mins: Int, _ title: String = "Payroll sync") -> RightEar.Upcoming {
        RightEar.Upcoming(title: title, start: Date().addingTimeInterval(Double(mins) * 60 + 20),
                          attendees: ["Tara Shaw", "Jordan Lee"], link: "https://teams.microsoft.com/l/meetup-join/x")
    }

    static func waiting(_ who: String, hoursAgo: Double, high: Bool = true) -> RadarItem {
        RadarItem(id: who, lane: "waiting", kind: "mail", title: "Reply", detail: "", who: who, customer: "", competitor: "",
                  module: "", quote: "", source: "", url: "https://outlook.office.com/x",
                  when: Date().addingTimeInterval(-hoursAgo * 3600), high: high, status: "")
    }

    /// The real ranking over fixture inputs.
    static func inputs(sessions: [AgentSession] = [], finished: String? = nil, meetingIn: Int? = nil, call: Bool = false,
                       waiting w: [RadarItem] = [], music: Bool = false, timer: LiveItem? = nil, hint: NotchHint? = nil,
                       sharing: Bool = false, promoted: MomentKind? = nil, art: Bool = false) -> MomentInputs {
        MomentInputs(sessions: sessions, finished: finished,
                     meeting: call ? MeetingState(active: true, app: "Microsoft Teams", title: "Design review",
                                                  since: Date().addingTimeInterval(-12 * 60)) : MeetingState(),
                     upcoming: meetingIn.map { [upcoming($0)] } ?? [], waiting: w,
                     music: music ? NowPlaying(title: "Weightless", artist: "Marconi Union", app: "Music", playing: true,
                                               artwork: art ? sampleArt : nil, dominant: art ? NowPlayingArtwork.dominantColor(of: sampleArt) : nil) : nil,
                     musicPeek: music, countdown: timer, hint: hint, cardLabel: nil, sharing: sharing, fullscreen: false,
                     now: Date(), promoted: promoted)
    }

    /// A model that shows exactly `x` (the island state comes from `Moment.rank`).
    static func model(_ x: MomentInputs, narrow: Bool = false, configure: (NotchModel) -> Void = { _ in }) -> NotchModel {
        let m = NotchModel()
        m.autoIsland = false
        m.notchWidth = notch; m.barHeight = bar; m.narrowScreen = narrow
        m.agents = AgentSnapshot(sessions: x.sessions, finished: x.finished)
        m.meeting = x.meeting; m.music = x.music; m.musicPeek = x.musicPeek
        m.daySummary = "Tue 24 Nov · 3 meetings left"
        m.galleryShelf = []
        configure(m)
        m.setIsland(Moment.state(Moment.rank(x), narrow: narrow))
        return m
    }

    static func closed(_ title: String, _ x: MomentInputs, narrow: Bool = false, peek: VisorMood? = nil) -> GalleryTile {
        let m = model(x, narrow: narrow) { $0.eyesPeek = peek }
        return GalleryTile(title, size: closedSize) {
            GalleryDesk(notch: notch, bar: bar) { island(m) }
        }
    }

    static func open(_ title: String, size: CGSize = GalleryFixtures.openSize, _ x: MomentInputs, configure: @escaping (NotchModel) -> Void = { _ in }) -> GalleryTile {
        let m = model(x) { mm in mm.hovering = true; configure(mm) }
        return GalleryTile(title, size: size) {
            GalleryDesk(notch: notch, bar: bar) { island(m) }
        }
    }

    /// A Mac without a notch (the 13" Touch Bar MacBook Pro, an external display): the island floats below the bar.
    static func floating(_ title: String, size: CGSize = CGSize(width: 560, height: 120),
                         configure: @escaping (NotchModel) -> Void) -> GalleryTile {
        let m = model(inputs()) { mm in mm.notchWidth = 0; mm.noNotch = true; configure(mm) }
        return GalleryTile(title, size: size) {
            GalleryDesk(notch: 0, bar: bar) { island(m) }
        }
    }

    static func island(_ m: NotchModel) -> some View {
        Island(model: m, onCopy: {}, onToggle: {}, onDismiss: {}, onCard: { _ in }, onCloseCard: { _ in },
               onDraft: { _, _ in }, onAsk: { _ in })
            .frame(maxWidth: .infinity, alignment: .top)
    }

    static func sections() -> [(String, [GalleryTile])] {
        let asking = session("a1", "payroll-api", .needsYou, title: "Fix the arrears rounding", activity: "Wants to run npm test", agent: "claude-code", tool: "Bash", preview: "npm test -- arrears")
        let working = session("a2", "leave-engine", .working, title: "Carry-forward caps", activity: "Editing accrual.swift", agent: "codex", steps: 14)
        let working2 = session("a3", "acme-web", .working, title: "Tidy the filters", activity: "Reading 6 files", agent: "cursor", steps: 4)
        let done = session("a4", "docs", .done, title: "Release notes draft", agent: "opencode", age: 600)
        let long = session("a5", "onboarding-service", .working,
                           title: "Refactor the leave-accrual engine so carry-forward caps respect the new statutory rules across all pay groups",
                           activity: "Running a very long migration script against the staging database to verify the new rules", agent: "claude-code", steps: 31)
        let askLong = session("a6", "onboarding-service", .needsYou, title: "Refactor everything", activity: "Wants to run a script", agent: "claude-code")
        let askWord = session("a7", "onboarding-service", .needsYou, title: "Tidy the filters", activity: "Wants to run a script", agent: "claude-code")
        let all = [asking, working, working2, done]

        let closedTiles: [GalleryTile] = [
            closed("Rest (nothing live: the notch alone)", inputs()),
            closed("Asking: 1 agent (project fits: \"payroll\")", inputs(sessions: [asking])),
            closed("Asking: project too long, title too long: the icon alone", inputs(sessions: [askLong])),
            closed("Asking: project too long, short title word (\"Tidy\")", inputs(sessions: [askWord])),
            closed("Asking: 3 agents", inputs(sessions: [asking, session("b", "web", .asking), session("c", "api", .needsYou)])),
            closed("Meeting in 6 min", inputs(meetingIn: 6)),
            closed("In a call: the slim bar (12 min)", inputs(call: true)),
            closed("In a call + agent asking: asking takes the wings, the call is a bubble", inputs(sessions: [asking], call: true)),
            closed("Timer 4:59", inputs(timer: LiveItem(kind: .timer, label: "Tea", start: Date(), end: Date().addingTimeInterval(299)))),
            closed("Someone waiting 2d", inputs(waiting: [waiting("Freya Nash", hoursAgo: 50)])),
            closed("Agents working (2)", inputs(sessions: [working, working2])),
            closed("Agent done", inputs(finished: "docs")),
            closed("Music (song changed, no cover yet)", inputs(music: true)),
            closed("Music with album art (20 pt, glow in the cover's colour)", inputs(music: true, art: true)),
            closed("Eyes peek: agent done (^ ^)", inputs(), peek: .happy),
            closed("Eyes peek: needs you (amber), over the asking wing", inputs(sessions: [asking]), peek: .needs),
            closed("Eyes peek: a click on the notch", inputs(), peek: .idle),
            closed("Hint", inputs(hint: NotchHint(key: "k", symbol: "sparkles", text: "Summarise this page?", ask: ""))),
            closed("1 bubble: asking + meeting", inputs(sessions: [asking], meetingIn: 6)),
            closed("2 bubbles: asking + meeting + working", inputs(sessions: [asking, working], meetingIn: 6)),
            closed("2 bubbles: asking + meeting + waiting", inputs(sessions: [asking], meetingIn: 4, waiting: [waiting("Freya Nash", hoursAgo: 30)])),
            closed("Bubble promoted (meeting to the wings)", inputs(sessions: [asking, working], meetingIn: 6, promoted: .meeting)),
            closed("Narrow screen: left wing only", inputs(sessions: [asking]), narrow: true),
            closed("Narrow screen: long project, icon only", inputs(sessions: [askLong]), narrow: true),
            closed("Screen-share ranking (counts only; drawn here for review)", inputs(sessions: [asking, working], meetingIn: 6, waiting: [waiting("Freya Nash", hoursAgo: 50)], sharing: true)),
        ]

        let homeTiles: [GalleryTile] = [
            open("Home: empty", inputs()),
            open("Home: busy", size: tallSize, inputs(sessions: all, meetingIn: 6, waiting: [waiting("Freya Nash", hoursAgo: 50)])) { m in
                m.reply = "Payroll sync moved to 4pm. I've drafted a note to Tara; say 'send it' and I will."
            },
            open("Home: long text", size: tallSize, inputs(sessions: [long, asking, working], meetingIn: 8)) { m in
                m.reply = "The carry-forward rules changed in the last release: employees on the old pay groups keep the 30-day cap until the next financial year, while everyone migrated after April follows the new statutory cap, which I've summarised in the draft."
            },
            open("Home: in a call", inputs(call: true)),
        ]

        let pageTiles: [GalleryTile] = [
            open("Agents page", size: tallSize, inputs(sessions: all + [long])) { $0.page = .agents },
            open("Agents page: empty", inputs()) { $0.page = .agents },
            open("Shelf page", inputs()) { m in
                m.page = .shelf
                m.galleryShelf = [
                    ShelfEntry(url: URL(fileURLWithPath: "/tmp/a.md"), title: "Notice-period policy: the three edge cases", when: Date().addingTimeInterval(-3600)),
                    ShelfEntry(url: URL(fileURLWithPath: "/tmp/b.md"), title: "Arrears rounding thread", when: Date().addingTimeInterval(-86_400 * 2)),
                    ShelfEntry(url: URL(fileURLWithPath: "/tmp/c.md"), title: "Competitor pricing page, saved from the browser with a very long title that must truncate", when: Date().addingTimeInterval(-86_400 * 9)),
                ]
            },
            open("Shelf page: empty", inputs()) { $0.page = .shelf },
            open("Thinking: one light, the filament (no edge glow)", size: CGSize(width: 680, height: 220), inputs()) { m in
                m.hovering = false; m.phase = .thinking; m.heard = "What's on my plate this afternoon?"
                m.turnStart = Date().addingTimeInterval(-6); m.activity = NotchActivity(symbol: "calendar", text: "Reading your calendar")
            },
        ]
        let floatTiles: [GalleryTile] = [
            floating("Listening, no notch: a capsule below the menu bar") { m in
                m.phase = .listening; m.turnStart = Date().addingTimeInterval(-2)
            },
            floating("Needs you, no notch", size: CGSize(width: 680, height: 240)) { m in m.phase = .attention("Claude Code needs you · payroll") },
            floating("Thinking, no notch: opens to a rounded sheet", size: CGSize(width: 680, height: 260)) { m in
                m.hovering = true; m.phase = .thinking; m.heard = "What's on my plate this afternoon?"
                m.turnStart = Date().addingTimeInterval(-6); m.activity = NotchActivity(symbol: "calendar", text: "Reading your calendar")
            },
            floating("Home, no notch", size: CGSize(width: 680, height: 380)) { m in m.hovering = true },
        ]
        return [("Closed island", closedTiles), ("Open: Home", homeTiles), ("Open: pages and light", pageTiles),
                ("No notch: the floating island", floatTiles)]
    }
}
