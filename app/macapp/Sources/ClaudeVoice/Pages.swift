// Pages — the expanded island's three pages (plans/v6-island.md §5, D5): Home · Agents · Shelf.
//
// Home    NOW · NEXT · LAST and the ask field (Home.swift), with the cards below.
// Agents  every session, grouped Needs you / Working / Done (Claude Code's agent view).
// Shelf   the items kept with `jarvis-do keep` (~/.jarvis/shelf/*.md), newest first.
//
// Switching: a horizontal two-finger scroll over the open island, or a click on a page dot.
// Each switch is a slide with `Motion.interactive` and an `.alignment` haptic. The page resets to Home
// when the island closes. Swipe down on the notch opens it and swipe up closes it (Island.notchDrag).

import SwiftUI

enum IslandPage: Int, CaseIterable, Equatable {
    case home, agents, shelf

    var title: String {
        switch self { case .home: return "Home"; case .agents: return "Agents"; case .shelf: return "Shelf" }
    }
}

extension NotchModel {
    /// Moves one page left (-1) or right (+1), clamped to the ends. Haptic on a real change.
    func turnPage(by d: Int) {
        let all = IslandPage.allCases
        let i = all.firstIndex(of: page) ?? 0
        let j = min(max(i + d, 0), all.count - 1)
        guard j != i else { return }
        go(to: all[j])
    }

    func go(to p: IslandPage) {
        guard p != page else { return }
        jarvisLog("hover: page \(p.title.lowercased())")
        let all = IslandPage.allCases
        pageDelta = (all.firstIndex(of: p) ?? 0) > (all.firstIndex(of: page) ?? 0) ? 1 : -1
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        withAnimation(Motion.interactive) { page = p }
    }
}

/// The page area under the hero line: the active page. (The page dots live in the header, `PageDots`.)
struct IslandPages<Home: View>: View {
    @ObservedObject var model: NotchModel
    /// How tight the sheet is (NotchHUD.content): the Agents and Shelf pages show fewer rows as it grows.
    var level = 0
    @ViewBuilder var home: () -> Home

    var body: some View {
        Group {
            switch model.page {
            case .home:
                home()
            case .agents:
                AgentsPage(model: model, limit: IslandPages.agentRows(level))
            case .shelf:
                ShelfPage(entries: model.galleryShelf, rows: IslandPages.shelfRows(level))
            }
        }
        .id(model.page)
        .transition(slide)
        .onAppear { PageScroll.shared.start(model) }
        .onDisappear { PageScroll.shared.stop() }
    }

    /// Rows each page may show at a given fit level (0 = roomy … 5 = tightest), so the 320 pt sheet never clips a row.
    static func agentRows(_ level: Int) -> Int { [4, 4, 4, 3, 3, 2][min(max(level, 0), 5)] }
    static func shelfRows(_ level: Int) -> Int { [IslandMetrics.shelfRows, IslandMetrics.shelfRows, IslandMetrics.shelfRows, 4, 3, 2][min(max(level, 0), 5)] }

    /// Pages slide in from the side you are moving toward (Reduce Motion: a plain fade).
    private var slide: AnyTransition {
        if Motion.reduce { return .opacity }
        let edge: Edge = model.pageDelta >= 0 ? .trailing : .leading
        return .asymmetric(insertion: .move(edge: edge).combined(with: .opacity),
                           removal: .move(edge: edge == .trailing ? .leading : .trailing).combined(with: .opacity))
    }
}

/// Ids the Home hero and the compact page header share, so the header animates between pages.
enum PageHeaderID { static let mark = "page-mark"; static let title = "page-title" }

extension View {
    /// `matchedGeometryEffect` when a namespace is given, else the view unchanged.
    @ViewBuilder func matched(_ id: String, in ns: Namespace.ID?) -> some View {
        if let ns { matchedGeometryEffect(id: id, in: ns) } else { self }
    }
}

/// Agents and Shelf's one-line header: the eyes mark and "Agents · 4" in `Typo.title`. Home keeps the greeting
/// (the hero row); the two share a namespace, so the mark and the title glide between them.
struct PageHeader: View {
    var page: IslandPage
    var agents: Int
    /// The gallery passes the shelf fixtures; the app reads the folder when the Shelf page opens.
    var shelf: [ShelfEntry]? = nil
    var color: Color
    var ns: Namespace.ID
    @State private var kept = 0

    private var count: Int { page == .agents ? agents : (page == .shelf ? kept : 0) }

    var body: some View {
        HStack(spacing: IslandMetrics.rowGap) {
            Reactor(mode: .idle, color: color, size: IslandMetrics.headerMark, running: false)
                .matched(PageHeaderID.mark, in: ns)
            Text(count > 0 ? "\(page.title) · \(count)" : page.title)
                .typoTitle().lineLimit(1).islandNumber()
                .matched(PageHeaderID.title, in: ns)
            Spacer(minLength: 0)
        }
        .frame(height: IslandMetrics.headerMark)
        .accessibilityElement(children: .combine)
        .task(id: page) { if page == .shelf { kept = shelf?.count ?? ShelfPage.load().count } }
    }
}

/// The page dots, in the header: the current page is a short pill, the others dots. Tap one to go there.
struct PageDots: View {
    @ObservedObject var model: NotchModel

    var body: some View {
        HStack(spacing: IslandMetrics.gap - 2) {
            ForEach(IslandPage.allCases, id: \.self) { p in
                Capsule()
                    .fill(p == model.page ? IslandInk.title : IslandInk.micro)
                    .frame(width: p == model.page ? IslandMetrics.dot * 2.6 : IslandMetrics.dot, height: IslandMetrics.dot)
                    .padding(IslandMetrics.gap / 2)
                    .contentShape(Rectangle())
                    .onTapGesture { model.go(to: p) }
                    .accessibilityLabel(p.title)
            }
        }
        .animation(Motion.interactive, value: model.page)
    }
}

// MARK: - Agents

/// Every session, grouped Needs you / Working / Done, as S3's cards (AgentWatch.swift). The list keeps rows in a
/// stable order and moves a row only when its group changes.
struct AgentsPage: View {
    @ObservedObject var model: NotchModel
    var limit = CardMetrics.maxRows

    var body: some View {
        TimelineView(.everyMinute) { tl in
            AgentCardList(sessions: model.agents.sessions, now: tl.date, sharing: model.sharing, visible: model.visible, limit: limit,
                          onOpen: { AgentWatch.jump(to: $0) },
                          onDismiss: { AgentWatch.dismiss($0, from: model) })
        }
    }
}

// MARK: - Shelf

/// One kept item: `~/.jarvis/shelf/<date>-<slug>.md`. The title is its first heading, else the slug.
struct ShelfEntry: Identifiable, Equatable {
    var id: String { url.path }
    var url: URL
    var title: String
    var when: Date
}

struct ShelfPage: View {
    /// The gallery passes fixtures; the app reads the folder when the page appears.
    var entries: [ShelfEntry]? = nil
    var rows = IslandMetrics.shelfRows
    @State private var loaded: [ShelfEntry] = []

    private static var dir: URL {
        URL(fileURLWithPath: NSString(string: "~/.jarvis/shelf").expandingTildeInPath, isDirectory: true)
    }

    private var shown: [ShelfEntry] { entries ?? loaded }

    var body: some View {
        Group {
            if shown.isEmpty {
                HStack(spacing: IslandMetrics.rowGap) {
                    Image(systemName: "tray").font(.system(size: IslandMetrics.glyph, weight: .semibold, design: .rounded))
                        .foregroundStyle(IslandInk.micro)
                    Text("Nothing kept yet. Drop something on the notch and choose Keep.")
                        .typoMeta().fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, IslandMetrics.rowInset)
                .frame(minHeight: IslandMetrics.rowHeight, alignment: .leading)
                .transition(.islandIn)
            } else {
                VStack(alignment: .leading, spacing: IslandMetrics.gap) {
                    ForEach(Array(shown.prefix(rows).enumerated()), id: \.element.id) { i, e in
                        Button { NSWorkspace.shared.open(e.url) } label: {
                            HStack(spacing: IslandMetrics.rowGap) {
                                Image(systemName: "tray.full.fill")
                                    .font(.system(size: IslandMetrics.glyph, weight: .semibold, design: .rounded))
                                    .foregroundStyle(IslandInk.meta)
                                    .frame(width: IslandMetrics.rowMark, height: IslandMetrics.rowMark)
                                Text(e.title).font(Typo.body).foregroundStyle(IslandInk.title).lineLimit(1)
                                Spacer(minLength: 0)
                                Text(RightEar.ageShort(max(0, Date().timeIntervalSince(e.when)))).typoMeta().lineLimit(1)
                            }
                            .padding(.horizontal, IslandMetrics.rowInset)
                            .frame(height: IslandMetrics.rowHeight)
                            .background(RoundedRectangle(cornerRadius: IslandMetrics.rowRadius, style: .continuous).fill(IslandMetrics.fill1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .transition(.islandIn)
                        .animation(Motion.rowIn(i), value: shown.count)
                    }
                }
            }
        }
        .onAppear { if entries == nil { loaded = Self.load() } }
    }

    /// Newest first. Reads only the first few hundred bytes of each file.
    static func load() -> [ShelfEntry] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return [] }
        return files.filter { $0.pathExtension == "md" }
            .map { url -> ShelfEntry in
                let when = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return ShelfEntry(url: url, title: title(of: url), when: when)
            }
            .sorted { $0.when > $1.when }
    }

    private static func title(of url: URL) -> String {
        if let h = head(url).split(separator: "\n").first(where: { $0.hasPrefix("# ") }) {
            return String(h.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        // Fall back to the slug: "2026-11-24-notes-on-x" → "notes on x".
        var s = url.deletingPathExtension().lastPathComponent
        if let r = s.range(of: #"^\d{4}-\d{2}-\d{2}-"#, options: .regularExpression) { s.removeSubrange(r) }
        return s.replacingOccurrences(of: "-", with: " ")
    }

    private static func head(_ url: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        return String(decoding: h.readData(ofLength: 512), as: UTF8.self)
    }
}

// MARK: - Swipe on the notch

/// Swipe down on the closed notch opens it; swipe up on the open Home sheet closes it (plans §5).
/// `progress` drives the 1 % squeeze and the dimming; `ended` decides.
enum NotchSwipe {
    /// 0…1 while the drag is in the direction that would open (closed) or close (open) the sheet.
    static func progress(_ dy: CGFloat, open: Bool) -> CGFloat {
        let toward = open ? dy < 0 : dy > 0
        return toward ? min(1, abs(dy) / 60) : 0
    }

    static func ended(_ dy: CGFloat, model: NotchModel) {
        guard model.phase == .rest else { return }
        if !model.hovering, dy > 30 {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            withAnimation(Motion.open) { model.hovering = true }
            PeekHost.shared.hover(true)
        } else if model.hovering, !model.pinned, dy < -30 {
            model.page = .home
            withAnimation(Motion.close) { model.hovering = false }
            PeekHost.shared.hover(false)
        }
    }
}

// MARK: - Two-finger horizontal scroll

/// Watches horizontal scrolls while the island is open. One gesture turns one page.
@MainActor
final class PageScroll {
    static let shared = PageScroll()
    private var monitor: Any?
    private weak var model: NotchModel?
    private var acc: CGFloat = 0
    private var fired = false
    private var last: TimeInterval = 0

    func start(_ m: NotchModel) {
        model = m
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            self?.handle(e)
            return e
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        model = nil
        acc = 0; fired = false
    }

    private func handle(_ e: NSEvent) {
        guard let m = model, m.isOpen, m.phase == .rest else { return }
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        // Horizontal only: a vertical scroll belongs to the page's own content.
        guard abs(dx) > abs(dy) * 1.5 else { return }
        // A new gesture starts with .began (trackpad) or after a pause (wheel): reset the count.
        if e.phase == .began || e.phase == .mayBegin || e.timestamp - last > 0.45 {
            acc = 0; fired = false
        }
        last = e.timestamp
        acc += dx
        if !fired, abs(acc) > 36 {
            fired = true
            m.turnPage(by: acc < 0 ? 1 : -1)   // swipe left → the next page
        }
        if e.phase == .ended || e.phase == .cancelled { acc = 0; fired = false }
    }
}
