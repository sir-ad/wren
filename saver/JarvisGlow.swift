// Jarvis Glow — a lock-screen companion for Jarvis.
//
// macOS doesn't let apps draw on the lock screen; a screen saver is the sanctioned
// surface, and it *is* the lock screen when "Require password after screen saver begins"
// is set to Immediately.
//
// The world is DESIGN.md's: black, and light is the material. A slow horizon of light in the
// colour of the current daylight phase rises from the bottom edge; Jarvis sleeps above a large
// thin clock; one line about the rest of the day in the accent (counts and times only, never
// titles); the quote of the day as a quiet footer. Your own photos (~/Pictures/Jarvis) replace
// the black field if you add any; stock wallpapers are never used.
//
// Cost: the light and the sleeping reactor are Core Animation (GPU-composited, no per-frame CPU
// drawing); the CPU wakes once a second for the clock. Every minute the composition shifts a few
// points so nothing burns in.

import ScreenSaver
import QuartzCore
import IOKit.ps

@objc(JarvisGlowView)
final class JarvisGlowView: ScreenSaverView {
    private let photo = CALayer()           // your photos, if any: slow drift + crossfade
    private let shade = CAGradientLayer()   // keeps text readable over a photo
    private var photos: [URL] = []
    private var photoIndex = 0
    private var lastPhotoChange = Date.distantPast

    private let light = CALayer()            // the horizon and a faint high glow
    private let horizon = CAGradientLayer()
    private let horizonCore = CAGradientLayer()
    private let high = CAGradientLayer()

    private let content = NSView()           // everything that drifts against burn-in
    private let clock = NSTextField(labelWithString: "")
    private let dateLine = NSTextField(labelWithString: "")
    private let dayLine = NSTextField(labelWithString: "")
    private let quoteText = NSTextField(wrappingLabelWithString: "")
    private let quoteAuthor = NSTextField(labelWithString: "")
    private let cornerLeft = NSTextField(labelWithString: "")
    private let cornerRight = NSTextField(labelWithString: "")
    private let reactor = CALayer()
    private let orb = CALayer()
    private var reactorStrokes: [CAShapeLayer] = []

    private var snapshot: [String: Any] = [:]
    private var phase = ""
    private var accent = NSColor.white
    private var lastShift = Date()
    private var shiftStep = 0
    private var isBuilt = false

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1.0
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    // The layers, photo and text are built when the saver starts and freed when it stops: legacyScreenSaver
    // held 2.1 GB after ten days with no teardown (audit F20). A stopped view keeps only its black background.
    override func startAnimation() {
        super.startAnimation()
        if !isBuilt { loadSnapshot(); build(); isBuilt = true }
        update()
    }

    override func stopAnimation() {
        super.stopAnimation()
        if isBuilt { teardown(); isBuilt = false }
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
        if let p = ProcessInfo.processInfo.environment["JARVIS_GLOW_PHASE"] { return p }   // previews only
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

    /// The phase accent (DESIGN.md) and a deeper companion for the horizon's outer light.
    private func palette(_ p: String) -> (accent: NSColor, deep: NSColor) {
        func c(_ r: Double, _ g: Double, _ b: Double) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
        switch p {
        case "dawn": return (c(1.0, 0.72, 0.55), c(0.55, 0.30, 0.50))     // peach over plum
        case "golden": return (c(1.0, 0.70, 0.36), c(0.62, 0.22, 0.20))   // amber over ember
        case "dusk": return (c(0.86, 0.55, 0.95), c(0.30, 0.18, 0.55))    // rose violet over indigo
        case "night": return (c(0.55, 0.62, 1.0), c(0.16, 0.20, 0.56))    // moon over deep navy
        default: return (c(0.42, 0.84, 1.0), c(0.10, 0.30, 0.62))         // ion over sea
        }
    }

    // MARK: Layout

    private var scale: CGFloat { bounds.height / 900 }

    private func build() {
        guard let root = layer else { return }
        let b = bounds

        // Your photos (bundled from ~/Pictures/Jarvis at install). None: the black field and its light.
        if let dir = Bundle(for: Self.self).resourceURL?.appendingPathComponent("Images") {
            photos = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { ["heic", "jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
            if !photos.isEmpty { photoIndex = day % photos.count }
        }
        if !photos.isEmpty {
            photo.frame = b.insetBy(dx: -b.width * 0.06, dy: -b.height * 0.06)
            photo.contentsGravity = .resizeAspectFill
            root.addSublayer(photo)
            // Layer space runs bottom-up here: darkest at the bottom (quote), lighter behind the clock.
            shade.frame = b
            shade.startPoint = CGPoint(x: 0.5, y: 0); shade.endPoint = CGPoint(x: 0.5, y: 1)
            shade.colors = [0.82, 0.55, 0.42, 0.5].map { NSColor.black.withAlphaComponent($0).cgColor }
            shade.locations = [0, 0.3, 0.6, 1]
            root.addSublayer(shade)
        }

        // The light: a wide horizon rising from below the bottom edge, a brighter core in it, and a faint
        // glow high on the left. They breathe and drift on long, unrelated periods.
        light.frame = b
        root.addSublayer(light)
        for g in [horizon, horizonCore, high] { g.type = .radial; g.startPoint = CGPoint(x: 0.5, y: 0.5); g.endPoint = CGPoint(x: 1, y: 1); light.addSublayer(g) }
        horizon.bounds = CGRect(x: 0, y: 0, width: b.width * 1.9, height: b.height * 1.1)
        horizon.position = CGPoint(x: b.midX, y: -b.height * 0.12)
        horizonCore.bounds = CGRect(x: 0, y: 0, width: b.width * 1.1, height: b.height * 0.55)
        horizonCore.position = CGPoint(x: b.midX, y: -b.height * 0.04)
        high.bounds = CGRect(x: 0, y: 0, width: b.width * 0.9, height: b.width * 0.9)
        high.position = CGPoint(x: b.width * 0.12, y: b.height * 1.02)
        func loop(_ l: CALayer, _ key: String, from: Any, to: Any, _ secs: CFTimeInterval) {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from; a.toValue = to; a.duration = secs
            a.autoreverses = true; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            l.add(a, forKey: key)
        }
        loop(horizon, "opacity", from: 0.75, to: 1.0, 23)
        loop(horizonCore, "opacity", from: 0.55, to: 0.9, 17)
        loop(horizonCore, "position", from: NSValue(point: CGPoint(x: b.midX - b.width * 0.08, y: -b.height * 0.04)),
             to: NSValue(point: CGPoint(x: b.midX + b.width * 0.08, y: -b.height * 0.02)), 71)
        loop(high, "opacity", from: 0.25, to: 0.5, 41)

        // Text and the sleeping reactor live in one view that drifts a few points a minute (burn-in).
        content.frame = b
        content.wantsLayer = true
        addSubview(content)
        func style(_ f: NSTextField, _ font: NSFont, _ alpha: CGFloat, align: NSTextAlignment = .center) {
            f.font = font
            f.textColor = NSColor.white.withAlphaComponent(alpha)
            f.alignment = align
            f.isBezeled = false
            f.drawsBackground = false
            content.addSubview(f)
        }
        let s = scale
        style(clock, .monospacedDigitSystemFont(ofSize: 168 * s, weight: .thin), 0.94)
        style(dateLine, .systemFont(ofSize: 19 * s, weight: .medium), 0.66)
        style(dayLine, .monospacedDigitSystemFont(ofSize: 15 * s, weight: .semibold), 0.9)
        let serif = NSFont.systemFont(ofSize: 20 * s, weight: .regular).fontDescriptor.withDesign(.serif)?.withSymbolicTraits(.italic)
        style(quoteText, NSFont(descriptor: serif ?? NSFont.systemFont(ofSize: 20).fontDescriptor, size: 20 * s) ?? .systemFont(ofSize: 20 * s), 0.74)
        quoteText.maximumNumberOfLines = 2
        style(quoteAuthor, .systemFont(ofSize: 13 * s, weight: .medium), 0.5)
        style(cornerLeft, .systemFont(ofSize: 12 * s, weight: .medium), 0.5, align: .left)
        style(cornerRight, .monospacedDigitSystemFont(ofSize: 12 * s, weight: .medium), 0.5, align: .right)
        buildReactor()
        layoutText()
    }

    /// Jarvis asleep: the notch's reactor, larger and slow. A breathing core with closed eyes, a 10-segment
    /// ring, 48 ticks, a hairline ring and two arcs turning opposite ways.
    private func buildReactor() {
        guard let host = content.layer else { return }
        let R = 40 * scale
        reactor.bounds = CGRect(x: 0, y: 0, width: R * 2, height: R * 2)
        host.addSublayer(reactor)
        let c = CGPoint(x: R, y: R)
        func ring(_ r: CGFloat, width w: CGFloat, alpha: Float, dash: [NSNumber]? = nil) {
            let l = CAShapeLayer()
            l.frame = reactor.bounds
            l.path = CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), transform: nil)
            l.fillColor = nil; l.lineWidth = w; l.lineDashPattern = dash; l.opacity = alpha
            reactor.addSublayer(l)
            reactorStrokes.append(l)
        }
        ring(R * 0.98, width: 2.4 * scale, alpha: 0.35,
             dash: [NSNumber(value: Double(1.1 * scale)), NSNumber(value: Double(2 * .pi * R * 0.98 / 48 - 1.1 * scale))])
        let seg = 2 * .pi * R * 0.8 / 10
        ring(R * 0.8, width: 3 * scale, alpha: 0.7, dash: [NSNumber(value: Double(seg * 0.78)), NSNumber(value: Double(seg * 0.22))])
        ring(R * 0.62, width: 0.8 * scale, alpha: 0.4)
        for (i, r) in [R * 0.9, R * 0.7].enumerated() {
            let arc = CAShapeLayer()
            arc.frame = reactor.bounds
            let path = CGMutablePath()
            path.addArc(center: c, radius: r, startAngle: 0, endAngle: .pi * (i == 0 ? 0.55 : 0.4), clockwise: false)
            arc.path = path; arc.fillColor = nil; arc.lineWidth = 1.4 * scale; arc.lineCap = .round; arc.opacity = 0.8
            reactor.addSublayer(arc)
            reactorStrokes.append(arc)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0; spin.toValue = (i == 0 ? 1 : -1) * 2 * Double.pi
            spin.duration = i == 0 ? 38 : 27; spin.repeatCount = .infinity
            arc.add(spin, forKey: "spin")
        }
        let d = R * 0.7
        orb.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        orb.cornerRadius = d / 2
        orb.position = c
        orb.shadowOpacity = 0.9; orb.shadowRadius = 16 * scale; orb.shadowOffset = .zero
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
        breathe.fromValue = 1.0; breathe.toValue = 1.07; breathe.duration = 3.6
        breathe.autoreverses = true; breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        orb.add(breathe, forKey: "breathe")
        let glow = CABasicAnimation(keyPath: "opacity")
        glow.fromValue = 0.7; glow.toValue = 1.0; glow.duration = 3.6
        glow.autoreverses = true; glow.repeatCount = .infinity
        reactor.add(glow, forKey: "glow")
    }

    /// One centred column, top to bottom: Jarvis asleep, the clock, the date, the day line in the accent.
    /// The quote is a footer; battery and listening sit quietly in the bottom corners.
    private func layoutText() {
        let b = bounds, s = scale
        let clockH = 180 * s
        let clockY = b.height * 0.47                          // the clock's frame bottom
        clock.frame = CGRect(x: 0, y: clockY, width: b.width, height: clockH)
        reactor.position = CGPoint(x: b.midX, y: clockY + clockH + 34 * s)
        dateLine.frame = CGRect(x: 0, y: clockY - 22 * s, width: b.width, height: 26 * s)
        dayLine.frame = CGRect(x: 0, y: clockY - 56 * s, width: b.width, height: 22 * s)

        let width = min(b.width * 0.6, 820 * s)
        let qh = max(26 * s, quoteText.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        let quoteBottom = b.height * 0.11 + 26 * s
        quoteText.frame = CGRect(x: (b.width - width) / 2, y: quoteBottom, width: width, height: qh)
        quoteAuthor.frame = CGRect(x: 0, y: quoteBottom - 24 * s, width: b.width, height: 18 * s)

        let m = 36 * s
        cornerLeft.frame = CGRect(x: m, y: m * 0.8, width: b.width / 2 - m, height: 18 * s)
        cornerRight.frame = CGRect(x: b.width / 2, y: m * 0.8, width: b.width / 2 - m, height: 18 * s)
    }

    /// Frees everything build() made: the decoded photo, every layer with its animations, and the text.
    private func teardown() {
        photo.contents = nil
        for l in [photo, shade, light, reactor] { detach(l) }
        reactorStrokes.removeAll()
        content.removeFromSuperview()
        quoteText.stringValue = ""
        quoteAuthor.stringValue = ""
        phase = ""
        photos = []
    }

    /// Removes a layer and its sublayers from the tree, stopping their animations first.
    private func detach(_ l: CALayer) {
        l.sublayers?.forEach { detach($0) }
        l.removeAllAnimations()
        l.removeFromSuperlayer()
    }

    // MARK: Ticking

    override func animateOneFrame() {
        update()
        if !photos.isEmpty, Date().timeIntervalSince(lastPhotoChange) > 45 { nextPhoto() }
        if Date().timeIntervalSince(lastShift) > 60 { shift() }
    }

    /// Burn-in guard: walk the whole composition around a small circle, one step a minute.
    private func shift() {
        lastShift = Date()
        shiftStep += 1
        let a = Double(shiftStep) * 0.9, r = 8 * scale
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 4
            content.animator().setFrameOrigin(CGPoint(x: CGFloat(cos(a)) * r, y: CGFloat(sin(a)) * r))
        }
    }

    /// Downsampled decode to the screen's pixel size, so a 6K HEIC doesn't cost hundreds of MB.
    private func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let pixelsPerPoint = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: Int(max(bounds.width, bounds.height) * pixelsPerPoint),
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
        clock.attributedStringValue = NSAttributedString(string: tf.string(from: now), attributes: [
            .font: clock.font as Any, .foregroundColor: clock.textColor as Any,
            .kern: -4 * scale, .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }()])
        let df = DateFormatter(); df.dateFormat = "EEEE d MMMM"
        dateLine.stringValue = df.string(from: now)

        let p = currentPhase(now)
        if p != phase {
            phase = p
            let pal = palette(p)
            accent = pal.accent
            // With a photo behind, the light is a tint; on black it's the whole scene. Night is dimmer.
            let k: CGFloat = photos.isEmpty ? (p == "night" ? 0.9 : 1) : 0.5
            horizon.colors = [pal.deep.withAlphaComponent(0.9 * k).cgColor, pal.deep.withAlphaComponent(0.35 * k).cgColor, pal.deep.withAlphaComponent(0).cgColor]
            horizon.locations = [0, 0.45, 1]
            horizonCore.colors = [pal.accent.withAlphaComponent(0.7 * k).cgColor, pal.accent.withAlphaComponent(0.18 * k).cgColor, pal.accent.withAlphaComponent(0).cgColor]
            horizonCore.locations = [0, 0.5, 1]
            high.colors = [pal.deep.withAlphaComponent(0.5 * k).cgColor, pal.deep.withAlphaComponent(0).cgColor]
            orb.backgroundColor = pal.accent.cgColor
            orb.shadowColor = pal.accent.cgColor
            reactorStrokes.forEach { $0.strokeColor = pal.accent.cgColor }
            dayLine.textColor = pal.accent.withAlphaComponent(0.92)
        }

        if quoteText.stringValue.isEmpty {
            if let q = snapshot["quote"] as? String {
                quoteText.stringValue = "\u{201C}\(q)\u{201D}"
                quoteAuthor.stringValue = snapshot["author"] as? String ?? ""
            } else {
                let day = Calendar.current.ordinality(of: .day, in: .era, for: now) ?? 0
                let q = Self.fallbackQuotes[day % Self.fallbackQuotes.count]
                quoteText.stringValue = "\u{201C}\(q.0)\u{201D}"
                quoteAuthor.stringValue = q.1
            }
            layoutText()
        }
        if let remaining = snapshot["remaining"] as? Int {
            // Privacy: counts and times only, never titles or names (anyone can see a lock screen).
            if remaining == 0 {
                dayLine.stringValue = "Calendar clear for the rest of today"
            } else {
                var line = "\(remaining) meeting\(remaining == 1 ? "" : "s") left"
                if let iso = snapshot["nextStart"] as? String, let start = ISO8601DateFormatter().date(from: iso) {
                    let mins = Int(start.timeIntervalSince(now) / 60)
                    if mins >= 0 && mins < 120 { line += mins == 0 ? " · next starting now" : " · next in \(mins) min" }
                    else if let next = snapshot["next"] as? String { line += " · next at \(next)" }
                } else if let next = snapshot["next"] as? String { line += " · next at \(next)" }
                dayLine.stringValue = line
            }
        } else {
            dayLine.stringValue = ""
        }
        cornerLeft.stringValue = snapshot["listening"] as? Bool == true ? "Listening for \u{201C}Hey Jarvis\u{201D}" : ""
        if let b = Self.battery() {
            cornerRight.stringValue = b.charging ? "Charging · \(b.pct)%" : "\(b.pct)%"
            cornerRight.textColor = (b.pct <= 20 && !b.charging)
                ? NSColor(srgbRed: 1.0, green: 0.74, blue: 0.30, alpha: 0.9) : NSColor.white.withAlphaComponent(0.5)
        } else {
            cornerRight.stringValue = ""
        }
    }

    /// Internal battery percentage and whether it's charging (nil on a desktop).
    static func battery() -> (pct: Int, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return (cur * 100 / max, (d[kIOPSIsChargingKey] as? Bool) ?? false)
        }
        return nil
    }

    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }
}
