// Jarvis Glow — a lock-screen companion for Jarvis.
//
// macOS doesn't let apps draw on the lock screen; a screen saver is the sanctioned
// surface, and it *is* the lock screen when "Require password after screen saver begins"
// is set to Immediately. Shows: a slow aurora in the colours of the current daylight
// phase, a large thin clock, the date, the quote of the day, a privacy-safe line about
// the rest of the day (count + next time, never titles), and Jarvis asleep.
//
// Cost: the aurora and the sleeping orb are Core Animation (GPU-composited, no per-frame
// CPU drawing); the CPU wakes once a second to update the clock.

import ScreenSaver
import QuartzCore
import IOKit.ps

@objc(JarvisGlowView)
final class JarvisGlowView: ScreenSaverView {
    private let photo = CALayer()          // slideshow: slow drift + crossfade
    private let shade = CAGradientLayer()   // keeps the clock readable over any photo
    private var photos: [URL] = []
    private var photoIndex = 0
    private var lastPhotoChange = Date.distantPast
    private let aurora = CALayer()
    private var blobs: [CAGradientLayer] = []
    private let clock = NSTextField(labelWithString: "")
    private let dateLine = NSTextField(labelWithString: "")
    private let quoteText = NSTextField(wrappingLabelWithString: "")
    private let quoteAuthor = NSTextField(labelWithString: "")
    private let dayLine = NSTextField(labelWithString: "")
    private let orb = CALayer()
    private let reactor = CALayer()
    private var reactorStrokes: [CAShapeLayer] = []
    private let statusLine = NSTextField(labelWithString: "")
    private var snapshot: [String: Any] = [:]
    private var phase = ""

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1.0
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        loadSnapshot()
        build()
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Data

    private func loadSnapshot() {
        guard let url = Bundle(for: Self.self).url(forResource: "snapshot", withExtension: "json"),
              let d = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        // A stale snapshot (from another day) shows no day line.
        if let g = obj["generated"] as? String, let date = ISO8601DateFormatter().date(from: g),
           !Calendar.current.isDateInToday(date) {
            snapshot = ["quote": obj["quote"] as Any, "author": obj["author"] as Any,
                        "lat": obj["lat"] as Any, "lon": obj["lon"] as Any]
        } else {
            snapshot = obj
        }
    }

    private static let fallbackQuotes: [(String, String)] = [
        ("Less, but better.", "Dieter Rams"),
        ("Rest is not idleness.", "John Lubbock"),
        ("Well begun is half done.", "Aristotle"),
        ("Be quick, but don't hurry.", "John Wooden"),
    ]

    // MARK: Daylight (same rules as the notch; see DESIGN.md)

    private func currentPhase(_ now: Date = Date()) -> String {
        let lat = snapshot["lat"] as? Double ?? 25
        let lon = snapshot["lon"] as? Double ?? Double(TimeZone.current.secondsFromGMT()) / 3600 * 15
        guard let s = Self.sun(date: now, lat: lat, lon: lon) else { return "day" }
        let t = now.timeIntervalSince1970, r = s.0.timeIntervalSince1970, st = s.1.timeIntervalSince1970
        if abs(t - r) <= 2700 { return "dawn" }
        if t > r && t < st - 3600 { return "day" }
        if t >= st - 3600 && t < st { return "golden" }
        if t >= st && t < st + 2700 { return "dusk" }
        return "night"
    }

    private static func sun(date: Date, lat: Double, lon: Double) -> (Date, Date)? {
        let rad = Double.pi / 180
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
        let jd = noon.timeIntervalSince1970 / 86400 + 2440587.5
        let n = (jd - 2451545.0 + 0.0008).rounded()
        let jStar = n - lon / 360
        let m = (357.5291 + 0.98560028 * jStar).truncatingRemainder(dividingBy: 360)
        let c = 1.9148 * sin(m * rad) + 0.02 * sin(2 * m * rad) + 0.0003 * sin(3 * m * rad)
        let lambda = (m + c + 180 + 102.9372).truncatingRemainder(dividingBy: 360)
        let transit = 2451545.0 + jStar + 0.0053 * sin(m * rad) - 0.0069 * sin(2 * lambda * rad)
        let decl = asin(sin(lambda * rad) * sin(23.4397 * rad))
        let cosW = (sin(-0.833 * rad) - sin(lat * rad) * sin(decl)) / (cos(lat * rad) * cos(decl))
        guard cosW > -1, cosW < 1 else { return nil }
        let w = acos(cosW) / rad
        func d(_ j: Double) -> Date { Date(timeIntervalSince1970: (j - 2440587.5) * 86400) }
        return (d(transit - w / 360), d(transit + w / 360))
    }

    /// Two colours per phase: the accent and a deeper companion for the aurora.
    private func palette(_ p: String) -> [NSColor] {
        func c(_ r: Double, _ g: Double, _ b: Double) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
        switch p {
        case "dawn": return [c(1.0, 0.72, 0.55), c(0.55, 0.42, 0.85)]
        case "golden": return [c(1.0, 0.70, 0.36), c(0.85, 0.35, 0.40)]
        case "dusk": return [c(0.86, 0.55, 0.95), c(0.35, 0.30, 0.80)]
        case "night": return [c(0.55, 0.62, 1.0), c(0.18, 0.22, 0.55)]
        default: return [c(0.42, 0.84, 1.0), c(0.30, 0.45, 0.95)]
        }
    }

    // MARK: Layout

    private func build() {
        guard let root = layer else { return }
        let b = bounds
        // Photos bundled at install (system wallpapers + ~/Pictures/Jarvis); none → aurora only.
        if let dir = Bundle(for: Self.self).resourceURL?.appendingPathComponent("Images") {
            photos = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { ["heic", "jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
            if !photos.isEmpty { photoIndex = day % photos.count }
        }
        photo.frame = b.insetBy(dx: -b.width * 0.06, dy: -b.height * 0.06)
        photo.contentsGravity = .resizeAspectFill
        photo.opacity = 0.9
        root.addSublayer(photo)
        shade.frame = b
        shade.colors = [NSColor.black.withAlphaComponent(0.25).cgColor, NSColor.black.withAlphaComponent(0.55).cgColor,
                        NSColor.black.withAlphaComponent(0.75).cgColor]
        shade.locations = [0, 0.55, 1]
        root.addSublayer(shade)
        aurora.frame = b
        aurora.compositingFilter = "screenBlendMode"
        root.addSublayer(aurora)
        // Three soft light pools drifting on long, unrelated periods.
        for i in 0..<3 {
            let g = CAGradientLayer()
            g.type = .radial
            g.startPoint = CGPoint(x: 0.5, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 1)
            let size = max(b.width, b.height) * (0.75 - CGFloat(i) * 0.12)
            g.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            g.position = CGPoint(x: b.width * [0.25, 0.75, 0.5][i], y: b.height * [0.35, 0.6, 0.15][i])
            g.opacity = [0.38, 0.28, 0.2][i]
            aurora.addSublayer(g)
            blobs.append(g)
            let drift = CABasicAnimation(keyPath: "position")
            drift.toValue = NSValue(point: CGPoint(x: b.width * [0.6, 0.35, 0.7][i], y: b.height * [0.55, 0.3, 0.45][i]))
            drift.duration = [83, 61, 97][i]
            drift.autoreverses = true
            drift.repeatCount = .infinity
            drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            g.add(drift, forKey: "drift")
        }

        let scale = b.height / 900
        func style(_ f: NSTextField, _ font: NSFont, _ alpha: CGFloat) {
            f.font = font
            f.textColor = NSColor.white.withAlphaComponent(alpha)
            f.alignment = .center
            f.isBezeled = false
            f.drawsBackground = false
            addSubview(f)
        }
        style(clock, .monospacedDigitSystemFont(ofSize: 150 * scale, weight: .ultraLight), 0.92)
        style(dateLine, .systemFont(ofSize: 20 * scale, weight: .medium), 0.6)
        let serif = NSFont.systemFont(ofSize: 24 * scale, weight: .regular).fontDescriptor
            .withDesign(.serif)?.withSymbolicTraits(.italic)
        style(quoteText, NSFont(descriptor: serif ?? NSFont.systemFont(ofSize: 24).fontDescriptor, size: 24 * scale)
              ?? .systemFont(ofSize: 24 * scale), 0.82)
        quoteText.maximumNumberOfLines = 3
        style(quoteAuthor, .systemFont(ofSize: 14 * scale, weight: .medium), 0.45)
        style(dayLine, .systemFont(ofSize: 15 * scale, weight: .medium), 0.5)

        // Jarvis asleep, as a hologram: the reactor from the notch, large and slow. A breathing core with
        // closed eyes, a 10-segment ring, 48 ticks, a hairline ring and two arcs turning opposite ways.
        let R = 64 * scale
        reactor.bounds = CGRect(x: 0, y: 0, width: R * 2, height: R * 2)
        reactor.position = CGPoint(x: b.midX, y: b.height * 0.1 + R * 0.6)
        root.addSublayer(reactor)
        let c = CGPoint(x: R, y: R)
        func ring(_ r: CGFloat, width w: CGFloat, alpha: Float, dash: [NSNumber]? = nil) -> CAShapeLayer {
            let l = CAShapeLayer()
            l.frame = reactor.bounds
            l.path = CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), transform: nil)
            l.fillColor = nil
            l.lineWidth = w
            l.lineDashPattern = dash
            l.opacity = alpha
            reactor.addSublayer(l)
            reactorStrokes.append(l)
            return l
        }
        // 48 ticks
        let ticks = ring(R * 0.98, width: 3 * scale, alpha: 0.35, dash: [NSNumber(value: Double(1.2 * scale)), NSNumber(value: Double(2 * .pi * R * 0.98 / 48 - 1.2 * scale))])
        _ = ticks
        // 10 segments
        let seg = 2 * .pi * R * 0.8 / 10
        _ = ring(R * 0.8, width: 4 * scale, alpha: 0.7, dash: [NSNumber(value: Double(seg * 0.78)), NSNumber(value: Double(seg * 0.22))])
        _ = ring(R * 0.62, width: 0.8 * scale, alpha: 0.4)
        // Two counter-rotating arcs
        for (i, r) in [R * 0.9, R * 0.7].enumerated() {
            let arc = CAShapeLayer()
            arc.frame = reactor.bounds
            let path = CGMutablePath()
            path.addArc(center: c, radius: r, startAngle: 0, endAngle: .pi * (i == 0 ? 0.55 : 0.4), clockwise: false)
            arc.path = path
            arc.fillColor = nil
            arc.lineWidth = 1.6 * scale
            arc.lineCap = .round
            arc.opacity = 0.85
            reactor.addSublayer(arc)
            reactorStrokes.append(arc)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = (i == 0 ? 1 : -1) * 2 * Double.pi
            spin.duration = i == 0 ? 38 : 27
            spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")
        }
        // The core: soft emitted light, eyes closed.
        let d = R * 0.7
        orb.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        orb.cornerRadius = d / 2
        orb.position = c
        orb.shadowOpacity = 0.9
        orb.shadowRadius = 18 * scale
        orb.shadowOffset = .zero
        reactor.addSublayer(orb)
        for dx in [-0.19, 0.19] {
            let lid = CALayer()
            lid.bounds = CGRect(x: 0, y: 0, width: d * 0.17, height: d * 0.055)
            lid.cornerRadius = d * 0.027
            lid.backgroundColor = NSColor(srgbRed: 0.04, green: 0.06, blue: 0.12, alpha: 1).cgColor
            lid.position = CGPoint(x: d / 2 + d * dx, y: d * 0.46)
            orb.addSublayer(lid)
        }
        let breathe = CABasicAnimation(keyPath: "transform.scale")
        breathe.fromValue = 1.0
        breathe.toValue = 1.07
        breathe.duration = 3.6
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        orb.add(breathe, forKey: "breathe")
        let glow = CABasicAnimation(keyPath: "opacity")
        glow.fromValue = 0.75
        glow.toValue = 1.0
        glow.duration = 3.6
        glow.autoreverses = true
        glow.repeatCount = .infinity
        reactor.add(glow, forKey: "glow")
        style(statusLine, .systemFont(ofSize: 13 * scale, weight: .medium), 0.42)

        layoutText()
    }

    private func layoutText() {
        let b = bounds, scale = b.height / 900
        let width = min(b.width * 0.56, 760 * scale)
        let clockH = 170 * scale
        let clockY = b.height * 0.5
        clock.frame = CGRect(x: 0, y: clockY, width: b.width, height: clockH)
        dateLine.frame = CGRect(x: 0, y: clockY - 34 * scale, width: b.width, height: 28 * scale)
        // Quote block sized to its text, author right under it.
        let qh = max(30 * scale, quoteText.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        let quoteTop = b.height * 0.36
        quoteText.frame = CGRect(x: (b.width - width) / 2, y: quoteTop - qh, width: width, height: qh)
        quoteAuthor.frame = CGRect(x: 0, y: quoteTop - qh - 28 * scale, width: b.width, height: 20 * scale)
        dayLine.frame = CGRect(x: 0, y: quoteTop - qh - 66 * scale, width: b.width, height: 22 * scale)   // under the author
        statusLine.frame = CGRect(x: 0, y: b.height * 0.03, width: b.width, height: 18 * scale)
    }

    // MARK: Ticking

    override func animateOneFrame() {
        update()
        if !photos.isEmpty, Date().timeIntervalSince(lastPhotoChange) > 45 { nextPhoto() }
    }

    /// Downsampled decode (screen size) so a 6K HEIC doesn't cost hundreds of MB.
    private func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: Int(max(bounds.width, bounds.height) * 2.2),
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    private func nextPhoto() {
        lastPhotoChange = Date()
        guard let img = load(photos[photoIndex % photos.count]) else { photoIndex += 1; return }
        photoIndex += 1
        let fade = CATransition(); fade.type = .fade; fade.duration = 2.5
        photo.add(fade, forKey: "fade")
        photo.contents = img
        // Ken Burns: a slow push and drift over the photo's 45 s.
        let b = bounds
        let zoom = CABasicAnimation(keyPath: "transform.scale")
        zoom.fromValue = 1.0; zoom.toValue = 1.07; zoom.duration = 47
        let drift = CABasicAnimation(keyPath: "position")
        let dx = (photoIndex % 2 == 0 ? 1 : -1) * b.width * 0.03
        drift.fromValue = NSValue(point: CGPoint(x: b.midX - dx, y: b.midY))
        drift.toValue = NSValue(point: CGPoint(x: b.midX + dx, y: b.midY + b.height * 0.015))
        drift.duration = 47
        for a in [zoom, drift] { a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut); a.fillMode = .forwards; a.isRemovedOnCompletion = false }
        photo.add(zoom, forKey: "zoom"); photo.add(drift, forKey: "drift")
    }

    private func update() {
        let now = Date()
        let tf = DateFormatter(); tf.dateFormat = "HH:mm"
        clock.stringValue = tf.string(from: now)
        let df = DateFormatter(); df.dateFormat = "EEEE d MMMM"
        dateLine.stringValue = df.string(from: now)

        let p = currentPhase(now)
        if p != phase {
            phase = p
            let pal = palette(p)
            for (i, g) in blobs.enumerated() {
                let col = pal[i % pal.count]
                g.colors = [col.withAlphaComponent(1).cgColor, col.withAlphaComponent(0).cgColor]
            }
            orb.backgroundColor = pal[0].cgColor
            orb.shadowColor = pal[0].cgColor
            reactorStrokes.forEach { $0.strokeColor = pal[0].cgColor }
            aurora.opacity = photos.isEmpty ? (p == "night" ? 0.85 : 1) : 0.45
        }

        if quoteText.stringValue.isEmpty {
            if let q = snapshot["quote"] as? String {
                quoteText.stringValue = "“\(q)”"
                quoteAuthor.stringValue = snapshot["author"] as? String ?? ""
            } else {
                let day = Calendar.current.ordinality(of: .day, in: .era, for: now) ?? 0
                let q = Self.fallbackQuotes[day % Self.fallbackQuotes.count]
                quoteText.stringValue = "“\(q.0)”"
                quoteAuthor.stringValue = q.1
            }
            layoutText()
        }
        if let remaining = snapshot["remaining"] as? Int {
            // Privacy: counts and times only — never titles or names (anyone can see a lock screen).
            var next = (snapshot["next"] as? String).map { " · next at \($0)" } ?? ""
            if let iso = snapshot["nextStart"] as? String, let start = ISO8601DateFormatter().date(from: iso) {
                let mins = Int(start.timeIntervalSince(now) / 60)
                if mins >= 0 && mins < 120 { next += mins == 0 ? " · starting now" : " · in \(mins) min" }
            }
            if remaining == 0 {
                dayLine.stringValue = "Nothing else on the calendar today"
            } else {
                dayLine.stringValue = "\(remaining) meeting\(remaining == 1 ? "" : "s") left today\(next)"
            }
        }
        var bits: [String] = []
        if let pct = Self.battery() { bits.append("Battery \(pct)%") }
        if snapshot["listening"] as? Bool == true { bits.append("Say \u{201C}Hey Jarvis\u{201D}: the time and the date work while locked") }
        statusLine.stringValue = bits.joined(separator: "   ·   ")
    }

    /// Internal battery percentage (nil on a desktop).
    static func battery() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return cur * 100 / max
        }
        return nil
    }

    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }
}
