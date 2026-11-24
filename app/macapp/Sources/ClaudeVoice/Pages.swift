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

/// The page area under the hero line: the dots, then the active page.
struct IslandPages<Home: View>: View {
    @ObservedObject var model: NotchModel
    @ViewBuilder var home: () -> Home

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 0)
                PageDots(model: model)
            }
            Group {
                switch model.page {
                case .home:
                    home()
                case .agents:
                    AgentsPage(model: model)
                case .shelf:
                    ShelfPage()
                }
            }
            .id(model.page)
            .transition(slide)
        }
        .onAppear { PageScroll.shared.start(model) }
        .onDisappear { PageScroll.shared.stop() }
    }

    /// Pages slide in from the side you are moving toward (Reduce Motion: a plain fade).
    private var slide: AnyTransition {
        if Motion.reduce { return .opacity }
        let edge: Edge = model.pageDelta >= 0 ? .trailing : .leading
        return .asymmetric(insertion: .move(edge: edge).combined(with: .opacity),
                           removal: .move(edge: edge == .trailing ? .leading : .trailing).combined(with: .opacity))
    }
}

struct PageDots: View {
    @ObservedObject var model: NotchModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(IslandPage.allCases, id: \.self) { p in
                Circle()
                    .fill(Color.white.opacity(p == model.page ? 0.9 : 0.25))
                    .frame(width: 5, height: 5)
                    .padding(4)
                    .contentShape(Rectangle())
                    .onTapGesture { model.go(to: p) }
                    .accessibilityLabel(p.title)
            }
        }
        .animation(Motion.interactive, value: model.page)
    }
}

// MARK: - Agents

struct AgentsPage: View {
    @ObservedObject var model: NotchModel

    var body: some View {
        let all = AgentRows.ordered(model.agents.sessions)
        if all.isEmpty {
            Text("No agents running.")
                .font(.system(size: 12.5)).foregroundColor(.white.opacity(0.55))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                group("Needs you", all.filter { $0.needsYou })
                group("Working", all.filter { $0.state == .working })
                group("Done", all.filter { !$0.needsYou && $0.state != .working })
            }
        }
    }

    @ViewBuilder private func group(_ title: String, _ items: [AgentSession]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(title.uppercased())  \(items.count)")
                    .font(.system(size: 10, weight: .semibold)).tracking(0.6)
                    .foregroundColor(.white.opacity(0.42))
                    .contentTransition(.numericText())
                ForEach(items.prefix(4)) { s in
                    AgentNowRow(session: s)
                }
            }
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
    @State private var entries: [ShelfEntry] = []

    private static var dir: URL {
        URL(fileURLWithPath: NSString(string: "~/.jarvis/shelf").expandingTildeInPath, isDirectory: true)
    }

    var body: some View {
        Group {
            if entries.isEmpty {
                Text("Nothing kept yet. Drop something on the notch and choose Keep.")
                    .font(.system(size: 12.5)).foregroundColor(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(entries.prefix(6)) { e in
                        HStack(spacing: 8) {
                            Image(systemName: "tray.full.fill").font(.system(size: 10.5))
                                .foregroundColor(.white.opacity(0.45)).frame(width: 14)
                            Text(e.title).font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.88)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { NSWorkspace.shared.open(e.url) }
                    }
                }
            }
        }
        .onAppear { entries = Self.load() }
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
