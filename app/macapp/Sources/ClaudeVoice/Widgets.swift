// Widgets — generative UI for Jarvis. Claude ends an answer with one or more
// fenced blocks:
//
//   ```widget
//   {"type":"timeline","title":"Today","items":[{"time":"11:30","title":"Kiosk iOS","now":true}]}
//   ```
//
// The block is never spoken; it is parsed here and drawn natively in the notch.
// Types: stats, list, timeline, progress, bars, checklist, table, note.

import AppKit
import SwiftUI

// MARK: - Schema (lenient: unknown fields ignored, numbers or strings accepted)

struct FlexString: Codable, Equatable {
    var text: String
    var number: Double?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) {
            number = d
            text = d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(format: "%.2f", d)
        } else if let b = try? c.decode(Bool.self) {
            text = b ? "Yes" : "No"
        } else {
            text = (try? c.decode(String.self)) ?? ""
            number = Double(text.replacingOccurrences(of: ",", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "%$₹€£ ")))
        }
    }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(text) }
}

struct WidgetItem: Codable, Equatable, Identifiable {
    var id = UUID()
    var label: String?, title: String?, subtitle: String?, meta: String?
    var value: FlexString?, delta: String?, tone: String?
    var url: String?, icon: String?, time: String?, note: String?, text: String?
    var now: Bool?, done: Bool?
    var ask: String?        // tap → this follow-up goes to Jarvis (answered on screen)
    var copy: String?       // tap → copied to the clipboard
    var at: String?         // timer target: "HH:mm" today or ISO date-time

    enum CodingKeys: String, CodingKey {
        case label, title, subtitle, meta, value, delta, tone, url, icon, time, note, text, now, done, ask, copy, at
    }
}

struct WidgetAction: Codable, Equatable, Hashable {
    var label: String
    var ask: String?
    var url: String?
    var copy: String?
    var icon: String?
}

/// Where taps on widgets go (set by the notch to "ask Jarvis silently").
enum WidgetHub {
    static var send: (String) -> Void = { _ in }
    static func perform(ask: String?, url: String?, copy: String?) {
        if let a = ask, !a.isEmpty { send(a); return }
        if let c = copy, !c.isEmpty {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string); return
        }
        if let u = url, let url = URL(string: u), ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct JarvisWidget: Codable, Equatable, Identifiable {
    var id = UUID()
    var type: String
    var title: String?
    var subtitle: String?
    var items: [WidgetItem]?
    var columns: [String]?
    var rows: [[FlexString]]?
    var body: String?
    var unit: String?
    var actions: [WidgetAction]?

    enum CodingKeys: String, CodingKey { case type, title, subtitle, items, columns, rows, body, unit, actions }

    static func parse(_ json: String) -> [JarvisWidget] {
        guard let data = json.data(using: .utf8) else { return [] }
        let dec = JSONDecoder()
        if let one = try? dec.decode(JarvisWidget.self, from: data) { return [one].map(\.capped) }
        if let many = try? dec.decode([JarvisWidget].self, from: data) { return many.prefix(3).map(\.capped) }
        return []
    }

    /// Keep the notch tidy whatever the model sends.
    var capped: JarvisWidget {
        var w = self
        w.items = items.map { Array($0.prefix(type == "stats" ? 4 : 8)) }
        w.rows = rows.map { Array($0.prefix(8)).map { Array($0.prefix(5)) } }
        w.columns = columns.map { Array($0.prefix(5)) }
        w.body = body.map { String($0.prefix(1200)) }
        w.actions = actions.map { Array($0.prefix(3)) }
        return w
    }
}

/// Splits streamed text into speakable text and widget blocks.
final class WidgetStreamParser {
    private var buffer = ""
    private var inBlock = false
    private var blockKind = "widget"      // widget | stage
    private var block = ""
    var onText: (String) -> Void = { _ in }
    var onWidgets: ([JarvisWidget]) -> Void = { _ in }
    var onStage: (String) -> Void = { _ in }
    private static let fences = ["```widget", "```stage"]

    func reset() { buffer = ""; inBlock = false; block = ""; blockKind = "widget" }

    private func close(_ raw: String) {
        let body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if blockKind == "stage" { if !body.isEmpty { onStage(body) } }
        else { let ws = JarvisWidget.parse(body); if !ws.isEmpty { onWidgets(ws) } }
    }

    func feed(_ delta: String) {
        buffer += delta
        while true {
            if !inBlock {
                let hits = Self.fences.compactMap { f in buffer.range(of: f).map { (f, $0) } }
                if let (f, r) = hits.min(by: { $0.1.lowerBound < $1.1.lowerBound }) {
                    let before = String(buffer[..<r.lowerBound])
                    if !before.isEmpty { onText(before) }
                    buffer = String(buffer[r.upperBound...])
                    inBlock = true
                    blockKind = f == "```stage" ? "stage" : "widget"
                    block = ""
                    continue
                }
                // Hold back a possible partial fence at the end ("`", "``", "```wid", "```sta").
                var hold = 0
                for fence in Self.fences {
                    for k in stride(from: min(fence.count - 1, buffer.count), through: 1, by: -1)
                        where buffer.hasSuffix(String(fence.prefix(k))) { hold = max(hold, k); break }
                }
                let out = String(buffer.dropLast(hold))
                if !out.isEmpty { onText(out) }
                buffer = String(buffer.suffix(hold))
                return
            } else {
                if let r = buffer.range(of: "```") {
                    block += String(buffer[..<r.lowerBound])
                    buffer = String(buffer[r.upperBound...])
                    inBlock = false
                    close(block)
                    block = ""
                    continue
                }
                // Keep trailing backticks: they may be the start of the closing fence.
                var keep = 0
                while keep < 2, buffer.dropLast(keep).hasSuffix("`") { keep += 1 }
                block += String(buffer.dropLast(keep))
                buffer = String(buffer.suffix(keep))
                return
            }
        }
    }

    /// End of stream: flush any held text; an unterminated block is tried as JSON.
    func finish() {
        if inBlock {
            close(block)
        } else if !buffer.isEmpty, !buffer.allSatisfy({ $0 == "`" }) {
            onText(buffer)
        }
        reset()
    }

    /// Remove widget blocks from a complete reply (for the final text / copy).
    static func strip(_ s: String) -> String {
        s.replacingOccurrences(of: #"```(widget|stage)[\s\S]*?(```|$)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Views

private let wIon = Color(red: 0.42, green: 0.84, blue: 1.0)
private let wMint = Color(red: 0.45, green: 0.90, blue: 0.62)
private let wAmber = Color(red: 1.0, green: 0.74, blue: 0.30)
private let wCoral = Color(red: 1.0, green: 0.45, blue: 0.40)

private func toneColor(_ t: String?) -> Color {
    switch (t ?? "").lowercased() {
    case "good", "up", "ok", "done", "green": return wMint
    case "bad", "down", "risk", "blocked", "red": return wCoral
    case "warn", "warning", "amber", "pending": return wAmber
    default: return wIon
    }
}

private func open(_ u: String?) {
    guard let u, let url = URL(string: u), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
    NSWorkspace.shared.open(url)
}

struct WidgetStack: View {
    var widgets: [JarvisWidget]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(widgets) { WidgetView(widget: $0) }
        }
    }
}

struct WidgetView: View {
    var widget: JarvisWidget

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if widget.title != nil || widget.subtitle != nil {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let t = widget.title {
                        Text(t).font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.82))
                    }
                    if let s = widget.subtitle {
                        Text(s).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.32)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            content
            if let acts = widget.actions, !acts.isEmpty {
                HStack(spacing: 6) {
                    ForEach(acts, id: \.self) { a in ActionPill(action: a) }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.06), lineWidth: 0.5))
        .transition(.opacity.combined(with: .offset(y: 8)))
    }

    @ViewBuilder private var content: some View {
        let items = widget.items ?? []
        switch widget.type.lowercased() {
        case "stats", "metrics", "kpi":
            HStack(alignment: .top, spacing: 8) {
                ForEach(items) { it in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(it.value?.text ?? "—").font(.system(size: 20, weight: .semibold, design: .rounded))
                            .foregroundColor(.white.opacity(0.95)).lineLimit(1).minimumScaleFactor(0.6)
                        Text(it.label ?? it.title ?? "").font(.system(size: 10.5)).foregroundColor(.white.opacity(0.5)).lineLimit(2)
                        if let d = it.delta {
                            Text(d).font(.system(size: 10, weight: .semibold)).foregroundColor(toneColor(it.tone))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .itemTap(it)
                }
            }
        case "choices", "options", "next":
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { it in ChoiceButton(item: it) }
            }
        case "timer", "countdown", "timers":
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { it in TimerRow(item: it).itemTap(it) }
            }
        case "timeline", "agenda", "schedule":
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                    HStack(alignment: .top, spacing: 10) {
                        Text(it.time ?? "").font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundColor(it.now == true ? wIon : .white.opacity(0.45)).frame(width: 40, alignment: .trailing)
                        VStack(spacing: 0) {
                            Circle().fill(it.now == true ? wIon : Color.white.opacity(0.25)).frame(width: 7, height: 7)
                                .shadow(color: it.now == true ? wIon : .clear, radius: 4).padding(.top, 3)
                            if i < items.count - 1 { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1).frame(maxHeight: .infinity) }
                        }
                        .frame(width: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(it.title ?? it.label ?? "").font(.system(size: 12.5, weight: it.now == true ? .semibold : .regular))
                                .foregroundColor(.white.opacity(it.done == true ? 0.4 : 0.9)).lineLimit(1)
                            if let s = it.subtitle { Text(s).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.42)).lineLimit(1) }
                        }
                        .padding(.bottom, 8)
                        Spacer(minLength: 0)
                    }
                    .itemTap(it)
                }
            }
        case "progress":
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { it in
                    let v = min(1, max(0, (it.value?.number ?? 0) > 1 ? (it.value?.number ?? 0) / 100 : (it.value?.number ?? 0)))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(it.label ?? it.title ?? "").font(.system(size: 11.5)).foregroundColor(.white.opacity(0.8)).lineLimit(1)
                            Spacer()
                            Text(it.note ?? "\(Int(v * 100))%").font(.system(size: 10.5).monospacedDigit()).foregroundColor(.white.opacity(0.45))
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule().fill(toneColor(it.tone)).frame(width: max(4, g.size.width * v))
                            }
                        }
                        .frame(height: 5)
                    }
                    .itemTap(it)
                }
            }
        case "bars", "chart":
            let maxV = max(1, items.compactMap { $0.value?.number }.max() ?? 1)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(items) { it in
                    let v = (it.value?.number ?? 0) / maxV
                    HStack(spacing: 8) {
                        Text(it.label ?? it.title ?? "").font(.system(size: 11)).foregroundColor(.white.opacity(0.65))
                            .frame(width: 92, alignment: .leading).lineLimit(1)
                        GeometryReader { g in
                            RoundedRectangle(cornerRadius: 3).fill(toneColor(it.tone).opacity(0.85))
                                .frame(width: max(3, g.size.width * v))
                        }
                        .frame(height: 10)
                        Text((it.value?.text ?? "") + (widget.unit.map { " " + $0 } ?? ""))
                            .font(.system(size: 10.5).monospacedDigit()).foregroundColor(.white.opacity(0.55))
                            .frame(width: 54, alignment: .trailing).lineLimit(1)
                    }
                    .itemTap(it)
                }
            }
        case "checklist", "todo", "tasks":
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { it in ChecklistRow(item: it) }
            }
        case "table":
            let cols = widget.columns ?? []
            VStack(alignment: .leading, spacing: 0) {
                if !cols.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(cols.enumerated()), id: \.offset) { _, c in
                            Text(c).font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.45)).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.bottom, 5)
                }
                ForEach(Array((widget.rows ?? []).enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 6) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell.text).font(.system(size: 11.5)).foregroundColor(.white.opacity(0.82))
                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 4)
                    .overlay(Rectangle().fill(Color.white.opacity(0.06)).frame(height: 0.5), alignment: .top)
                }
            }
        case "note", "text", "quote":
            Text(widget.body ?? items.compactMap { $0.text }.joined(separator: "\n"))
                .font(.system(size: 12)).lineSpacing(2).foregroundColor(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        default: // "list", "links", "people", anything unknown
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { it in ListRow(item: it) }
            }
        }
    }
}

private struct ListRow: View {
    var item: WidgetItem
    @State private var hover = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: item.icon ?? (item.url != nil ? "link" : "smallcircle.filled.circle"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(toneColor(item.tone))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(toneColor(item.tone).opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title ?? item.label ?? item.text ?? "").font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.9)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let s = item.subtitle { Text(s).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.45)).lineLimit(1) }
            }
            Spacer(minLength: 4)
            if let m = item.meta ?? item.value?.text {
                Text(m).font(.system(size: 10.5, weight: .medium)).foregroundColor(toneColor(item.tone).opacity(0.9))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(toneColor(item.tone).opacity(0.12))).lineLimit(1)
            }
            if item.url != nil || item.ask != nil {
                Image(systemName: item.ask != nil ? "arrow.turn.down.right" : "arrow.up.right")
                    .font(.system(size: 9, weight: .bold)).foregroundColor(wIon.opacity(hover ? 0.9 : 0.5))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hover && (item.url != nil || item.ask != nil) ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { WidgetHub.perform(ask: item.ask, url: item.url, copy: item.copy) }
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(item.url != nil || item.ask != nil || item.copy != nil ? .isButton : [])
        .accessibilityHint(item.ask != nil ? "Asks Jarvis about this" : item.url != nil ? "Opens the link" : "")
    }
}


// MARK: - Interactive pieces

/// Makes an item tappable when it carries an ask, link or copy: hover lights it,
/// a trailing glyph says what will happen, a tap does it.
private struct ItemTap: ViewModifier {
    var item: WidgetItem
    @State private var hover = false
    private var actionable: Bool { item.ask != nil || item.url != nil || item.copy != nil }
    private var glyph: String {
        item.ask != nil ? "arrow.turn.down.right" : (item.copy != nil ? "doc.on.doc" : "arrow.up.right")
    }

    func body(content: Content) -> some View {
        if actionable {
            content
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(hover ? 0.07 : 0)))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: glyph).font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(wIon.opacity(hover ? 0.95 : 0.0)).padding(5)
                }
                .contentShape(Rectangle())
                .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
                .onTapGesture { WidgetHub.perform(ask: item.ask, url: item.url, copy: item.copy) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(item.ask != nil ? "Asks Jarvis about this" : item.copy != nil ? "Copies it" : "Opens the link")
                .padding(.horizontal, -6)
        } else {
            content
        }
    }
}

extension View {
    fileprivate func itemTap(_ item: WidgetItem) -> some View { modifier(ItemTap(item: item)) }
}

/// A next step Jarvis offers: one tap continues the conversation.
private struct ChoiceButton: View {
    var item: WidgetItem
    @State private var hover = false

    var body: some View {
        Button { WidgetHub.perform(ask: item.ask ?? item.title ?? item.label, url: item.url, copy: item.copy) } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon ?? "sparkle")
                    .font(.system(size: 11, weight: .semibold)).foregroundColor(toneColor(item.tone))
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(toneColor(item.tone).opacity(0.14)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title ?? item.label ?? "").font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if let s = item.subtitle {
                        Text(s).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.45)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(wIon.opacity(hover ? 1 : 0.4))
                    .offset(x: hover ? 2 : 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(hover ? 0.09 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(wIon.opacity(hover ? 0.35 : 0.08), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

private struct ActionPill: View {
    var action: WidgetAction
    @State private var hover = false
    @State private var done = false

    var body: some View {
        Button {
            WidgetHub.perform(ask: action.ask, url: action.url, copy: action.copy)
            if action.copy != nil {
                withAnimation { done = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation { done = false } }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: done ? "checkmark" : (action.icon ?? (action.ask != nil ? "arrow.turn.down.right"
                                                                       : action.copy != nil ? "doc.on.doc" : "arrow.up.right")))
                    .font(.system(size: 9.5, weight: .bold))
                Text(done ? "Copied" : action.label).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            }
            .foregroundColor(hover ? .black : wIon)
            .padding(.horizontal, 9).padding(.vertical, 4.5)
            .background(Capsule().fill(hover ? wIon : wIon.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

/// Tick items off locally (handy for a plan Jarvis just drafted).
private struct ChecklistRow: View {
    var item: WidgetItem
    @State private var done: Bool?

    var body: some View {
        let isDone = done ?? (item.done == true)
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13)).foregroundColor(isDone ? wMint : .white.opacity(0.35))
            Text(item.text ?? item.title ?? item.label ?? "").font(.system(size: 12))
                .foregroundColor(.white.opacity(isDone ? 0.45 : 0.85))
                .strikethrough(isDone, color: .white.opacity(0.3))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { done = !isDone }
        }
    }
}

/// Live countdown to a time today ("16:30") or an ISO date.
private struct TimerRow: View {
    var item: WidgetItem

    private var target: Date? {
        guard let a = item.at ?? item.time else { return nil }
        if let d = ISO8601DateFormatter().date(from: a) { return d }
        let parts = a.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date())
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.icon ?? "timer").font(.system(size: 12, weight: .semibold)).foregroundColor(toneColor(item.tone))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title ?? item.label ?? "").font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white.opacity(0.9)).lineLimit(1)
                if let s = item.subtitle { Text(s).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.45)).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if let t = target {
                TimelineView(.periodic(from: .now, by: 1)) { tl in
                    let left = Int(t.timeIntervalSince(tl.date))
                    Text(left <= 0 ? "now" : left >= 3600 ? "\(left / 3600)h \(left % 3600 / 60)m"
                         : String(format: "%d:%02d", left / 60, left % 60))
                        .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundColor(left <= 300 ? wAmber : wIon)
                }
            }
        }
    }
}
