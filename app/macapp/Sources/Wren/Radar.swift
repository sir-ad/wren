// Radar — ambient work signals (from `wren-radar`: Teams, mail and a weekly market pulse).
//
// • RadarStore reads ~/.wren/state/radar.json (written by the background job) whenever it changes.
// • Surfaces: the Radar board in ⌥⌘J (lanes, actions per card), a small ion dot on the notch for new
//   signals, a one-line hint for a HIGH-priority signal at a natural breakpoint (shared budget),
//   and context chips when the window you're in mentions a competitor or customer on the radar.
// • Every action is explicit: Deep-dive / Draft reply / Compare ask Wren; Open opens the thread;
//   Snooze and Dismiss go back to wren-radar (dismissals teach it to show fewer of that kind).

import AppKit
import SwiftUI

struct RadarItem: Identifiable, Equatable {
    var id: String
    var lane: String, kind: String, title: String, detail: String
    var who: String, customer: String, competitor: String, module: String
    var quote: String, source: String, url: String
    var when: Date
    var high: Bool
    var status: String

    var symbol: String {
        switch lane {
        case "market": return "scope"
        case "customers": return "person.2.wave.2.fill"
        case "waiting": return "hourglass"
        default: return "checkmark.seal"
        }
    }
    var tint: Color {
        switch lane {
        case "market": return Color(red: 0.62, green: 0.55, blue: 1.0)
        case "customers": return Color(red: 1.0, green: 0.62, blue: 0.42)
        case "waiting": return Color(red: 1.0, green: 0.78, blue: 0.35)
        default: return Color(red: 0.45, green: 0.86, blue: 0.62)
        }
    }
    var meta: String {
        let who = [competitor, customer, who].first { !$0.isEmpty } ?? ""
        let mins = Int(Date().timeIntervalSince(when) / 60)
        let age = mins < 60 ? "\(max(1, mins))m" : mins < 1440 ? "\(mins / 60)h" : "\(mins / 1440)d"
        return [who, source, age].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var deepDive: String {
        "From my radar (\(source)): \(title). \(detail)" + (quote.isEmpty ? "" : " Quote: \"\(quote)\".")
            + (url.isEmpty ? "" : " Link: \(url).") + " Give me the context in two sentences and the one thing I should do."
    }
    var draftReply: String {
        "Draft a reply to \(who.isEmpty ? "them" : who) about: \(title)." + (url.isEmpty ? "" : " The thread is \(url).")
            + " Prepare it as a draft for me to approve; don't send."
    }
    var compare: String {
        "How does \(WorkProfile.company.isEmpty ? "our product" : WorkProfile.company) compare with \(competitor.isEmpty ? "this competitor" : competitor) on this: \(title)? "
            + "Use ~/.wren/knowledge/competitors.md and the product knowledge base (wren-kb). A crisp battle-card answer, "
            + "with a table widget: where we're ahead, where we're behind, what to say to a customer."
    }
}

final class RadarStore: ObservableObject {
    static let shared = RadarStore()
    static let path = NSString(string: "~/.wren/state/radar.json").expandingTildeInPath
    static let lanes: [(key: String, label: String)] = [("market", "Market"), ("customers", "Customers"),
                                                          ("waiting", "Waiting on you"), ("decisions", "Decisions")]

    @Published private(set) var items: [RadarItem] = []
    @Published var selectedLane = ""

    /// Gestures: swipe through the lanes.
    func shiftLane(_ dir: Int) {
        let keys = Self.lanes.map(\.key)
        let cur = keys.firstIndex(of: selectedLane.isEmpty ? (keys.first { !lane($0).isEmpty } ?? keys[0]) : selectedLane) ?? 0
        withAnimation(Motion.state) { selectedLane = keys[(cur + dir + keys.count) % keys.count] }
    }
    private var mtime: Date?
    private var timer: Timer?
    private var hinted: Set<String> = []

    var allowed: () -> Bool = { false }
    var showHint: (NotchHint) -> Void = { _ in }

    var newCount: Int { items.filter { $0.status == "new" }.count }
    func lane(_ key: String) -> [RadarItem] { items.filter { $0.lane == key } }

    func start() {
        reload()
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.reload() }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self?.breakpoint() }
        }
    }

    func reload(force: Bool = false) {
        let a = try? FileManager.default.attributesOfItem(atPath: Self.path)
        let m = a?[.modificationDate] as? Date
        guard force || m != mtime else { return }
        mtime = m
        guard let d = FileManager.default.contents(atPath: Self.path),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let raw = j["items"] as? [[String: Any]] else { return }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        func date(_ s: Any?) -> Date? {
            guard let s = s as? String else { return nil }
            return iso.date(from: s) ?? isoPlain.date(from: s)
        }
        let now = Date()
        let parsed: [RadarItem] = raw.compactMap { r in
            let status = r["status"] as? String ?? "new"
            if status == "dismissed" || status == "resolved" { return nil }
            if status == "snoozed", let until = date(r["snooze_until"]), until > now { return nil }
            func s(_ k: String) -> String { r[k] as? String ?? "" }
            guard !s("id").isEmpty, !s("title").isEmpty else { return nil }
            // Freshness at display time too: market news older than 35 days, or anything older than
            // 21 days elsewhere, is history, not radar. Undated market items aren't shown.
            let when = date(r["when"])
            if s("lane") == "market" { guard let w = when, now.timeIntervalSince(w) < 35 * 86400 else { return nil } }
            else if let w = when ?? date(r["first_seen"]), now.timeIntervalSince(w) > 21 * 86400 { return nil }
            return RadarItem(id: s("id"), lane: s("lane"), kind: s("kind"), title: s("title"), detail: s("detail"),
                             who: s("who"), customer: s("customer"), competitor: s("competitor"), module: s("module"),
                             quote: s("quote"), source: s("source"), url: s("url"),
                             when: date(r["when"]) ?? date(r["first_seen"]) ?? now,
                             high: s("priority") == "high", status: status == "snoozed" ? "seen" : status)
        }
        let sorted = parsed.sorted { ($0.high ? 1 : 0, $0.when) > ($1.high ? 1 : 0, $1.when) }
        if Thread.isMainThread { withAnimation(Motion.state) { items = sorted } }
        else { DispatchQueue.main.async { withAnimation(Motion.state) { self.items = sorted } } }
    }

    // MARK: Actions (optimistic, then the CLI persists)

    func dismiss(_ it: RadarItem) { remove(it); cli(["dismiss", it.id]) }
    func snooze(_ it: RadarItem, hours: Int = 24) { remove(it); cli(["snooze", it.id, String(hours)]) }
    func markSeen() {
        guard newCount > 0 else { return }
        items = items.map { var x = $0; x.status = "seen"; return x }
        cli(["seen"])
    }

    private func remove(_ it: RadarItem) { withAnimation(Motion.state) { items.removeAll { $0.id == it.id } } }

    private func cli(_ args: [String]) {
        let bin = NSString(string: "~/.local/bin/wren-radar").expandingTildeInPath
        DispatchQueue.global(qos: .utility).async {
            _ = runProcess(bin, args, timeout: 10)
            DispatchQueue.main.async { self.reload(force: true) }
        }
    }

    // MARK: Ambient delivery

    /// A HIGH-priority new signal, once, at an app switch (shared budget; never in calls/shares/writing).
    private func breakpoint() {
        guard allowed(), AmbientBudget.allows(minutes: 20),
              let it = items.first(where: { $0.high && $0.status == "new" && !hinted.contains($0.id) }) else { return }
        hinted.insert(it.id)
        AmbientBudget.spend()
        wrenLog("radar: hint \(it.id)")
        showHint(NotchHint(key: "radar:" + it.id, symbol: it.symbol, text: it.title, ask: it.deepDive))
    }

    /// The window you're in mentions a competitor or customer that's on the radar.
    func contextHint(for title: String) -> NotchHint? {
        let t = " " + title.lowercased() + " "
        for it in items {
            for name in [it.competitor, it.customer] where name.count >= 4 {
                let n = name.lowercased()
                guard t.range(of: "\\b" + NSRegularExpression.escapedPattern(for: n) + "\\b",
                              options: .regularExpression) != nil else { continue }
                return NotchHint(key: "radar-ctx:" + it.id, symbol: it.symbol,
                                 text: "Radar · \(name): \(it.title)", ask: it.deepDive)
            }
        }
        return nil
    }
}

// MARK: - The board (⌥⌘J)

struct RadarBoard: View {
    @ObservedObject var store = RadarStore.shared
    var accent: Color
    var onAsk: (String) -> Void
    /// false: drawn as a plain section (Focus HUD's rail), without its own card.
    var boxed = true
    private var current: String {
        if !store.selectedLane.isEmpty { return store.selectedLane }
        return RadarStore.lanes.first { !store.lane($0.key).isEmpty }?.key ?? "market"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Rectangle().fill(accent).frame(width: 10, height: 1.5)
                Text("Radar").font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.85))
                Spacer(minLength: 8)
                ForEach(RadarStore.lanes, id: \.key) { l in
                    let n = store.lane(l.key).count
                    Button { withAnimation(Motion.state) { store.selectedLane = l.key } } label: {
                        HStack(spacing: 4) {
                            Text(l.label).font(.system(size: 11, weight: .semibold))
                            if n > 0 { Text("\(n)").font(.system(size: 10, weight: .bold).monospacedDigit()).opacity(0.7) }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .foregroundColor(current == l.key ? .black : .white.opacity(n > 0 ? 0.75 : 0.35))
                        .background(Capsule().fill(current == l.key ? Color.white.opacity(0.88) : Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }
            }
            let rows = store.lane(current)
            if rows.isEmpty {
                Text(current == "market" ? "No competitor moves picked up yet. The weekly pulse runs on Mondays."
                                         : "Nothing here right now.")
                    .font(.system(size: 13)).foregroundColor(.white.opacity(0.5))
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 8) {
                    ForEach(rows.prefix(5)) { it in RadarRow(item: it, onAsk: onAsk) }
                    if rows.count > 5 {
                        Button { onAsk("Walk me through everything on my radar's \(current) lane, most important first.") } label: {
                            Text("\(rows.count - 5) more · ask Wren to walk you through them")
                                .font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(boxed ? 18 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(boxed ? 0.05 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(boxed ? 0.08 : 0), lineWidth: 0.6))
    }
}

struct RadarRow: View {
    var item: RadarItem
    var onAsk: (String) -> Void
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(item.tint.opacity(0.16))
                Image(systemName: item.symbol).font(.system(size: 11, weight: .semibold)).foregroundColor(item.tint)
            }
            .frame(width: 26, height: 26)
            .overlay(alignment: .topTrailing) {
                if item.status == "new" { Circle().fill(Color(red: 0.42, green: 0.84, blue: 1.0)).frame(width: 6, height: 6).offset(x: 2, y: -2) }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if item.high {
                        Text("High").font(.system(size: 10, weight: .bold)).foregroundColor(.black)
                            .padding(.horizontal, 4).padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(red: 1.0, green: 0.55, blue: 0.45)))
                    }
                    Text(item.title).font(.system(size: 13, weight: .medium)).foregroundColor(.white.opacity(0.92))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                if hover, !item.quote.isEmpty {
                    Text("“\(item.quote)”").font(.system(size: 11.5).italic()).foregroundColor(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(item.meta).font(.system(size: 10.5, weight: .medium)).foregroundColor(.white.opacity(0.42))
                if hover { actions.padding(.top, 3).transition(.opacity) }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hover ? 0.07 : 0.03)))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .onTapGesture { onAsk(item.deepDive) }
    }

    private var actions: some View {
        HStack(spacing: 6) {
            RadarAction(icon: "sparkle", label: "Deep-dive") { onAsk(item.deepDive) }
            if !item.url.isEmpty {
                RadarAction(icon: "arrow.up.right", label: "Open") {
                    if let u = URL(string: item.url) { NSWorkspace.shared.open(u) }
                }
            }
            if item.lane == "waiting" || item.lane == "customers" {
                RadarAction(icon: "square.and.pencil", label: "Draft reply") { onAsk(item.draftReply) }
            }
            if item.lane == "market" {
                RadarAction(icon: "chart.bar.xaxis", label: "Compare") { onAsk(item.compare) }
            }
            RadarAction(icon: "moon.zzz", label: "Tomorrow") { RadarStore.shared.snooze(item) }
            RadarAction(icon: "xmark", label: "Not useful") { RadarStore.shared.dismiss(item) }
        }
    }
}

private struct RadarAction: View {
    var icon: String
    var label: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 9.5, weight: .bold))
                Text(label).font(.system(size: 10.5, weight: .semibold))
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .foregroundColor(.white.opacity(hover ? 0.95 : 0.7))
            .background(Capsule().fill(Color.white.opacity(hover ? 0.16 : 0.08)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// A small ion dot with a count on the closed notch: new signals waiting (hover the notch, or ⌥⌘J).
struct RadarDot: View {
    @ObservedObject var store = RadarStore.shared
    var body: some View {
        if store.newCount > 0 {
            HStack(spacing: 3) {
                Circle().fill(Color(red: 0.42, green: 0.84, blue: 1.0)).frame(width: 5, height: 5)
                Text("\(store.newCount)").font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundColor(Color(red: 0.42, green: 0.84, blue: 1.0))
            }
            .help("New on your radar · ⌥⌘J")
            .transition(.opacity)
        }
    }
}
