// MuseBloom — the parts of Muse you see first: a small living mark at the end of your cursor, and the bloom
// it opens into.
//
// The mark sits just past the caret while you write. It breathes when Muse is only with you, spins while it
// thinks, and grows short coloured ray stubs (one per idea, in its domain colour) once ideas are ready. It
// never takes focus, and while you type it lets every click through. Drag it anywhere (it keeps that spot for
// the app), right-click it for options.
//
// Click it and it blooms: rays draw out of the mark one after another, each ending in one idea: a number
// shown large, a two-to-four-word label. Headlines connected to the draft come in as grey rays with the outlet
// named. Hover a ray for the sentence behind it, click it for the detail and actions (branch out, insert,
// copy, sources). Empty space between the rays lets clicks through to your text. The full canvas (radar,
// flywheel, timeline, tensions, matrix) is one button away.

import AppKit
import SwiftUI

// MARK: - Things the bloom shows

/// A headline from today's news that connects to the draft (from `wren-news`, ~/.wren/state/news.json).
struct MuseNews: Identifiable, Equatable {
    var id: String { url }
    var line: String
    var sources: [String]
    var url: String
    var time: Date
    var link: String                 // how it connects to the draft, in the model's words

    var outlets: String { sources.prefix(2).joined(separator: ", ") + (sources.count > 2 ? " +\(sources.count - 2)" : "") }
    var age: String {
        let h = Int(Date().timeIntervalSince(time) / 3600)
        return h < 1 ? "just now" : h < 48 ? "\(h)h ago" : "\(h / 24)d ago"
    }
    var dict: [String: Any] { ["line": line, "sources": sources, "url": url, "time": time.timeIntervalSince1970, "link": link] }
    static func from(_ d: [String: Any]) -> MuseNews? {
        guard let line = d["line"] as? String, let url = d["url"] as? String else { return nil }
        return MuseNews(line: line, sources: d["sources"] as? [String] ?? [], url: url,
                        time: (d["time"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date(), link: d["link"] as? String ?? "")
    }
}

/// An earlier set of ideas (another draft, or this one before it moved on), kept to reuse.
struct MuseSession: Identifiable {
    var id: String { "\(when.timeIntervalSince1970)" }
    var title: String
    var thesis: String
    var nodes: [MuseNode]
    var news: [MuseNews]
    var when: Date

    var ago: String {
        let m = Int(Date().timeIntervalSince(when) / 60)
        return m < 60 ? "\(max(1, m)) min ago" : m < 48 * 60 ? "\(m / 60)h ago" : "\(m / 1440)d ago"
    }
}

/// What a ray is for, which decides its colour and where it sits in the fan: things to fix in your draft,
/// the strongest pushback, evidence, ideas to take it further, and the news.
enum MuseGroup: Int, CaseIterable {
    case draft, push, evidence, ideas, news

    static func of(_ n: MuseNode) -> MuseGroup {
        switch n.kind {
        case "critic", "question": return .draft
        case "counter": return .push
        case "data": return .evidence
        default: return n.known && !n.value.isEmpty ? .evidence : .ideas
        }
    }
    var name: String { ["Your draft", "Push back", "Evidence", "Ideas", "News"][rawValue] }
    var color: Color {
        switch self {
        case .draft: return MuseStyle.amber
        case .push: return MuseStyle.red
        case .evidence: return Color(red: 0.36, green: 0.88, blue: 0.78)
        case .ideas: return Color(red: 0.70, green: 0.62, blue: 1.0)
        case .news: return MuseStyle.newsGrey
        }
    }
}

/// One ray: an idea, a branch of an idea, or a headline.
struct BloomItem: Identifiable {
    let id: String
    var node: MuseNode?
    var news: MuseNews?
    var compact = false              // a crowded bloom: smaller type so more rays fit
    var parent: String? { node?.parent }
    var group: MuseGroup { node.map(MuseGroup.of) ?? .news }
    var color: Color { group.color }

    var box: CGSize {
        if let n = news { return CGSize(width: compact ? 140 : 156, height: n.line.count > 30 ? (compact ? 48 : 52) : 40) }
        guard let n = node else { return CGSize(width: 100, height: 30) }
        let small = n.parent != nil || compact
        let ch: CGFloat = small ? 6.0 : 6.6
        let chars = CGFloat(max(n.label.count, Int(Double(n.value.count) * (compact ? 1.45 : 1.7))))
        let w = min(n.parent != nil ? 120 : compact ? 132 : 150, max(64, chars * ch + 28))
        let lines = min(3, ceil(CGFloat(n.label.count) * ch / (w - 28)))
        return CGSize(width: w, height: 12 + lines * (small ? 13 : 14) + (n.value.isEmpty ? 0 : compact ? 20 : 24))
    }
}

extension MuseStyle {
    static let newsGrey = Color(red: 0.80, green: 0.83, blue: 0.88)
}

// MARK: - Layout: a fan of rays out of the mark

enum BloomLayout {
    static let size = CGSize(width: 600, height: 590)
    static let headerSize = CGSize(width: 344, height: 66)
    static let detailSize = CGSize(width: 344, height: 142)

    /// The header (thesis and controls) sits on the side the fan starts from, above the mark unless the mark
    /// is near the top; the detail card takes the other end.
    static func header(size: CGSize, anchor: CGPoint, left: Bool) -> CGRect {
        let x = left ? size.width - headerSize.width - 8 : 8
        let top = anchor.y >= 96
        return CGRect(x: x, y: top ? 8 : size.height - headerSize.height - 8, width: headerSize.width, height: headerSize.height)
    }

    static func detail(size: CGSize, anchor: CGPoint, left: Bool) -> CGRect {
        let h = header(size: size, anchor: anchor, left: left)
        let top = anchor.y >= 96
        let y = top ? size.height - detailSize.height - 8 : h.minY - detailSize.height - 8
        return CGRect(x: h.minX, y: y, width: detailSize.width, height: detailSize.height)
    }

    /// The band the rays may use, between the header and the detail card.
    static func band(size: CGSize, anchor: CGPoint, left: Bool) -> (top: CGFloat, bottom: CGFloat) {
        let h = header(size: size, anchor: anchor, left: left), d = detail(size: size, anchor: anchor, left: left)
        return anchor.y >= 96 ? (h.maxY + 6, d.minY - 6) : (6, d.minY - 6)
    }

    /// Where the mark sits in the panel when there's room: the middle of the band, near the edge it fans from.
    static func rest(left: Bool) -> CGPoint {
        let b = band(size: size, anchor: CGPoint(x: 0, y: size.height / 2), left: left)
        return CGPoint(x: left ? size.width - 26 : 26, y: (b.top + b.bottom) / 2)
    }

    /// Tilt the fan towards the room: down when the mark is high in its band, up when it's low.
    static func tilt(anchor: CGPoint, left: Bool) -> Double {
        let b = band(size: size, anchor: anchor, left: left)
        let mid = (b.top + b.bottom) / 2, half = max(60, (b.bottom - b.top) / 2)
        return Double(max(-1, min(1, (mid - anchor.y) / half))) * 0.8
    }

    /// Label centres. Top-level rays fan out of the anchor (alternating lengths so labels don't collide);
    /// branches fan out again from their parent; then label boxes are relaxed apart and kept off the header,
    /// the mark and the edges.
    static func compute(_ items: [BloomItem], size: CGSize, anchor: CGPoint, left: Bool, tilt: Double) -> [String: CGPoint] {
        let tops = items.filter { $0.parent == nil }
        let n = tops.count
        let span = min(2.75, 0.55 + 0.27 * Double(max(1, n)))
        let centre = left ? Double.pi - tilt : tilt
        let avail = left ? anchor.x - 16 : size.width - anchor.x - 16
        let rx = max(120, avail - 72)
        let bd = band(size: size, anchor: anchor, left: left)
        let ryUp = max(60, anchor.y - bd.top - 22), ryDown = max(60, bd.bottom - anchor.y - 22)
        let tiers: [CGFloat] = n <= 4 ? [0.72] : n <= 8 ? [0.6, 0.97] : n <= 12 ? [0.47, 0.74, 1.0] : [0.36, 0.57, 0.79, 1.0]
        var pts: [String: CGPoint] = [:]
        for (i, it) in tops.enumerated() {
            let a = n == 1 ? centre : centre - span / 2 + span * Double(i) / Double(n - 1)
            let tier = tiers[i % tiers.count]
            let dy = CGFloat(sin(a))
            pts[it.id] = CGPoint(x: anchor.x + CGFloat(cos(a)) * rx * tier, y: anchor.y + dy * (dy < 0 ? ryUp : ryDown) * tier)
        }
        let kids = Dictionary(grouping: items.filter { $0.parent != nil }) { $0.parent! }
        for (pid, ks) in kids {
            guard let p = pts[pid] else { continue }
            let base = atan2(Double(p.y - anchor.y), Double(p.x - anchor.x))
            for (j, k) in ks.enumerated() {
                let a = base + (Double(j) - Double(ks.count - 1) / 2) * 0.62
                pts[k.id] = CGPoint(x: p.x + CGFloat(cos(a)) * 118, y: p.y + CGFloat(sin(a)) * 74)
            }
        }
        // Relax label boxes apart.
        let boxes = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.box) })
        let ids = items.map(\.id).filter { pts[$0] != nil }
        let blocks = [header(size: size, anchor: anchor, left: left).insetBy(dx: -4, dy: -4),
                      detail(size: size, anchor: anchor, left: left).insetBy(dx: -4, dy: -4),
                      CGRect(x: anchor.x - 24, y: anchor.y - 24, width: 48, height: 48)]
        for _ in 0..<160 {
            var moved = false
            for i in 0..<ids.count {
                for j in (i + 1)..<max(i + 1, ids.count) {
                    guard var a = pts[ids[i]], var b = pts[ids[j]], let ba = boxes[ids[i]], let bb = boxes[ids[j]] else { continue }
                    let ox = (ba.width + bb.width) / 2 + 8 - abs(b.x - a.x)
                    let oy = (ba.height + bb.height) / 2 + 6 - abs(b.y - a.y)
                    guard ox > 0, oy > 0 else { continue }
                    moved = true
                    if oy < ox { let d = (b.y >= a.y ? 1 : -1) * oy / 2; a.y -= d; b.y += d }
                    else { let d = (b.x >= a.x ? 1 : -1) * ox / 2; a.x -= d; b.x += d }
                    pts[ids[i]] = a; pts[ids[j]] = b
                }
            }
            for id in ids {
                guard var p = pts[id], let bx = boxes[id] else { continue }
                for blk in blocks {
                    let r = CGRect(x: p.x - bx.width / 2, y: p.y - bx.height / 2, width: bx.width, height: bx.height)
                    guard r.intersects(blk) else { continue }
                    moved = true
                    // Out along the shorter way.
                    let up = r.maxY - blk.minY, down = blk.maxY - r.minY, lft = r.maxX - blk.minX, rgt = blk.maxX - r.minX
                    let m = min(up, down, lft, rgt)
                    if m == up { p.y -= up } else if m == down { p.y += down } else if m == lft { p.x -= lft } else { p.x += rgt }
                }
                p.x = min(max(p.x, bx.width / 2 + 4), size.width - bx.width / 2 - 4)
                p.y = min(max(p.y, max(4, bd.top) + bx.height / 2), min(size.height - 4, bd.bottom) - bx.height / 2)
                pts[id] = p
            }
            if !moved { break }
        }
        return pts
    }

    /// Where a ray from `from` meets the edge of a label box centred on `c`.
    static func tip(from: CGPoint, to c: CGPoint, box: CGSize) -> CGPoint {
        let u = CGPoint(x: from.x - c.x, y: from.y - c.y)
        let hw = box.width / 2 + 3, hh = box.height / 2 + 3
        let s = min(abs(u.x) > 0.01 ? hw / abs(u.x) : .infinity, abs(u.y) > 0.01 ? hh / abs(u.y) : .infinity)
        return s >= 1 ? c : CGPoint(x: c.x + u.x * s, y: c.y + u.y * s)
    }
}

/// Label positions eased towards their targets frame by frame (rays drawn in a Canvas can't use SwiftUI's
/// implicit animation, so both read from here and stay attached while ideas stream in and the fan re-spreads).
final class BloomMotion {
    var cur: [String: CGPoint] = [:]
    func step(_ target: [String: CGPoint], from origin: CGPoint, instant: Bool) -> [String: CGPoint] {
        for (id, t) in target {
            guard !instant, let c = cur[id] else { cur[id] = instant ? t : origin; continue }
            cur[id] = CGPoint(x: c.x + (t.x - c.x) * 0.2, y: c.y + (t.y - c.y) * 0.2)
        }
        for id in cur.keys where target[id] == nil { cur[id] = nil }
        return cur
    }
}

// MARK: - The mark

struct MuseMarkView: View {
    @ObservedObject var model: MuseModel
    var showsHover = true
    @State private var hover = false

    var body: some View {
        // Idle and not hovered: a still mark. It sits beside your writing for hours; breathing at 30 fps the
        // whole time cost more than everything else Muse does. It moves when it thinks, has ideas or is pointed at.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: Muse.rendering || Motion.reduce || (model.state == .idle && !hover))) { tl in
            let t = Muse.rendering || Motion.reduce ? 1.3 : tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                Self.draw(ctx, size: size, t: t, model: model, hover: hover)
            }
        }
        .frame(width: 40, height: 40)
        .opacity(model.typing ? 0.55 : 1)
        .scaleEffect(hover && showsHover ? 1.18 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: hover)
        .animation(.easeOut(duration: 0.25), value: model.typing)
        .onHover { h in hover = h; model.pointer("mark", h) }
        .help(model.state == .ready ? "\(model.nodes.count) ideas · click to open · drag to move · right-click for options"
              : model.state == .thinking ? "Muse is thinking about your draft…" : "Muse · ⌥⌘M for ideas now")
    }

    static func draw(_ ctx: GraphicsContext, size: CGSize, t: Double, model: MuseModel, hover: Bool) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        func disc(_ r: CGFloat, _ col: Color) {
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(col))
        }
        let breath = CGFloat(0.5 + 0.5 * sin(t * 1.7))
        // A soft dark well so the mark reads on a white page as well as a dark one.
        disc(9 + breath, .black.opacity(0.16))
        switch model.state {
        case .idle:
            disc(6 + breath * 2.5, MuseStyle.ion.opacity(0.12))
            disc(2.6 + breath * 0.7, MuseStyle.ion.opacity(0.7))
        case .thinking:
            disc(3.2, MuseStyle.ion)
        case .ready:
            let lenses = model.nodes.filter { $0.parent == nil }.map(\.lens)
            let n = min(14, lenses.count)
            for i in 0..<n {
                let a = Double(i) / Double(n) * 2 * .pi + t * 0.18 - .pi / 2
                let len = CGFloat(3.5 + 3 * (0.5 + 0.5 * sin(t * 2.1 + Double(i) * 1.3))) + (hover ? 3 : 0)
                var p = Path()
                p.move(to: CGPoint(x: c.x + CGFloat(cos(a)) * 6.5, y: c.y + CGFloat(sin(a)) * 6.5))
                p.addLine(to: CGPoint(x: c.x + CGFloat(cos(a)) * (6.5 + len), y: c.y + CGFloat(sin(a)) * (6.5 + len)))
                ctx.stroke(p, with: .color(.black.opacity(0.3)), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                ctx.stroke(p, with: .color(MuseStyle.color(lenses[i])), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
            disc(5.5, MuseStyle.ion.opacity(0.25))
            disc(3.6, MuseStyle.ion)
            disc(1.6, .white.opacity(0.9))
        }
        if model.state == .thinking || model.more || model.expanding != nil {
            let a = t * 4.2
            var arc = Path()
            arc.addArc(center: c, radius: 9.5, startAngle: .radians(a), endAngle: .radians(a + 1.7), clockwise: false)
            ctx.stroke(arc, with: .color(.black.opacity(0.25)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            ctx.stroke(arc, with: .color(MuseStyle.ion), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
    }
}

// MARK: - The bloom

struct MuseBloomView: View {
    @ObservedObject var model: MuseModel
    var onCollapse: () -> Void
    var onExpand: () -> Void
    var onHide: () -> Void
    var onMore: () -> Void
    var onDeeper: (MuseNode) -> Void
    var onBranch: (MuseNode) -> Void
    var onInsert: (String) -> Void
    var onCopy: (String) -> Void
    var onNews: (MuseNews, String) -> Void          // "open" | "insert" | "ask"
    @State private var motion = BloomMotion()

    private var items: [BloomItem] {
        let nodes = model.shownNodes, news = Array(model.shownNews.prefix(3))
        let compact = nodes.count + news.count > 11
        // Grouped by purpose so neighbouring rays belong together; branches follow their idea.
        let top = nodes.filter { $0.parent == nil }.enumerated()
            .sorted { (MuseGroup.of($0.element).rawValue, $0.offset) < (MuseGroup.of($1.element).rawValue, $1.offset) }.map(\.element)
        let kids = nodes.filter { $0.parent != nil }
        return (top + kids).map { BloomItem(id: $0.id, node: $0, compact: compact) } + news.map { BloomItem(id: "news:" + $0.url, news: $0, compact: compact) }
    }

    var body: some View {
        let size = BloomLayout.size
        let a = model.anchor
        let its = items
        let target = BloomLayout.compute(its, size: size, anchor: a, left: model.fanLeft, tilt: model.fanTilt)
        let order = Dictionary(uniqueKeysWithValues: its.enumerated().map { ($1.id, $0) })
        ZStack(alignment: .topLeading) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: Muse.rendering)) { tl in
                let now = tl.date
                let pos = motion.step(target, from: a, instant: Muse.rendering || Motion.reduce)
                let focus = model.bloomHover ?? model.selected
                let _ = hits(its, pos)
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        for it in its {
                            guard let p = pos[it.id] else { continue }
                            let from = it.parent.flatMap { pos[$0] } ?? a
                            let prog = progress(it, index: order[it.id] ?? 0, now: now)
                            guard prog > 0 else { continue }
                            let tip = BloomLayout.tip(from: from, to: p, box: it.box)
                            let dx = tip.x - from.x, dy = tip.y - from.y
                            let bend: CGFloat = ((order[it.id] ?? 0) % 2 == 0 ? 1 : -1) * 0.08
                            let ctl = CGPoint(x: from.x + dx / 2 - dy * bend, y: from.y + dy / 2 + dx * bend)
                            var path = Path(); path.move(to: from); path.addQuadCurve(to: tip, control: ctl)
                            let drawn = path.trimmedPath(from: 0, to: prog)
                            let lit = focus == nil || focus == it.id || focus == it.parent
                            let w: CGFloat = it.parent == nil ? 1.5 : 1.1
                            ctx.stroke(drawn, with: .color(.black.opacity(0.3)), style: StrokeStyle(lineWidth: w + 2, lineCap: .round))
                            ctx.stroke(drawn, with: .color(it.color.opacity(lit ? 0.95 : 0.3)),
                                       style: StrokeStyle(lineWidth: focus == it.id ? w + 0.8 : w, lineCap: .round, dash: it.news != nil ? [4, 3] : []))
                            if prog >= 1 {
                                ctx.fill(Path(ellipseIn: CGRect(x: tip.x - 2.5, y: tip.y - 2.5, width: 5, height: 5)), with: .color(it.color))
                                // A spark travelling out along the ray now and then: the bloom stays alive.
                                if !Muse.rendering {
                                    let ph = (now.timeIntervalSinceReferenceDate * 0.42 + Double(order[it.id] ?? 0) * 0.37).truncatingRemainder(dividingBy: 1)
                                    if ph < 0.6, let s = path.trimmedPath(from: max(0, ph / 0.6 - 0.04), to: ph / 0.6).currentPoint {
                                        ctx.fill(Path(ellipseIn: CGRect(x: s.x - 2, y: s.y - 2, width: 4, height: 4)),
                                                 with: .color(.white.opacity(lit ? 0.8 : 0.25)))
                                    }
                                }
                            }
                        }
                    }
                    ForEach(its) { it in
                        if let p = pos[it.id] {
                            let prog = progress(it, index: order[it.id] ?? 0, now: now)
                            let show = Muse.rendering ? 1 : min(1, max(0, (prog - 0.65) / 0.35))
                            label(it, on: focus == it.id, dim: focus != nil && focus != it.id && focus != it.parent && it.id != focus.flatMap { f in its.first { $0.id == f }?.parent })
                                .opacity(show)
                                .scaleEffect(0.82 + 0.18 * show)
                                .position(p)
                        }
                    }
                }
            }
            // The mark stays where it was: click it to fold back, drag it to move everything.
            MuseMarkView(model: model, showsHover: false).position(a)
            header.frame(width: BloomLayout.headerSize.width, alignment: .leading)
                .position(x: BloomLayout.header(size: size, anchor: a, left: model.fanLeft).midX,
                          y: BloomLayout.header(size: size, anchor: a, left: model.fanLeft).midY)
            let dr = BloomLayout.detail(size: size, anchor: a, left: model.fanLeft)
            detail.frame(width: dr.width, height: dr.height, alignment: .bottomLeading)
                .position(x: dr.midX, y: dr.midY)
            tooltip(target)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }

    /// What can be clicked, for the panel's pass-through: label boxes, the header, the detail card, the mark.
    /// Everywhere else the panel ignores the mouse so your clicks land in the text underneath.
    private func hits(_ its: [BloomItem], _ pos: [String: CGPoint]) {
        let size = BloomLayout.size, a = model.anchor
        var r: [CGRect] = its.compactMap { it in pos[it.id].map { CGRect(x: $0.x - it.box.width / 2, y: $0.y - it.box.height / 2, width: it.box.width, height: it.box.height) } }
        r.append(BloomLayout.header(size: size, anchor: a, left: model.fanLeft))
        r.append(CGRect(x: a.x - 20, y: a.y - 20, width: 40, height: 40))
        let d = BloomLayout.detail(size: size, anchor: a, left: model.fanLeft)
        if model.selected != nil { r.append(d) }
        else if model.page == 0, model.status != nil { r.append(CGRect(x: d.minX, y: d.maxY - 76, width: d.width, height: 76)) }
        else if model.page == 0, !model.question.isEmpty, model.state == .ready { r.append(CGRect(x: d.minX, y: d.maxY - 100, width: d.width, height: 100)) }
        model.hitRects = r
    }

    /// 0…1: how far this ray has drawn. Rays go out one after another from the moment the bloom opens; an idea
    /// that arrives later draws its ray when it arrives.
    private func progress(_ it: BloomItem, index: Int, now: Date) -> CGFloat {
        if Muse.rendering { return 1 }
        let start = max(model.bloomStart.addingTimeInterval(0.06 + Double(index) * 0.085), model.arrived[it.id] ?? .distantPast)
        return CGFloat(min(1, max(0, now.timeIntervalSince(start) / 0.3)))
    }

    // MARK: Labels

    @ViewBuilder private func label(_ it: BloomItem, on: Bool, dim: Bool) -> some View {
        let col = it.color
        Group {
            if let n = it.node {
                VStack(spacing: 1) {
                    if !n.value.isEmpty {
                        Text(n.value).font(.hud(n.parent == nil && !it.compact ? .hero : .title, .heavy, design: .default))
                            .foregroundColor(col).lineLimit(1).minimumScaleFactor(0.55)
                    }
                    HStack(spacing: 4) {
                        glyph(n, col)
                        Text(n.label).font(.system(size: n.parent == nil && !it.compact ? 11.5 : 10.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.94)).multilineTextAlignment(.center).lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !n.known && n.kind == "data" {
                        Text("CHECK").font(.system(size: 7, weight: .heavy)).tracking(0.8).foregroundColor(MuseStyle.amber.opacity(0.85))
                    }
                }
            } else if let s = it.news {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .top, spacing: 4) {
                        Image(systemName: "globe").font(.system(size: 9, weight: .bold)).foregroundColor(col).padding(.top, 2)
                        Text(trimWords(s.line, 58)).font(.system(size: 10.5, weight: .semibold)).foregroundColor(.white.opacity(0.92))
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("\(s.outlets) · \(s.age)").font(.system(size: 8.5, weight: .bold)).foregroundColor(col.opacity(0.75)).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(width: it.box.width)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(on ? 0.86 : 0.74)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(col.opacity(on ? 0.95 : 0.38), lineWidth: on ? 1.3 : 0.7))
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        .opacity(dim ? 0.45 : 1)
        .contentShape(Rectangle())
        .onHover { h in
            if h { model.bloomHover = it.id } else if model.bloomHover == it.id { model.bloomHover = nil }
            model.pointer("ray:" + it.id, h)
            if h { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { model.selected = model.selected == it.id ? nil : it.id } }
    }

    @ViewBuilder private func glyph(_ n: MuseNode, _ col: Color) -> some View {
        switch n.kind {
        case "counter": Image(systemName: "bolt.fill").font(.system(size: 8.5)).foregroundColor(MuseStyle.red)
        case "critic": Image(systemName: "pencil").font(.system(size: 9, weight: .bold)).foregroundColor(MuseStyle.amber)
        case "question": Image(systemName: "questionmark.circle.fill").font(.system(size: 9)).foregroundColor(col)
        case "thread": Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.system(size: 8.5)).foregroundColor(col)
        default: if n.value.isEmpty { Circle().fill(col).frame(width: 6, height: 6) }
        }
    }

    // MARK: Header: where the piece is going, and the controls

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(model.page == 0 ? "MUSE" : "EARLIER · \(model.history[safe: model.page - 1]?.ago ?? "")")
                    .font(.system(size: 8.5, weight: .heavy)).tracking(2.4).foregroundColor(MuseStyle.ion)
                if model.state == .thinking || model.more || model.expanding != nil { ProgressView().controlSize(.mini).tint(MuseStyle.ion) }
                Spacer(minLength: 4)
                if !model.history.isEmpty {
                    icon("chevron.left", "Newer ideas", disabled: model.page == 0) { model.page -= 1; model.selected = nil }
                    Text("\(model.page + 1)/\(model.history.count + 1)").font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.5))
                    icon("chevron.right", "Earlier ideas (other drafts)", disabled: model.page >= model.history.count) { model.page += 1; model.selected = nil }
                }
                icon("plus.circle", "More ideas", disabled: model.page != 0 || model.more || model.waves >= 3 || model.state != .ready, onMore)
                icon("arrow.up.left.and.arrow.down.right", "Open the full canvas (map, flywheel, timeline…)", disabled: model.page != 0, onExpand)
                icon("minus.circle", "Fold back to the mark", onCollapse)
                icon("eye.slash", "Hide Muse (⌥⌘M or the menu brings it back)", onHide)
            }
            Text(model.shownHeading.isEmpty ? (model.state == .thinking ? "Reading your draft…" : "Muse") : model.shownHeading)
                .font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white.opacity(0.93)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            legend
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.8)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(MuseStyle.ion.opacity(0.3), lineWidth: 0.7))
        .onHover { model.pointer("header", $0) }
    }

    /// Which colour means what, with how many of each are showing.
    private var legend: some View {
        let counts = Dictionary(grouping: items.filter { $0.parent == nil }, by: \.group).mapValues(\.count)
        return HStack(spacing: 9) {
            ForEach(MuseGroup.allCases.filter { counts[$0] != nil }, id: \.rawValue) { g in
                HStack(spacing: 3) {
                    Circle().fill(g.color).frame(width: 6, height: 6)
                    Text("\(g.name) \(counts[g] ?? 0)").font(.system(size: 9, weight: .semibold)).foregroundColor(.white.opacity(0.55))
                }
            }
            Spacer(minLength: 0)
            if model.keptCount > 0 {
                Button(action: model.openKept) {
                    HStack(spacing: 2) {
                        Image(systemName: "bookmark.fill").font(.system(size: 8.5))
                        Text("Kept \(model.keptCount)").font(.system(size: 9, weight: .semibold))
                    }.foregroundColor(MuseStyle.ion.opacity(0.85))
                }.buttonStyle(.plain).help("Open your kept ideas")
            }
        }
    }

    private func icon(_ symbol: String, _ help: String, disabled: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.white.opacity(disabled ? 0.25 : 0.68)).frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(disabled).help(help).accessibilityLabel(help)
    }

    // MARK: Detail: the selected ray, else the question, else a hint

    @ViewBuilder private var detail: some View {
        if let id = model.selected, let it = items.first(where: { $0.id == id }) {
            Group {
                if let n = it.node { nodeDetail(n) } else if let s = it.news { newsDetail(s) }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.93)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(it.color.opacity(0.45), lineWidth: 0.8))
            .onHover { model.pointer("detail", $0) }
            .transition(.opacity)
        } else if model.page == 0, let st = model.status {
            statusCard(st)
        } else if model.page == 0, !model.question.isEmpty, model.state == .ready {
            VStack(alignment: .leading, spacing: 4) {
                Text("A QUESTION TO PUSH IT FURTHER").font(.system(size: 8, weight: .bold)).tracking(1.2).foregroundColor(MuseStyle.ion.opacity(0.75))
                Text("\u{201C}\(model.question)\u{201D}").font(.custom("New York", size: 13).italic()).foregroundColor(.white.opacity(0.85))
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("Click a ray for more · drag the mark to move it · drafts go to Claude \(Muse.model.capitalized)")
                        .font(.system(size: 8.5)).foregroundColor(.white.opacity(0.35)).lineLimit(1)
                    Spacer()
                    action("Insert", "text.insert") { onInsert(model.question) }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.86)))
            .onHover { model.pointer("detail", $0) }
        }
    }

    private func statusCard(_ st: MuseStatus) -> some View {
        HStack(alignment: .center, spacing: 9) {
            if st.busy { ProgressView().controlSize(.small).tint(MuseStyle.ion) }
            else {
                Image(systemName: st.warn ? "exclamationmark.circle.fill" : "info.circle.fill")
                    .font(.system(size: 15)).foregroundColor(st.warn ? MuseStyle.amber : MuseStyle.ion)
            }
            Text(st.text).font(.system(size: 12, weight: .medium)).foregroundColor(.white.opacity(0.9))
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let a = st.action {
                Button(action: model.statusAction) {
                    Text(a).font(.system(size: 11, weight: .semibold)).foregroundColor(.black)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Capsule().fill(st.warn ? MuseStyle.amber : MuseStyle.ion))
                }.buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.9)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke((st.warn ? MuseStyle.amber : MuseStyle.ion).opacity(0.4), lineWidth: 0.8))
        .onHover { model.pointer("detail", $0) }
    }

    private func nodeDetail(_ n: MuseNode) -> some View {
        let col = MuseGroup.of(n).color
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if !n.value.isEmpty { Text(n.value).font(.hud(.callout, .heavy)).foregroundColor(col) }
                Text(n.label).font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                Spacer(minLength: 0)
                Text(MuseGroup.of(n).name.uppercased() + (n.kind == "thread" ? " · YOUR THREAD" : n.kind == "question" ? " · QUESTION" : ""))
                    .font(.system(size: 7.5, weight: .bold)).tracking(0.7).foregroundColor(col.opacity(0.8)).lineLimit(1)
            }
            Text(n.insight).font(.system(size: 12)).foregroundColor(.white.opacity(0.9)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if !n.line.isEmpty {
                Text("\u{201C}\(n.line)\u{201D}").font(.custom("New York", size: 11.5).italic()).foregroundColor(.white.opacity(0.72))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            } else if !n.why.isEmpty { Text(n.why).font(.system(size: 10.5).italic()).foregroundColor(.white.opacity(0.5)).lineLimit(1) }
            if n.kind != "critic" {
                Text(n.known ? n.source : "General knowledge · check before you cite")
                    .font(.system(size: 9.5)).foregroundColor(n.known ? .white.opacity(0.45) : MuseStyle.amber.opacity(0.85)).lineLimit(1)
            }
            HStack(spacing: 11) {
                Spacer(minLength: 0)
                if model.page == 0, n.kind != "critic" {
                    action("Branch out", "point.3.connected.trianglepath.dotted",
                           disabled: model.expanding != nil || model.nodes.contains { $0.parent == n.id } || n.parent != nil) { onBranch(n) }
                }
                if model.page == 0 {
                    let kept = model.kept.contains(n.label)
                    action(kept ? "Kept" : "Keep", kept ? "bookmark.fill" : "bookmark", disabled: kept) { model.keep(n) }
                }
                action("Insert", "text.insert") { onInsert(n.insertable) }
                action("Copy", "doc.on.doc") { onCopy(n.line.isEmpty ? "\(n.label): \(n.insight)" : n.line) }
                if n.kind != "critic" { action("Sources", "magnifyingglass") { onDeeper(n) } }
            }
        }
    }

    private func newsDetail(_ s: MuseNews) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "globe").font(.system(size: 10, weight: .bold)).foregroundColor(MuseStyle.newsGrey)
                Text("IN THE NEWS · \(s.outlets.uppercased()) · \(s.age.uppercased())").font(.system(size: 7.5, weight: .bold)).tracking(0.7)
                    .foregroundColor(MuseStyle.newsGrey.opacity(0.85)).lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(s.line).font(.system(size: 12.5, weight: .medium)).foregroundColor(.white.opacity(0.92)).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if !s.link.isEmpty { Text(s.link).font(.system(size: 10.5).italic()).foregroundColor(.white.opacity(0.55)).lineLimit(2) }
            HStack(spacing: 11) {
                Spacer(minLength: 0)
                action("Open", "safari") { onNews(s, "open") }
                action("Insert", "text.insert") { onNews(s, "insert") }
                action("Ask Wren", "sparkles") { onNews(s, "ask") }
            }
        }
    }

    private func action(_ title: String, _ symbol: String, disabled: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 3) { Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)); Text(title).font(.system(size: 10.5, weight: .semibold)) }
                .foregroundColor(disabled ? .white.opacity(0.25) : MuseStyle.ion)
        }.buttonStyle(.plain).disabled(disabled)
    }

    // MARK: The gist, for the ray under the pointer

    @ViewBuilder private func tooltip(_ target: [String: CGPoint]) -> some View {
        if let h = model.bloomHover, h != model.selected, let it = items.first(where: { $0.id == h }), let p = target[h] {
            let text = it.node?.insight ?? it.news?.link ?? ""
            if !text.isEmpty {
                let below = p.y < BloomLayout.size.height / 2
                Text(text).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.92))
                    .frame(width: 220, alignment: .leading).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.88)))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(it.color.opacity(0.45), lineWidth: 0.8))
                    .position(x: min(max(p.x, 122), BloomLayout.size.width - 122), y: p.y + (below ? 1 : -1) * (it.box.height / 2 + 36))
                    .allowsHitTesting(false)
            }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Panels that can be dragged by the mark

/// A hosting view that treats mouse-downs inside `grab` (top-left coordinates) as the mark: a click calls
/// `onClick`, a drag moves the whole window, a right-click opens `onMenu`. Everything else goes to SwiftUI.
final class MuseGrabHostingView<Content: View>: NSHostingView<Content> {
    var grab: () -> CGRect? = { nil }
    var onClick: () -> Void = {}
    var onDragEnd: () -> Void = {}
    var onMenu: (NSEvent, NSView) -> Void = { _, _ in }
    private var downAt: NSPoint?
    private var originAt = NSPoint.zero
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func inGrab(_ e: NSEvent) -> Bool {
        guard var r = grab() else { return false }
        if !isFlipped { r.origin.y = bounds.height - r.maxY }
        return r.contains(convert(e.locationInWindow, from: nil))
    }

    override func mouseDown(with e: NSEvent) {
        guard inGrab(e), let w = window else { downAt = nil; super.mouseDown(with: e); return }
        downAt = NSEvent.mouseLocation; originAt = w.frame.origin; dragging = false
    }
    override func mouseDragged(with e: NSEvent) {
        guard let d = downAt, let w = window else { super.mouseDragged(with: e); return }
        let m = NSEvent.mouseLocation
        if !dragging, hypot(m.x - d.x, m.y - d.y) < 3 { return }
        dragging = true
        w.setFrameOrigin(NSPoint(x: originAt.x + m.x - d.x, y: originAt.y + m.y - d.y))
    }
    override func mouseUp(with e: NSEvent) {
        guard downAt != nil else { super.mouseUp(with: e); return }
        downAt = nil
        if dragging { onDragEnd() } else { onClick() }
        dragging = false
    }
    override func rightMouseDown(with e: NSEvent) {
        if inGrab(e) { onMenu(e, self) } else { super.rightMouseDown(with: e) }
    }
}

/// Menu items with closures.
final class MuseMenuTarget: NSObject {
    private var actions: [() -> Void] = []
    func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        actions.append(run)
        let it = NSMenuItem(title: title, action: #selector(fire(_:)), keyEquivalent: "")
        it.target = self; it.tag = actions.count - 1
        return it
    }
    @objc private func fire(_ sender: NSMenuItem) { actions[safe: sender.tag]?() }
}
