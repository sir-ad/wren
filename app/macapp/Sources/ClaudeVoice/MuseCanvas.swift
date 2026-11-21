// MuseCanvas — Muse's thinking canvas.
//
// The map is a radar: each domain owns a sector (geopolitics, AI, economy, startups, history, society, science)
// and time runs outward in rings (roots → now → next → far), so where an idea sits says what it is before you
// read it. Ideas are short floating labels; the sentence behind each appears on hover and the detail on click,
// so the canvas never turns into a wall of text. Shapes the model found in your argument get their own views:
// a flywheel, a timeline, tensions, a 2×2 matrix. A node can branch out into three sharper sub-ideas, or be
// inserted into your draft at the cursor.

import AppKit
import SwiftUI

enum MuseStyle {
    static let ion = Color(red: 0.42, green: 0.84, blue: 1.0)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.30)
    static let red = Color(red: 1.0, green: 0.45, blue: 0.42)

    static func color(_ domain: String) -> Color {
        switch domain {
        case "geopolitics": return Color(red: 0.45, green: 0.90, blue: 0.62)
        case "ai": return ion
        case "economics": return Color(red: 0.72, green: 0.60, blue: 1.0)
        case "startups": return Color(red: 1.0, green: 0.52, blue: 0.78)
        case "history": return Color(red: 1.0, green: 0.74, blue: 0.36)
        case "science": return Color(red: 0.82, green: 0.94, blue: 0.42)
        default: return Color(red: 1.0, green: 0.62, blue: 0.46)     // society
        }
    }

    static func name(_ domain: String) -> String {
        switch domain {
        case "ai": return "AI & TECH"
        case "economics": return "ECONOMY"
        default: return domain.uppercased()
        }
    }

    static func ring(_ horizon: String) -> CGFloat {
        switch horizon {
        case "past": return 0.34
        case "next": return 0.70
        case "far": return 0.88
        default: return 0.52
        }
    }

    static let horizons: [(key: String, name: String)] = [("past", "ROOTS"), ("now", "NOW"), ("next", "NEXT · 1–5 YRS"), ("far", "FAR · 5+ YRS")]
}

// MARK: - The panel

struct MuseView: View {
    static let size = CGSize(width: 640, height: 620)
    @ObservedObject var model: MuseModel
    var onExpand: () -> Void
    var onCollapse: () -> Void
    var onClose: () -> Void
    var onDeeper: (MuseNode) -> Void
    var onBranch: (MuseNode) -> Void = { _ in }
    var onInsert: (String) -> Void = { _ in }
    var onCopy: (String) -> Void = { _ in }
    @State private var pulse = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.expanded { canvas.transition(.opacity.combined(with: .scale(scale: 0.2, anchor: .topLeading))) }
            else { dot }
        }
        .onHover { h in model.pointer(h) }
    }

    // The dot: pulses while thinking; when ideas are ready, a ring of small domain-coloured sparks.
    private var dot: some View {
        ZStack {
            Circle().fill(MuseStyle.ion.opacity(0.16)).frame(width: 28, height: 28).scaleEffect(pulse ? 1.25 : 0.88)
            if model.state == .ready {
                ForEach(Array(Set(model.nodes.map(\.lens)).sorted().enumerated()), id: \.element) { i, d in
                    let n = max(1, Set(model.nodes.map(\.lens)).count)
                    let a = Double(i) / Double(n) * 2 * .pi - .pi / 2
                    Circle().fill(MuseStyle.color(d)).frame(width: 4, height: 4)
                        .offset(x: CGFloat(cos(a)) * 13, y: CGFloat(sin(a)) * 13)
                }
            }
            Circle().fill(MuseStyle.ion).frame(width: 9, height: 9).shadow(color: MuseStyle.ion, radius: 6)
        }
        .frame(width: 40, height: 40)
        .onAppear { withAnimation(.easeInOut(duration: model.state == .thinking ? 0.7 : 1.6).repeatForever(autoreverses: true)) { pulse = true } }
        .help(model.state == .ready ? "Ideas for what you're writing" : "Thinking about what you're writing…")
        .onTapGesture { if model.state == .ready { onExpand() } }
    }

    private var tabs: [(key: String, name: String, symbol: String)] {
        var t: [(String, String, String)] = [("map", "Map", "scope")]
        let names = ["flywheel": ("Flywheel", "arrow.triangle.2.circlepath"), "timeline": ("Timeline", "calendar.day.timeline.left"),
                     "tension": ("Tensions", "arrow.left.and.right"), "matrix": ("Matrix", "square.grid.2x2")]
        for k in ["flywheel", "timeline", "tension", "matrix"] where model.structures.contains(where: { $0.type == k }) {
            t.append((k, names[k]!.0, names[k]!.1))
        }
        return t
    }

    private var canvas: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Header: where the piece is going
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("MUSE").font(.system(size: 9.5, weight: .heavy)).tracking(3.5).foregroundColor(MuseStyle.ion)
                    Text(model.heading.isEmpty ? "Reading your draft…" : model.heading)
                        .font(.system(size: 15, weight: .semibold)).foregroundColor(.white.opacity(0.94)).lineLimit(2)
                }
                Spacer()
                if model.state == .thinking || model.expanding != nil { ProgressView().controlSize(.small).tint(MuseStyle.ion) }
                Button(action: onCollapse) { Image(systemName: "chevron.up.circle").font(.system(size: 13)).foregroundColor(.white.opacity(0.5)) }
                    .buttonStyle(.plain).help("Back to the dot")
                Button(action: onClose) { Image(systemName: "xmark.circle").font(.system(size: 13)).foregroundColor(.white.opacity(0.5)) }
                    .buttonStyle(.plain).help("Close")
            }
            // Views
            HStack(spacing: 6) {
                ForEach(tabs, id: \.key) { t in
                    let on = model.tab == t.key
                    Button { withAnimation(.easeOut(duration: 0.2)) { model.tab = t.key; model.selected = nil } } label: {
                        HStack(spacing: 4) {
                            Image(systemName: t.symbol).font(.system(size: 9.5, weight: .semibold))
                            Text(t.name).font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .foregroundColor(on ? .black.opacity(0.85) : .white.opacity(0.7))
                        .background(Capsule().fill(on ? MuseStyle.ion : Color.white.opacity(0.07)))
                    }.buttonStyle(.plain)
                }
                Spacer()
                Text("\(model.nodes.count) ideas · \(Set(model.nodes.map(\.lens)).count) domains")
                    .font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.35))
            }
            // The view itself
            Group {
                switch model.tab {
                case "flywheel": MuseFlywheelView(items: model.structures.filter { $0.type == "flywheel" })
                case "timeline": MuseTimelineView(items: model.structures.filter { $0.type == "timeline" })
                case "tension": MuseTensionView(items: model.structures.filter { $0.type == "tension" })
                case "matrix": MuseMatrixView(items: model.structures.filter { $0.type == "matrix" })
                default:
                    VStack(spacing: 6) {
                        domainChips
                        MuseRadar(model: model)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            detail.frame(height: 112, alignment: .top)
            Text("Hover for the gist · click for detail · your draft goes to Claude Haiku (turn Muse off in the menu)")
                .font(.system(size: 9)).foregroundColor(.white.opacity(0.28))
        }
        .padding(15)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(HoloBackdrop(accent: MuseStyle.ion))
    }

    private var domainChips: some View {
        let present = Muse.domains.filter { d in model.nodes.contains { $0.lens == d } }
        return HStack(spacing: 5) {
            ForEach(present, id: \.self) { d in
                let hidden = model.hiddenDomains.contains(d)
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { if hidden { model.hiddenDomains.remove(d) } else { model.hiddenDomains.insert(d) } }
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(MuseStyle.color(d)).frame(width: 6, height: 6)
                        Text(MuseStyle.name(d)).font(.system(size: 8.5, weight: .bold)).tracking(0.8)
                    }
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .foregroundColor(.white.opacity(hidden ? 0.3 : 0.75))
                    .background(Capsule().stroke(MuseStyle.color(d).opacity(hidden ? 0.15 : 0.45), lineWidth: 1))
                    .opacity(hidden ? 0.5 : 1)
                }.buttonStyle(.plain).help(hidden ? "Show \(MuseStyle.name(d).lowercased())" : "Hide \(MuseStyle.name(d).lowercased())")
            }
            Spacer()
        }
    }

    @ViewBuilder private var detail: some View {
        if model.tab == "map", let id = model.selected, let n = model.nodes.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle().fill(MuseStyle.color(n.lens)).frame(width: 7, height: 7)
                    if !n.value.isEmpty { Text(n.value).font(.system(size: 13, weight: .heavy)).foregroundColor(MuseStyle.color(n.lens)) }
                    Text(n.label).font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
                    Text("\(MuseStyle.name(n.lens)) · \(MuseStyle.horizons.first { $0.key == n.horizon }?.name ?? "")\(n.kind == "counter" ? " · COUNTERPOINT" : n.kind == "thread" ? " · YOUR THREAD" : "")")
                        .font(.system(size: 8.5, weight: .bold)).tracking(0.8).foregroundColor(MuseStyle.color(n.lens).opacity(0.75))
                    Spacer()
                }
                Text(n.insight).font(.system(size: 12.5)).foregroundColor(.white.opacity(0.9)).fixedSize(horizontal: false, vertical: true).lineLimit(2)
                if !n.why.isEmpty { Text(n.why).font(.system(size: 11).italic()).foregroundColor(.white.opacity(0.5)).lineLimit(1) }
                HStack(spacing: 12) {
                    Text(n.known ? n.source : "General knowledge · check before you cite")
                        .font(.system(size: 10)).foregroundColor(n.known ? .white.opacity(0.45) : MuseStyle.amber.opacity(0.8)).lineLimit(1)
                    Spacer()
                    action("Branch out", "point.3.connected.trianglepath.dotted", disabled: model.expanding != nil || model.nodes.contains { $0.parent == n.id }) { onBranch(n) }
                    action("Insert", "text.insert") { onInsert(n.value.isEmpty ? n.insight : "\(n.insight) (\(n.known ? n.source : n.value))") }
                    action("Copy", "doc.on.doc") { onCopy("\(n.label): \(n.insight)") }
                    action("Sources", "magnifyingglass") { onDeeper(n) }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
        } else if model.tab != "map", let s = model.structures.first(where: { $0.type == model.tab }) {
            VStack(alignment: .leading, spacing: 6) {
                Text(s.title).font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.9))
                Text(s.text.hasPrefix(s.title + ": ") ? String(s.text.dropFirst(s.title.count + 2)) : s.text)
                    .font(.system(size: 11.5)).foregroundColor(.white.opacity(0.55)).lineLimit(2)
                HStack { Spacer(); action("Insert", "text.insert") { onInsert(s.text) }; action("Copy", "doc.on.doc") { onCopy(s.text) } }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
        } else if !model.question.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("A QUESTION TO PUSH IT FURTHER").font(.system(size: 8.5, weight: .bold)).tracking(1.2).foregroundColor(MuseStyle.ion.opacity(0.7))
                Text("\u{201C}\(model.question)\u{201D}").font(.custom("New York", size: 14).italic()).foregroundColor(.white.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true).lineLimit(3)
                HStack { Spacer(); action("Insert", "text.insert") { onInsert(model.question) } }
            }
            .padding(.horizontal, 4)
        }
    }

    private func action(_ title: String, _ symbol: String, disabled: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 3) { Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)); Text(title).font(.system(size: 11, weight: .semibold)) }
                .foregroundColor(disabled ? .white.opacity(0.25) : MuseStyle.ion)
        }.buttonStyle(.plain).disabled(disabled)
    }
}

// MARK: - The radar map

struct MuseRadar: View {
    @ObservedObject var model: MuseModel
    @State private var hover: String?
    @State private var appeared = false

    private var visible: [MuseNode] { model.nodes.filter { !model.hiddenDomains.contains($0.lens) } }
    private var sectors: [String] { Muse.domains.filter { d in model.nodes.contains { $0.lens == d } } }

    private func angle(_ domain: String) -> Double {
        let s = sectors, i = Double(s.firstIndex(of: domain) ?? 0)
        return -Double.pi / 2 + (i + 0.5) * 2 * .pi / Double(max(1, s.count))
    }

    /// Where every node sits: sector by domain, ring by horizon, branches just outside their parent.
    private func layout(_ size: CGSize) -> [String: CGPoint] {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let ry = size.height / 2 - 14, rx = min(size.width / 2 - 70, ry * 1.45)
        let sector = 2 * Double.pi / Double(max(1, sectors.count))
        var polar: [String: (a: Double, r: CGFloat)] = [:]
        let tops = model.nodes.filter { $0.parent == nil }
        let groups = Dictionary(grouping: tops) { "\($0.lens)|\($0.horizon)" }
        for (_, g) in groups {
            for (k, n) in g.enumerated() {
                let spread = sector * 0.62
                let off = g.count == 1 ? 0 : (Double(k) / Double(g.count - 1) - 0.5) * spread
                polar[n.id] = (angle(n.lens) + off, MuseStyle.ring(n.horizon))
            }
        }
        for n in model.nodes where n.parent != nil {
            guard let p = polar[n.parent!] else { continue }
            let sibs = model.nodes.filter { $0.parent == n.parent }
            let k = Double(sibs.firstIndex(of: n) ?? 0)
            polar[n.id] = (p.a + (k - Double(sibs.count - 1) / 2) * 0.32, min(1.0, p.r + 0.2))
        }
        // Keep labels from overlapping: relax label boxes apart (a value adds a line), then keep them in bounds.
        var pts = polar.mapValues { CGPoint(x: c.x + CGFloat(cos($0.a)) * rx * $0.r, y: c.y + CGFloat(sin($0.a)) * ry * $0.r) }
        let ids = pts.keys.sorted()
        func box(_ id: String) -> CGSize {
            guard let n = model.nodes.first(where: { $0.id == id }) else { return CGSize(width: 100, height: 40) }
            let lines: CGFloat = n.label.count > 16 ? 2 : 1
            return CGSize(width: min(108, CGFloat(max(n.label.count, n.value.count)) * 6.4 + 14), height: 16 + lines * 13 + (n.value.isEmpty ? 0 : 4))
        }
        let boxes = Dictionary(uniqueKeysWithValues: ids.map { ($0, box($0)) })
        let core = CGRect(x: c.x - 30, y: c.y - 30, width: 60, height: 60)
        for _ in 0..<40 {
            var moved = false
            for i in 0..<ids.count {
                for j in (i + 1)..<max(i + 1, ids.count) {
                    guard var a = pts[ids[i]], var b = pts[ids[j]], let ba = boxes[ids[i]], let bb = boxes[ids[j]] else { continue }
                    let ox = (ba.width + bb.width) / 2 + 6 - abs(b.x - a.x)
                    let oy = (ba.height + bb.height) / 2 + 4 - abs(b.y - a.y)
                    guard ox > 0, oy > 0 else { continue }
                    moved = true
                    if oy < ox {   // separate along the cheaper axis
                        let d = (b.y >= a.y ? 1 : -1) * oy / 2
                        a.y -= d; b.y += d
                    } else {
                        let d = (b.x >= a.x ? 1 : -1) * ox / 2
                        a.x -= d; b.x += d
                    }
                    pts[ids[i]] = a; pts[ids[j]] = b
                }
            }
            for id in ids {   // stay off the thesis core and inside the canvas
                guard var p = pts[id], let bx = boxes[id] else { continue }
                if core.insetBy(dx: -bx.width / 2, dy: -bx.height / 2).contains(p) { p.y += p.y >= c.y ? 6 : -6; moved = true }
                p.x = min(max(p.x, bx.width / 2 + 2), size.width - bx.width / 2 - 2)
                p.y = min(max(p.y, bx.height / 2 + 2), size.height - bx.height / 2 - 2)
                pts[id] = p
            }
            if !moved { break }
        }
        return pts
    }

    var body: some View {
        GeometryReader { g in
            let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let ry = g.size.height / 2 - 14, rx = min(g.size.width / 2 - 70, ry * 1.45)
            let pos = layout(g.size)
            let focus = hover ?? model.selected
            ZStack {
                // Rings, sectors, a slow sweep.
                TimelineView(.animation(minimumInterval: 1 / 30, paused: Muse.rendering)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, _ in
                        for h in MuseStyle.horizons {
                            let r = MuseStyle.ring(h.key)
                            let rect = CGRect(x: c.x - rx * r, y: c.y - ry * r, width: rx * r * 2, height: ry * r * 2)
                            ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(h.key == "now" ? 0.11 : 0.06)),
                                       style: StrokeStyle(lineWidth: 0.8, dash: h.key == "past" ? [2, 4] : []))
                        }
                        let n = max(1, sectors.count)
                        if n > 1 {
                            for i in 0..<n {
                                let a = -Double.pi / 2 + Double(i) * 2 * .pi / Double(n)
                                var p = Path(); p.move(to: CGPoint(x: c.x + CGFloat(cos(a)) * rx * 0.2, y: c.y + CGFloat(sin(a)) * ry * 0.2))
                                p.addLine(to: CGPoint(x: c.x + CGFloat(cos(a)) * rx, y: c.y + CGFloat(sin(a)) * ry))
                                ctx.stroke(p, with: .color(.white.opacity(0.05)), lineWidth: 0.8)
                            }
                        }
                        if !Muse.rendering {
                            let a = (t * 0.35).truncatingRemainder(dividingBy: 2 * .pi)
                            var beam = Path(); beam.move(to: c)
                            for k in 0...12 {
                                let b = a - Double(k) * 0.03
                                beam.addLine(to: CGPoint(x: c.x + CGFloat(cos(b)) * rx, y: c.y + CGFloat(sin(b)) * ry))
                            }
                            beam.closeSubpath()
                            ctx.fill(beam, with: .color(MuseStyle.ion.opacity(0.05)))
                        }
                        // Links: curved, brighter when they cross domains or touch what you're looking at.
                        for e in model.edges {
                            guard let a = pos[e.0], let b = pos[e.1],
                                  let na = model.nodes.first(where: { $0.id == e.0 }), let nb = model.nodes.first(where: { $0.id == e.1 }),
                                  !model.hiddenDomains.contains(na.lens), !model.hiddenDomains.contains(nb.lens) else { continue }
                            let lit = focus == e.0 || focus == e.1
                            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                            let ctl = CGPoint(x: mid.x + (c.x - mid.x) * 0.35, y: mid.y + (c.y - mid.y) * 0.35)
                            var p = Path(); p.move(to: a); p.addQuadCurve(to: b, control: ctl)
                            let cross = na.lens != nb.lens
                            ctx.stroke(p, with: .color((lit ? MuseStyle.ion : .white).opacity(appeared ? (lit ? 0.7 : cross ? 0.2 : 0.1) : 0)),
                                       style: StrokeStyle(lineWidth: lit ? 1.4 : 0.8, dash: cross ? [] : [3, 3]))
                        }
                    }
                }
                // Ring names, down the top spoke.
                ForEach(MuseStyle.horizons, id: \.key) { h in
                    Text(h.name).font(.system(size: 7.5, weight: .bold)).tracking(1.2).foregroundColor(.white.opacity(0.22))
                        .position(x: c.x, y: c.y - ry * MuseStyle.ring(h.key) + 7)
                }
                // Domain names at the rim.
                ForEach(sectors, id: \.self) { d in
                    let a = angle(d)
                    Text(MuseStyle.name(d)).font(.system(size: 8.5, weight: .heavy)).tracking(1.4)
                        .foregroundColor(MuseStyle.color(d).opacity(model.hiddenDomains.contains(d) ? 0.15 : 0.55))
                        .position(x: c.x + CGFloat(cos(a)) * (rx + 30), y: c.y + CGFloat(sin(a)) * (ry + 6))
                }
                // The thesis core.
                ZStack {
                    Circle().fill(MuseStyle.ion.opacity(0.14)).frame(width: 44, height: 44)
                    Circle().stroke(MuseStyle.ion.opacity(0.6), lineWidth: 1).frame(width: 44, height: 44)
                    Image(systemName: "sparkles").font(.system(size: 13)).foregroundColor(.white.opacity(0.85))
                }
                .position(c)
                // Relation labels for what's in focus.
                ForEach(Array(model.edges.enumerated()), id: \.offset) { _, e in
                    if let f = hover, (e.0 == f || e.1 == f), !e.2.isEmpty, let a = pos[e.0], let b = pos[e.1] {
                        Text(e.2).font(.system(size: 9, weight: .medium).italic()).foregroundColor(MuseStyle.ion.opacity(0.9))
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .position(x: (a.x + b.x) / 2 + (c.x - (a.x + b.x) / 2) * 0.18, y: (a.y + b.y) / 2 + (c.y - (a.y + b.y) / 2) * 0.18)
                    }
                }
                // The ideas, floating.
                TimelineView(.animation(minimumInterval: 1 / 20, paused: Muse.rendering)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    ZStack {
                        ForEach(Array(visible.enumerated()), id: \.element.id) { i, n in
                            let p = pos[n.id] ?? c
                            let bob = Muse.rendering ? 0 : CGFloat(sin(t * 0.9 + Double(i) * 1.7)) * 2.2
                            // Hover and tap go on the label itself, before it's positioned: after .position the
                            // view's frame is the whole canvas, so every idea "hovered" everywhere at once.
                            MuseNodeLabel(node: n, on: focus == n.id, dim: focus != nil && focus != n.id && !related(n.id, focus!),
                                          branching: model.expanding == n.id)
                                .padding(4).contentShape(Rectangle())
                                .onHover { h in
                                    if h { hover = n.id } else if hover == n.id { hover = nil }
                                    if h { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
                                }
                                .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { model.selected = model.selected == n.id ? nil : n.id } }
                                // The hovered idea holds still; the rest drift.
                                .offset(y: hover == n.id ? 0 : bob)
                                .position(x: appeared ? p.x : c.x, y: appeared ? p.y : c.y)
                                .opacity(appeared ? 1 : 0)
                        }
                    }
                }
                // The gist, for what's under the pointer.
                if let h = hover, let n = model.nodes.first(where: { $0.id == h }), let p = pos[h], model.selected != h {
                    Text(n.insight).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.9))
                        .frame(width: 210, alignment: .leading).lineLimit(3)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.78)))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(MuseStyle.color(n.lens).opacity(0.4), lineWidth: 0.8))
                        .position(x: min(max(p.x, 118), g.size.width - 118), y: p.y > c.y ? p.y - 48 : p.y + 48)
                        .allowsHitTesting(false)
                }
            }
            // A click on empty space lets go of the selected idea (an idea's own tap wins over this).
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { model.selected = nil } }
            .onHover { if !$0 { hover = nil } }
            .animation(.spring(response: 0.6, dampingFraction: 0.82), value: appeared)
            .animation(.spring(response: 0.5, dampingFraction: 0.8), value: model.nodes.count)
            .animation(.easeOut(duration: 0.2), value: model.hiddenDomains)
        }
        .onAppear { appeared = Muse.rendering; DispatchQueue.main.async { appeared = true } }
    }

    private func related(_ a: String, _ b: String) -> Bool {
        model.edges.contains { ($0.0 == a && $0.1 == b) || ($0.0 == b && $0.1 == a) }
    }
}

/// One idea on the map: a glowing mark (shape by kind) and a short floating label.
struct MuseNodeLabel: View {
    let node: MuseNode
    let on: Bool
    let dim: Bool
    let branching: Bool
    @State private var spin = false

    var body: some View {
        let col = MuseStyle.color(node.lens)
        VStack(spacing: 2) {
            if !node.value.isEmpty {
                Text(node.value).font(.system(size: on ? 13 : 11.5, weight: .heavy)).foregroundColor(col)
                    .lineLimit(1).fixedSize()
            } else {
                mark(col)
            }
            Text(node.label)
                .font(.system(size: node.parent == nil ? 10.5 : 9.5, weight: on ? .semibold : .medium))
                .foregroundColor(.white.opacity(on ? 1 : node.parent == nil ? 0.82 : 0.65))
                .multilineTextAlignment(.center).frame(maxWidth: 104).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !node.known && node.kind == "data" {
                Text("CHECK").font(.system(size: 7, weight: .heavy)).tracking(0.8).foregroundColor(MuseStyle.amber.opacity(0.75))
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(on ? 0.45 : 0.0001)))
        .opacity(dim ? 0.3 : 1)
        .scaleEffect(on ? 1.06 : 1)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func mark(_ col: Color) -> some View {
        let s: CGFloat = on ? 12 : node.parent == nil ? 9 : 7
        ZStack {
            switch node.kind {
            case "counter":
                Image(systemName: "bolt.fill").font(.system(size: s)).foregroundColor(MuseStyle.red).shadow(color: MuseStyle.red, radius: 4)
            case "question":
                Image(systemName: "questionmark.circle.fill").font(.system(size: s + 2)).foregroundColor(col)
            case "thread":
                Circle().stroke(col, lineWidth: 1.6).frame(width: s + 3, height: s + 3)
                Circle().fill(col).frame(width: 3, height: 3)
            default:
                Circle().fill(col).frame(width: s, height: s).shadow(color: col.opacity(0.9), radius: on ? 8 : 4)
            }
            if branching {
                Circle().trim(from: 0, to: 0.7).stroke(MuseStyle.ion, lineWidth: 1.2).frame(width: s + 9, height: s + 9)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .onAppear { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spin = true } }
            }
        }
        .frame(height: 15)
    }
}

// MARK: - Flywheel: a reinforcing loop

struct MuseFlywheelView: View {
    let items: [MuseStructure]
    @State private var index = 0

    var body: some View {
        let f = items[min(index, max(0, items.count - 1))]
        VStack(spacing: 4) {
            if items.count > 1 { picker }
            GeometryReader { g in
                let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
                let r = min(g.size.width * 0.32, g.size.height * 0.36)
                let n = f.steps.count
                TimelineView(.animation(minimumInterval: 1 / 30, paused: Muse.rendering)) { tl in
                    let t = Muse.rendering ? 0.6 : tl.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, _ in
                        // The wheel, with arrowheads between steps.
                        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                                   with: .color(MuseStyle.ion.opacity(0.18)), lineWidth: 1.2)
                        for i in 0..<n {
                            let a0 = -Double.pi / 2 + Double(i) * 2 * .pi / Double(n)
                            let a1 = a0 + 2 * .pi / Double(n)
                            var arc = Path()
                            arc.addArc(center: c, radius: r, startAngle: .radians(a0 + 0.22), endAngle: .radians(a1 - 0.22), clockwise: false)
                            ctx.stroke(arc, with: .color(MuseStyle.ion.opacity(0.55)), lineWidth: 2)
                            let tip = a1 - 0.22
                            let p = CGPoint(x: c.x + CGFloat(cos(tip)) * r, y: c.y + CGFloat(sin(tip)) * r)
                            let dir = tip + .pi / 2
                            var head = Path()
                            head.move(to: CGPoint(x: p.x + CGFloat(cos(dir)) * 7, y: p.y + CGFloat(sin(dir)) * 7))
                            head.addLine(to: CGPoint(x: p.x + CGFloat(cos(dir + 2.5)) * 7, y: p.y + CGFloat(sin(dir + 2.5)) * 7))
                            head.addLine(to: CGPoint(x: p.x + CGFloat(cos(dir - 2.5)) * 7, y: p.y + CGFloat(sin(dir - 2.5)) * 7))
                            head.closeSubpath()
                            ctx.fill(head, with: .color(MuseStyle.ion.opacity(0.75)))
                        }
                        // Momentum: a bright spark running round the loop.
                        let a = (t * 0.8).truncatingRemainder(dividingBy: 2 * .pi) - .pi / 2
                        let s = CGPoint(x: c.x + CGFloat(cos(a)) * r, y: c.y + CGFloat(sin(a)) * r)
                        ctx.fill(Path(ellipseIn: CGRect(x: s.x - 4, y: s.y - 4, width: 8, height: 8)), with: .color(.white.opacity(0.9)))
                        ctx.fill(Path(ellipseIn: CGRect(x: s.x - 10, y: s.y - 10, width: 20, height: 20)), with: .color(MuseStyle.ion.opacity(0.18)))
                    }
                }
                Text(f.title).font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.85))
                    .multilineTextAlignment(.center).frame(width: r * 1.2).position(c)
                ForEach(Array(f.steps.enumerated()), id: \.offset) { i, step in
                    let a = -Double.pi / 2 + Double(i) * 2 * .pi / Double(n)
                    let out: CGFloat = 1.0 + 54 / r
                    VStack(spacing: 2) {
                        Text("\(i + 1)").font(.system(size: 9, weight: .heavy)).foregroundColor(.black.opacity(0.8))
                            .frame(width: 16, height: 16).background(Circle().fill(MuseStyle.ion))
                        Text(step).font(.system(size: 10.5, weight: .medium)).foregroundColor(.white.opacity(0.88))
                            .multilineTextAlignment(.center).frame(width: 118).lineLimit(3)
                    }
                    .position(x: c.x + CGFloat(cos(a)) * r * out * 1.08, y: c.y + CGFloat(sin(a)) * r * out * 0.92)
                }
            }
        }
    }

    private var picker: some View {
        HStack(spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, s in
                Button(s.title) { index = i }.buttonStyle(.plain).font(.system(size: 10, weight: .semibold))
                    .foregroundColor(i == index ? MuseStyle.ion : .white.opacity(0.4))
            }
        }
    }
}

// MARK: - Timeline

struct MuseTimelineView: View {
    let items: [MuseStructure]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer(minLength: 0)
            ForEach(items) { s in
                VStack(alignment: .leading, spacing: 8) {
                    Text(s.title.uppercased()).font(.system(size: 9, weight: .heavy)).tracking(1.3).foregroundColor(MuseStyle.amber.opacity(0.8))
                    GeometryReader { g in
                        let n = s.events.count
                        let step = (g.size.width - 40) / CGFloat(max(1, n - 1))
                        let y = g.size.height / 2
                        ZStack {
                            Path { p in p.move(to: CGPoint(x: 20, y: y)); p.addLine(to: CGPoint(x: g.size.width - 20, y: y)) }
                                .stroke(LinearGradient(colors: [MuseStyle.amber.opacity(0.6), MuseStyle.ion.opacity(0.6)], startPoint: .leading, endPoint: .trailing), lineWidth: 1.5)
                            ForEach(Array(s.events.enumerated()), id: \.offset) { i, e in
                                let x = 20 + CGFloat(i) * step
                                let up = i % 2 == 0
                                Circle().fill(Color.white).frame(width: 7, height: 7).shadow(color: MuseStyle.ion, radius: 4).position(x: x, y: y)
                                VStack(spacing: 2) {
                                    Text(e.when).font(.system(size: 11, weight: .heavy)).foregroundColor(MuseStyle.ion)
                                    Text(e.what).font(.system(size: 10)).foregroundColor(.white.opacity(0.8))
                                        .multilineTextAlignment(.center).frame(width: min(120, step + 30)).lineLimit(3)
                                }
                                .position(x: min(max(x, 55), g.size.width - 55), y: up ? y - 38 : y + 38)
                            }
                        }
                    }
                    .frame(height: items.count > 1 ? 130 : 190)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Tensions: two forces pulling apart

struct MuseTensionView: View {
    let items: [MuseStructure]
    @State private var pull = false

    var body: some View {
        VStack(spacing: 26) {
            Spacer(minLength: 0)
            ForEach(items) { s in
                VStack(spacing: 8) {
                    Text(s.title.uppercased()).font(.system(size: 9, weight: .heavy)).tracking(1.3).foregroundColor(.white.opacity(0.45))
                    HStack(spacing: 10) {
                        pole(s.left, MuseStyle.ion, leading: true)
                        ZStack {
                            Capsule().fill(LinearGradient(colors: [MuseStyle.ion.opacity(0.7), .white.opacity(0.15), MuseStyle.red.opacity(0.7)],
                                                          startPoint: .leading, endPoint: .trailing)).frame(height: 3)
                            Circle().fill(Color.white).frame(width: 10, height: 10).shadow(color: .white, radius: 5)
                                .offset(x: pull ? 14 : -14)
                        }
                        pole(s.right, MuseStyle.red, leading: false)
                    }
                    if !s.note.isEmpty {
                        Text(s.note).font(.system(size: 11).italic()).foregroundColor(.white.opacity(0.6))
                            .multilineTextAlignment(.center).frame(maxWidth: 480)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .onAppear { if !Muse.rendering { withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { pull = true } } }
    }

    private func pole(_ text: String, _ col: Color, leading: Bool) -> some View {
        Text(text).font(.system(size: 13.5, weight: .semibold)).foregroundColor(.white.opacity(0.92))
            .multilineTextAlignment(leading ? .trailing : .leading)
            .frame(width: 175, alignment: leading ? .trailing : .leading)
            .padding(.horizontal, 10).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 9).fill(col.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(col.opacity(0.45), lineWidth: 1))
    }
}

// MARK: - Matrix: options on two axes

struct MuseMatrixView: View {
    let items: [MuseStructure]

    var body: some View {
        let m = items[0]
        VStack(alignment: .leading, spacing: 6) {
            Text(m.title.uppercased()).font(.system(size: 9, weight: .heavy)).tracking(1.3).foregroundColor(.white.opacity(0.45))
            GeometryReader { g in
                let side = min(g.size.width - 60, g.size.height - 30)
                let o = CGPoint(x: (g.size.width - side) / 2 + 10, y: 4)
                ZStack(alignment: .topLeading) {
                    Path { p in
                        p.addRect(CGRect(x: o.x, y: o.y, width: side, height: side))
                        p.move(to: CGPoint(x: o.x + side / 2, y: o.y)); p.addLine(to: CGPoint(x: o.x + side / 2, y: o.y + side))
                        p.move(to: CGPoint(x: o.x, y: o.y + side / 2)); p.addLine(to: CGPoint(x: o.x + side, y: o.y + side / 2))
                    }.stroke(Color.white.opacity(0.12), lineWidth: 0.8)
                    Rectangle().fill(MuseStyle.ion.opacity(0.05)).frame(width: side / 2, height: side / 2).offset(x: o.x + side / 2, y: o.y)
                    Text(m.xAxis + "  →").font(.system(size: 9.5, weight: .semibold)).foregroundColor(.white.opacity(0.5))
                        .position(x: o.x + side / 2, y: o.y + side + 13)
                    Text(m.yAxis + "  →").font(.system(size: 9.5, weight: .semibold)).foregroundColor(.white.opacity(0.5))
                        .rotationEffect(.degrees(-90)).position(x: o.x - 14, y: o.y + side / 2)
                    ForEach(Array(m.items.enumerated()), id: \.offset) { i, it in
                        let col = MuseStyle.color(Muse.domains[i % Muse.domains.count])
                        VStack(spacing: 2) {
                            Circle().fill(col).frame(width: 9, height: 9).shadow(color: col, radius: 5)
                            Text(it.label).font(.system(size: 10, weight: .medium)).foregroundColor(.white.opacity(0.88))
                                .multilineTextAlignment(.center).frame(width: 96).lineLimit(2)
                        }
                        .position(x: o.x + CGFloat(it.x) * side, y: o.y + CGFloat(1 - it.y) * side)
                    }
                }
            }
        }
    }
}

// MARK: - Teaser: a few ideas drifting beside the dot

struct MuseTeaser: View {
    @ObservedObject var model: MuseModel

    /// Three that pull you in: a number, the counterpoint, then something from another domain.
    static func picks(_ nodes: [MuseNode]) -> [MuseNode] {
        let tops = nodes.filter { $0.parent == nil }
        var out: [MuseNode] = []
        for want in ["data", "counter", "thread"] { if let n = tops.first(where: { $0.kind == want }) { out.append(n) } }
        for n in tops where out.count < 3 && !out.contains(n) && !out.contains(where: { $0.lens == n.lens }) { out.append(n) }
        for n in tops where out.count < 3 && !out.contains(n) { out.append(n) }
        return Array(out.prefix(3))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !model.teaser)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let picks = Self.picks(model.nodes)
            ZStack(alignment: .topLeading) {
                ForEach(Array(picks.enumerated()), id: \.element.id) { i, n in
                    let phase = t * 0.5 + Double(i) * 2.1
                    HStack(spacing: 5) {
                        Circle().fill(MuseStyle.color(n.lens)).frame(width: 5, height: 5).shadow(color: MuseStyle.color(n.lens), radius: 3)
                        Text(n.value.isEmpty ? n.label : "\(n.value) · \(n.label)").font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.85)).lineLimit(1).fixedSize()
                    }
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .offset(x: CGFloat(sin(phase)) * 4 + CGFloat(i) * 6, y: CGFloat(i) * 28 + CGFloat(cos(phase * 0.8)) * 2.5)
                    .opacity(0.55 + 0.4 * (0.5 + 0.5 * sin(phase * 0.7)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(6)
        }
    }
}
