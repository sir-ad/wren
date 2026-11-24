// jarvis-chart: small PNG renderer for jarvis-show (charts for Pages and Numbers, contact sheets for previews).
//
// jarvis-show compiles this once (swiftc -O) into ~/.jarvis/cache/ and reuses the binary.
//
//   jarvis-chart chart   < {"kind":"bar|line|pie","title":"…","labels":[…],"series":[{"name":"…","values":[…]}],
//                           "theme":"light|dark","width":1600,"height":900,"out":"/path.png"}
//   jarvis-chart montage < {"images":["/a.png", …],"columns":3,"width":1800,"out":"/sheet.png"}
//
// Look (DESIGN.md): one accent, ion #6BD6FF on dark (a deeper ion on paper), other series in greys,
// SF Pro, sentence case, hairline grid, no chart junk. Prints the output path; exit 1 on failure.

import AppKit
import Foundation

struct Series { var name: String; var values: [Double] }

func readJSON() -> [String: Any] {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
}

func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
    NSFont.systemFont(ofSize: size, weight: weight)
}

func draw(_ s: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular, color c: NSColor,
          align: NSTextAlignment = .left, width: CGFloat = 0) {
    let para = NSMutableParagraphStyle()
    para.alignment = align
    para.lineBreakMode = .byTruncatingTail
    let attrs: [NSAttributedString.Key: Any] = [.font: font(size, weight), .foregroundColor: c, .paragraphStyle: para]
    let str = NSAttributedString(string: s, attributes: attrs)
    let w = width > 0 ? width : str.size().width + 2
    var x = p.x
    if width == 0 {
        if align == .center { x -= w / 2 } else if align == .right { x -= w }
    }
    str.draw(with: CGRect(x: x, y: p.y, width: w, height: size * 1.4), options: [.usesLineFragmentOrigin])
}

func textWidth(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
    NSAttributedString(string: s, attributes: [.font: font(size, weight)]).size().width
}

func niceStep(_ range: Double, ticks: Int) -> Double {
    guard range > 0 else { return 1 }
    let raw = range / Double(ticks)
    let mag = pow(10, floor(log10(raw)))
    let n = raw / mag
    let nice: Double = n <= 1 ? 1 : n <= 2 ? 2 : n <= 2.5 ? 2.5 : n <= 5 ? 5 : 10
    return nice * mag
}

func fmt(_ v: Double) -> String {
    if v == v.rounded() && abs(v) < 1e15 {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: v)) ?? "\(Int(v))"
    }
    let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 2; f.minimumFractionDigits = 0
    return f.string(from: NSNumber(value: v)) ?? "\(v)"
}

func savePNG(_ rep: NSBitmapImageRep, _ out: String) -> Bool {
    guard let data = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? data.write(to: URL(fileURLWithPath: out))) != nil
}

func canvas(_ w: Int, _ h: Int, scale: CGFloat, _ body: (CGContext) -> Void) -> NSBitmapImageRep? {
    // sRGB, so colours (ours, and slide PNGs drawn into a contact sheet) come out as the apps show them.
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let cg = CGContext(data: nil, width: Int(CGFloat(w) * scale), height: Int(CGFloat(h) * scale),
                             bitsPerComponent: 8, bytesPerRow: 0, space: space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    cg.interpolationQuality = .high
    cg.scaleBy(x: scale, y: scale)
    // Flip so y grows downward like a page.
    cg.translateBy(x: 0, y: CGFloat(h))
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    body(cg)
    NSGraphicsContext.restoreGraphicsState()
    guard let img = cg.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: img)
    rep.size = NSSize(width: w, height: h)
    return rep
}

// MARK: - chart

func chart(_ a: [String: Any]) -> Bool {
    let dark = (a["theme"] as? String) == "dark"
    let W = (a["width"] as? Int) ?? 1600, H = (a["height"] as? Int) ?? 900
    let out = (a["out"] as? String) ?? ""
    let kind = ((a["kind"] as? String) ?? "bar").lowercased()
    let title = (a["title"] as? String) ?? ""
    let labels = ((a["labels"] as? [Any]) ?? []).map { "\($0)" }
    let series: [Series] = ((a["series"] as? [Any]) ?? []).compactMap {
        guard let o = $0 as? [String: Any] else { return nil }
        let vals = ((o["values"] as? [Any]) ?? []).map { ($0 as? NSNumber)?.doubleValue ?? Double("\($0)") ?? 0 }
        return Series(name: (o["name"] as? String) ?? "", values: vals)
    }
    guard !out.isEmpty, !series.isEmpty else { return false }

    let bg = dark ? color(0x000000) : color(0xFFFFFF)
    let ink = dark ? color(0xFFFFFF, 0.92) : color(0x1D1D1F)
    let ink2 = dark ? color(0xFFFFFF, 0.62) : color(0x6E6E73)
    let grid = dark ? color(0xFFFFFF, 0.14) : color(0x000000, 0.10)
    let accent = dark ? color(0x6BD6FF) : color(0x1A9AD6)
    let others = dark ? [color(0xFFFFFF, 0.55), color(0xFFFFFF, 0.32), color(0xFFFFFF, 0.18)]
                      : [color(0xA1A1A6), color(0xC7C7CC), color(0x8E8E93)]
    func col(_ i: Int) -> NSColor { i == 0 ? accent : others[(i - 1) % others.count] }

    let n = max(labels.count, series.map { $0.values.count }.max() ?? 0)
    let scale: CGFloat = 2
    let rep = canvas(W, H, scale: scale) { cg in
        bg.setFill(); CGRect(x: 0, y: 0, width: W, height: H).fill()
        let pad: CGFloat = 56
        var top: CGFloat = pad
        let fs = max(CGFloat(H) / 900, CGFloat(W) / 1600) * 38   // text scales with the canvas
        if !title.isEmpty {
            draw(title, at: CGPoint(x: pad, y: top), size: fs, weight: .semibold, color: ink, width: CGFloat(W) - 2 * pad)
            top += fs * 1.6
        }
        let ls = fs * 0.7    // label size
        // Legend (only when it adds something: 2+ series, or a pie).
        if series.count > 1 && kind != "pie" {
            var x = pad
            for (i, s) in series.enumerated() {
                col(i).setFill()
                NSBezierPath(roundedRect: CGRect(x: x, y: top + ls * 0.3, width: ls * 0.8, height: ls * 0.8), xRadius: 3, yRadius: 3).fill()
                x += ls * 1.2
                draw(s.name, at: CGPoint(x: x, y: top), size: ls, weight: .medium, color: ink2)
                x += textWidth(s.name, size: ls, weight: .medium) + ls * 1.6
            }
            top += ls * 2.2
        }

        if kind == "pie" {
            let vals = series[0].values.map { max(0, $0) }
            let total = vals.reduce(0, +)
            guard total > 0 else { return }
            let legendW = CGFloat(W) * 0.36
            let area = CGRect(x: pad, y: top, width: CGFloat(W) - 2 * pad - legendW, height: CGFloat(H) - top - pad)
            let r = min(area.width, area.height) / 2
            let c = CGPoint(x: area.midX, y: area.midY)
            var start = -CGFloat.pi / 2
            let pieCols = [accent] + (dark ? [color(0xFFFFFF, 0.62), color(0xFFFFFF, 0.42), color(0xFFFFFF, 0.28), color(0xFFFFFF, 0.18)]
                                         : [color(0x8E8E93), color(0xAEAEB2), color(0xC7C7CC), color(0xE5E5EA)])
            for (i, v) in vals.enumerated() {
                let sweep = CGFloat(v / total) * 2 * .pi
                let p = NSBezierPath()
                p.move(to: c)
                p.appendArc(withCenter: c, radius: r, startAngle: start * 180 / .pi, endAngle: (start + sweep) * 180 / .pi)
                p.close()
                pieCols[i % pieCols.count].setFill(); p.fill()
                bg.setStroke(); p.lineWidth = 4; p.stroke()
                start += sweep
            }
            // donut hole
            bg.setFill(); NSBezierPath(ovalIn: CGRect(x: c.x - r * 0.56, y: c.y - r * 0.56, width: r * 1.12, height: r * 1.12)).fill()
            draw(fmt(total), at: CGPoint(x: c.x, y: c.y - fs * 0.75), size: fs * 1.3, weight: .light, color: ink, align: .center)
            let ls = ls * 1.2
            var y = area.midY - CGFloat(vals.count) * ls * 1.1
            for (i, v) in vals.enumerated() {
                let x = CGFloat(W) - pad - legendW + ls
                pieCols[i % pieCols.count].setFill()
                NSBezierPath(roundedRect: CGRect(x: x, y: y + ls * 0.3, width: ls * 0.8, height: ls * 0.8), xRadius: 3, yRadius: 3).fill()
                let name = i < labels.count ? labels[i] : "Item \(i + 1)"
                draw(name, at: CGPoint(x: x + ls * 1.3, y: y), size: ls, weight: .medium, color: ink, width: legendW * 0.6)
                draw("\(Int((v / total * 100).rounded()))%", at: CGPoint(x: CGFloat(W) - pad, y: y), size: ls, color: ink2, align: .right)
                y += ls * 2.2
            }
            return
        }

        // Axes for bar / line.
        let all = series.flatMap { $0.values }
        let lo = min(0, all.min() ?? 0), hi = max(all.max() ?? 1, lo + 1)
        let step = niceStep(hi - lo, ticks: 4)
        let yMin = floor(lo / step) * step, yMax = ceil(hi / step) * step
        let tickW = ([yMin, yMax].map { textWidth(fmt($0), size: ls) }.max() ?? 30) + ls
        let plot = CGRect(x: pad + tickW, y: top + ls * 0.6, width: CGFloat(W) - 2 * pad - tickW,
                          height: CGFloat(H) - top - pad - ls * 2.4)
        func yOf(_ v: Double) -> CGFloat { plot.maxY - CGFloat((v - yMin) / (yMax - yMin)) * plot.height }
        var t = yMin
        while t <= yMax + step / 2 {
            let y = yOf(t)
            grid.setStroke()
            let gl = NSBezierPath(); gl.move(to: CGPoint(x: plot.minX, y: y)); gl.line(to: CGPoint(x: plot.maxX, y: y))
            gl.lineWidth = t == 0 ? 1.5 : 1; gl.stroke()
            draw(fmt(t), at: CGPoint(x: plot.minX - ls * 0.6, y: y - ls * 0.7), size: ls, color: ink2, align: .right)
            t += step
        }
        let slot = plot.width / CGFloat(max(n, 1))
        for i in 0..<n where i < labels.count {
            draw(labels[i], at: CGPoint(x: plot.minX + slot * (CGFloat(i) + 0.5), y: plot.maxY + ls * 0.5),
                 size: ls, color: ink2, align: .center)
        }
        if kind == "line" {
            for (si, s) in series.enumerated().reversed() {
                let p = NSBezierPath()
                for (i, v) in s.values.enumerated() where i < n {
                    let pt = CGPoint(x: plot.minX + slot * (CGFloat(i) + 0.5), y: yOf(v))
                    if i == 0 { p.move(to: pt) } else { p.line(to: pt) }
                }
                col(si).setStroke(); p.lineWidth = si == 0 ? 5 : 3.5; p.lineJoinStyle = .round; p.lineCapStyle = .round; p.stroke()
                for (i, v) in s.values.enumerated() where i < n {
                    let pt = CGPoint(x: plot.minX + slot * (CGFloat(i) + 0.5), y: yOf(v))
                    let rr: CGFloat = si == 0 ? 7 : 5
                    bg.setFill(); NSBezierPath(ovalIn: CGRect(x: pt.x - rr - 2, y: pt.y - rr - 2, width: 2 * rr + 4, height: 2 * rr + 4)).fill()
                    col(si).setFill(); NSBezierPath(ovalIn: CGRect(x: pt.x - rr, y: pt.y - rr, width: 2 * rr, height: 2 * rr)).fill()
                }
                if si == 0, let last = s.values.prefix(n).last {
                    let i = min(n, s.values.count) - 1
                    draw(fmt(last), at: CGPoint(x: plot.minX + slot * (CGFloat(i) + 0.5), y: yOf(last) - ls * 2),
                         size: ls, weight: .semibold, color: accent, align: .center)
                }
            }
        } else {
            let groupW = slot * 0.72
            let gap: CGFloat = series.count > 1 ? 6 : 0
            let barW = (groupW - gap * CGFloat(series.count - 1)) / CGFloat(series.count)
            for i in 0..<n {
                let gx = plot.minX + slot * CGFloat(i) + (slot - groupW) / 2
                for (si, s) in series.enumerated() where i < s.values.count {
                    let v = s.values[i]
                    let y0 = yOf(0), y1 = yOf(v)
                    let r = CGRect(x: gx + CGFloat(si) * (barW + gap), y: min(y0, y1), width: barW, height: abs(y1 - y0))
                    col(si).setFill()
                    NSBezierPath(roundedRect: r, xRadius: min(6, barW / 4), yRadius: min(6, barW / 4)).fill()
                    if barW > ls * 1.6 {
                        draw(fmt(v), at: CGPoint(x: r.midX, y: r.minY - ls * 1.5), size: ls * 0.9,
                             weight: si == 0 ? .semibold : .regular, color: si == 0 ? accent : ink2, align: .center)
                    }
                }
            }
        }
    }
    guard let rep else { return false }
    return savePNG(rep, out)
}

// MARK: - montage (contact sheet of slide PNGs)

func montage(_ a: [String: Any]) -> Bool {
    let paths = (a["images"] as? [String]) ?? []
    let out = (a["out"] as? String) ?? ""
    let cols = max(1, (a["columns"] as? Int) ?? 3)
    let W = (a["width"] as? Int) ?? 1800
    let imgs = paths.compactMap { NSImage(contentsOfFile: $0) }
    guard !imgs.isEmpty, !out.isEmpty else { return false }
    let gap: CGFloat = 12
    let cellW = (CGFloat(W) - gap * CGFloat(cols + 1)) / CGFloat(cols)
    let ratio = imgs[0].size.height / max(imgs[0].size.width, 1)
    let cellH = cellW * ratio
    let rows = (imgs.count + cols - 1) / cols
    let H = Int(gap + CGFloat(rows) * (cellH + gap))
    let rep = canvas(W, H, scale: 1) { _ in
        color(0x3A3A3C).setFill(); CGRect(x: 0, y: 0, width: W, height: H).fill()
        for (i, img) in imgs.enumerated() {
            let r = CGRect(x: gap + CGFloat(i % cols) * (cellW + gap), y: gap + CGFloat(i / cols) * (cellH + gap), width: cellW, height: cellH)
            img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
    guard let rep else { return false }
    return savePNG(rep, out)
}

// MARK: - pdf (first pages of an exported PDF, side by side, on a neutral backdrop)

func pdfPages(_ a: [String: Any]) -> Bool {
    let out = (a["out"] as? String) ?? ""
    let maxPages = max(1, (a["pages"] as? Int) ?? 1)
    let scale = CGFloat((a["scale"] as? Double) ?? 2)
    guard let path = a["pdf"] as? String, !out.isEmpty,
          let doc = CGPDFDocument(URL(fileURLWithPath: path) as CFURL), doc.numberOfPages > 0 else { return false }
    let pages = (1...min(doc.numberOfPages, maxPages)).compactMap { doc.page(at: $0) }
    let boxes = pages.map { $0.getBoxRect(.mediaBox) }
    let gap: CGFloat = pages.count > 1 ? 24 : 0
    let W = boxes.reduce(0) { $0 + $1.width } + gap * CGFloat(pages.count + 1)
    let H = (boxes.map { $0.height }.max() ?? 0) + gap * 2
    let rep = canvas(Int(W), Int(H), scale: scale) { cg in
        color(pages.count > 1 ? 0x3A3A3C : 0xFFFFFF).setFill(); CGRect(x: 0, y: 0, width: W, height: H).fill()
        var x = gap
        for (i, p) in pages.enumerated() {
            let b = boxes[i]
            color(0xFFFFFF).setFill(); CGRect(x: x, y: gap, width: b.width, height: b.height).fill()
            cg.saveGState()
            // Undo the page flip for PDF drawing (PDF space has y up).
            cg.translateBy(x: x, y: gap + b.height)
            cg.scaleBy(x: 1, y: -1)
            cg.translateBy(x: -b.minX, y: -b.minY)
            cg.drawPDFPage(p)
            cg.restoreGState()
            x += b.width + gap
        }
    }
    guard let rep else { return false }
    return savePNG(rep, out)
}

let mode = CommandLine.arguments.dropFirst().first ?? "chart"
let input = readJSON()
let ok = mode == "montage" ? montage(input) : mode == "pdf" ? pdfPages(input) : chart(input)
if ok { print((input["out"] as? String) ?? "") } else { FileHandle.standardError.write("jarvis-chart: couldn't render\n".data(using: .utf8)!) }
exit(ok ? 0 : 1)
