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

        // Jarvis asleep: the notch orb, eyes closed, breathing slowly.
        let d = 26 * scale
        orb.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        orb.cornerRadius = d / 2
        orb.position = CGPoint(x: b.midX, y: b.height * 0.1)
        root.addSublayer(orb)
        for dx in [-0.21, 0.21] {
            let lid = CALayer()
            lid.bounds = CGRect(x: 0, y: 0, width: d * 0.19, height: d * 0.07)
            lid.cornerRadius = d * 0.035
            lid.backgroundColor = NSColor(srgbRed: 0.04, green: 0.06, blue: 0.12, alpha: 1).cgColor
            lid.position = CGPoint(x: d / 2 + d * dx, y: d * 0.44)
            orb.addSublayer(lid)
        }
        let breathe = CABasicAnimation(keyPath: "transform.scale")
        breathe.fromValue = 1.0
        breathe.toValue = 1.06
        breathe.duration = 3.2
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        orb.add(breathe, forKey: "breathe")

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
        dayLine.frame = CGRect(x: 0, y: b.height * 0.16, width: b.width, height: 22 * scale)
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
            if remaining == 0 {
                dayLine.stringValue = "Nothing else on the calendar today"
            } else {
                let next = (snapshot["next"] as? String).map { " · next at \($0)" } ?? ""
                dayLine.stringValue = "\(remaining) meeting\(remaining == 1 ? "" : "s") left today\(next)"
            }
        }
    }

    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }
}
