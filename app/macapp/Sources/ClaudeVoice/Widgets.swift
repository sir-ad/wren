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

    enum CodingKeys: String, CodingKey {
        case label, title, subtitle, meta, value, delta, tone, url, icon, time, note, text, now, done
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

    enum CodingKeys: String, CodingKey { case type, title, subtitle, items, columns, rows, body, unit }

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
        return w
    }
}

/// Splits streamed text into speakable text and widget blocks.
final class WidgetStreamParser {
    private var buffer = ""
    private var inBlock = false
    private var block = ""
    var onText: (String) -> Void = { _ in }
    var onWidgets: ([JarvisWidget]) -> Void = { _ in }

    func reset() { buffer = ""; inBlock = false; block = "" }

    func feed(_ delta: String) {
        buffer += delta
        while true {
            if !inBlock {
                if let r = buffer.range(of: "```widget") {
                    let before = String(buffer[..<r.lowerBound])
                    if !before.isEmpty { onText(before) }
                    buffer = String(buffer[r.upperBound...])
                    inBlock = true
                    block = ""
                    continue
                }
                // Hold back a possible partial fence at the end ("`", "``", "```wid").
                let fence = "```widget"
                var hold = 0
                for k in stride(from: min(fence.count - 1, buffer.count), through: 1, by: -1)
                    where buffer.hasSuffix(String(fence.prefix(k))) { hold = k; break }
                let out = String(buffer.dropLast(hold))
                if !out.isEmpty { onText(out) }
                buffer = String(buffer.suffix(hold))
                return
            } else {
                if let r = buffer.range(of: "```") {
                    block += String(buffer[..<r.lowerBound])
                    buffer = String(buffer[r.upperBound...])
                    inBlock = false
                    let ws = JarvisWidget.parse(block.trimmingCharacters(in: .whitespacesAndNewlines))
                    if !ws.isEmpty { onWidgets(ws) }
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
            let ws = JarvisWidget.parse(block.trimmingCharacters(in: .whitespacesAndNewlines))
            if !ws.isEmpty { onWidgets(ws) }
        } else if !buffer.isEmpty, !buffer.allSatisfy({ $0 == "`" }) {
            onText(buffer)
        }
        reset()
    }

    /// Remove widget blocks from a complete reply (for the final text / copy).
    static func strip(_ s: String) -> String {
        s.replacingOccurrences(of: #"```widget[\s\S]*?(```|$)"#, with: "", options: .regularExpression)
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
                        Text(t.uppercased()).font(.system(size: 9.5, weight: .bold)).tracking(1.1)
                            .foregroundColor(.white.opacity(0.42))
                    }
                    if let s = widget.subtitle {
                        Text(s).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.32)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            content
        }
        .padding(12)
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
                }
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
                    .contentShape(Rectangle())
                    .onTapGesture { open(it.url) }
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
                }
            }
        case "checklist", "todo", "tasks":
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { it in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: it.done == true ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 12)).foregroundColor(it.done == true ? wMint : .white.opacity(0.35))
                        Text(it.text ?? it.title ?? it.label ?? "").font(.system(size: 12))
                            .foregroundColor(.white.opacity(it.done == true ? 0.45 : 0.85))
                            .strikethrough(it.done == true, color: .white.opacity(0.3))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
            }
        case "table":
            let cols = widget.columns ?? []
            VStack(alignment: .leading, spacing: 0) {
                if !cols.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(cols.enumerated()), id: \.offset) { _, c in
                            Text(c.uppercased()).font(.system(size: 9, weight: .bold)).tracking(0.8)
                                .foregroundColor(.white.opacity(0.38)).frame(maxWidth: .infinity, alignment: .leading)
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
                    .foregroundColor(.white.opacity(0.9)).lineLimit(1)
                if let s = item.subtitle { Text(s).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.45)).lineLimit(1) }
            }
            Spacer(minLength: 4)
            if let m = item.meta ?? item.value?.text {
                Text(m).font(.system(size: 10.5, weight: .medium)).foregroundColor(toneColor(item.tone).opacity(0.9))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(toneColor(item.tone).opacity(0.12))).lineLimit(1)
            }
            if item.url != nil {
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold)).foregroundColor(.white.opacity(hover ? 0.7 : 0.3))
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hover && item.url != nil ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { open(item.url) }
        .onHover { hover = $0 }
    }
}
