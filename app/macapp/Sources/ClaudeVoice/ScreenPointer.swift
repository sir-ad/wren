// ScreenPointer — "click the attach button", "point at the Calendar tab", "where's the Send button".
//
// 1. Accessibility first: search the front window's UI tree for a control with that name. Local,
//    exact and instant; works in native apps and most Electron/web apps.
// 2. Only if that finds nothing: a screenshot of the front window goes to Jev. One request returns a
//    Box (plus "is it visible at all?"); a second request shows Jev the box drawn in red and asks
//    "is the red rectangle around <target>?". Measured on a mock app: right boxes 0.99, wrong 0.01.
//    Acts only at ≥ 0.9.
// 3. Then it clicks, or only points: anything that sends, deletes, leaves, pays, shares, approves… is
//    never clicked by Jarvis. The pointer goes there with a highlight and you click it yourself.
//
// Never in password managers or while macOS has secure input on (a password field is focused).
// The highlight is invisible to screen sharing. Screenshots are taken only on your spoken request.

import AppKit
import Carbon
import ImageIO
import UniformTypeIdentifiers

enum ScreenPointer {
    struct Command: Equatable { var target: String; var click: Bool }

    // MARK: Parse

    static func parse(_ raw: String) -> Command? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: #"(?i)^(hey |ok |okay )?jarvis[,!.]?\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)^(please |can you |could you |would you )"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\s+(please|for me)$"#, with: "", options: .regularExpression)
        let noun = #"( button| link| tab| icon| menu| option| field| box| checkbox)"#
        func m(_ p: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: "^" + p + "$", options: [.caseInsensitive]),
                  let r = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
            return (0..<r.numberOfRanges).map { Range(r.range(at: $0), in: t).map { String(t[$0]) } ?? "" }
        }
        if let g = m(#"(click|tap|press|hit)( on)? (the )?(.{2,40}?)"# + noun + "?") {
            return Command(target: clean(g[4] + g[5]), click: true)
        }
        if let g = m(#"(point (at|to)|highlight|show me) (the )?(.{2,40}?)"# + noun + #"( on (the |my )?screen)?"#) {
            return Command(target: clean(g[4] + g[5]), click: false)
        }
        if let g = m(#"(point (at|to)|highlight) (the )?(.{2,40}?)"#) { return Command(target: clean(g[4]), click: false) }
        if let g = m(#"(where('s| is)) (the )?(.{2,40}?)"# + noun + #"( on (the |my )?screen)?"#) {
            return Command(target: clean(g[4] + g[5]), click: false)
        }
        return nil
    }

    private static func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    /// Never clicked by Jarvis: only pointed at.
    static func isRisky(_ target: String) -> Bool {
        target.lowercased().range(of: #"\b(send|delete|remove|submit|post|pay|buy|purchase|order|checkout|leave|end|hang ?up|accept|decline|share|publish|merge|approve|reject|sign ?out|log ?out|discard|archive|unsubscribe|transfer|confirm|ok|yes|allow|install|update|restart|shut ?down|erase|empty|reply all|forward|invite|deploy|release|reset|revoke|cancel subscription)\b"#,
                                  options: .regularExpression) != nil
    }

    private static let sensitiveApps: Set<String> = ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password",
                                                     "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.LastPass"]

    // MARK: Run (blocking, off the main thread)

    static func run(_ cmd: Command) -> (ok: Bool, line: String) {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier else {
            return (false, "I can't see a front window.")
        }
        if sensitiveApps.contains(bundle) || IsSecureEventInputEnabled() {
            return (false, "That's a password window. I won't touch it.")
        }
        if bundle == Bundle.main.bundleIdentifier { return (false, "Switch to the app first, then ask me.") }
        let name = cmd.target
        var rect: CGRect?
        var axElement: AXUIElement?
        var how = "accessibility"
        if let hit = axFind(name, pid: app.processIdentifier) {
            rect = hit.rect; axElement = hit.element
        } else if cmd.click, let item = AppHands.bestMenu(name, AppHands.menuItems(app).items, voice: false) {
            // Not in the window but a menu command ("click Export as PDF"): press it there, no screenshot.
            // pressMenu refuses risky items itself.
            let o = AppHands.pressMenu(item.path, app: app)
            jarvisLog("pointer: '\(name)' → menu \(item.path.joined(separator: " ▸ ")): \(o.ok ? "pressed" : o.line)")
            return (o.ok, o.line)
        } else if let win = frontWindowFrame(pid: app.processIdentifier),
                  let r = jevFind(name, in: win, bar: cmd.click && !isRisky(name) ? 0.9 : 0.75) {
            rect = r; how = "Jev"
        }
        guard let rect else {
            jarvisLog("pointer: '\(name)' not found in \(app.localizedName ?? bundle)")
            return (false, "I can't find \(name) in \(app.localizedName ?? "that window").")
        }
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        DispatchQueue.main.async { flash(rect) }
        let risky = isRisky(name)
        if cmd.click && !risky {
            if let el = axElement, AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                jarvisLog("pointer: pressed '\(name)' (\(how))")
                return (true, "Done.")
            }
            click(at: centre)
            jarvisLog("pointer: clicked '\(name)' at \(Int(centre.x)),\(Int(centre.y)) (\(how))")
            return (true, "Done.")
        }
        CGWarpMouseCursorPosition(centre)
        CGAssociateMouseAndMouseCursorPosition(1)
        jarvisLog("pointer: pointed at '\(name)' (\(how))\(cmd.click ? ", not clicked: risky" : "")")
        return (true, cmd.click ? "It's under your pointer. That one's yours to click." : "There.")
    }

    // MARK: 1. Accessibility search

    private static let actionableRoles: Set<String> = ["AXButton", "AXLink", "AXTab", "AXRadioButton", "AXMenuItem", "AXMenuButton",
                                                       "AXCheckBox", "AXPopUpButton", "AXTextField", "AXTextArea", "AXComboBox",
                                                       "AXCell", "AXRow", "AXDisclosureTriangle", "AXSearchField", "AXImage"]

    static func axFind(_ target: String, pid: pid_t) -> (rect: CGRect, element: AXUIElement)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        // Electron/Chromium apps (Claude, Slack, Notion, VS Code…) build their web UI tree only when asked.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        guard let win: AXUIElement = ContextReader.copy(app, kAXFocusedWindowAttribute) else { return nil }
        let want = normalise(target)
        let wantWords = want.split(separator: " ").filter { !["button", "link", "tab", "icon", "menu", "option", "field", "box"].contains($0) }
        guard !wantWords.isEmpty else { return nil }
        var best: (score: Int, area: CGFloat, rect: CGRect, el: AXUIElement)?
        var queue: [(AXUIElement, Int)] = [(win, 0)]
        var visited = 0
        let deadline = Date().addingTimeInterval(1.2)
        while !queue.isEmpty, visited < 4000, Date() < deadline {
            let (el, depth) = queue.removeFirst()
            visited += 1
            let role: String = ContextReader.copy(el, kAXRoleAttribute) ?? ""
            if actionableRoles.contains(role), let r = frame(el), r.width > 2, r.height > 2 {
                let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, "AXPlaceholderValue"]
                    .compactMap { (ContextReader.copy(el, $0) as String?) }
                    + (role == "AXButton" || role == "AXTab" ? [(ContextReader.copy(el, kAXValueAttribute) as String?) ?? ""] : [])
                for l in labels.map(normalise) where !l.isEmpty {
                    let s = l == wantWords.joined(separator: " ") ? 3 : l.contains(wantWords.joined(separator: " ")) ? 2
                        : wantWords.allSatisfy({ l.contains($0) }) ? 1 : 0
                    guard s > 0, l.count <= max(40, want.count * 3) else { continue }
                    let area = r.width * r.height
                    if best == nil || s > best!.score || (s == best!.score && area < best!.area) { best = (s, area, r, el) }
                }
            }
            if depth < 30, let kids: [AXUIElement] = ContextReader.copy(el, kAXChildrenAttribute) {
                queue.append(contentsOf: kids.prefix(200).map { ($0, depth + 1) })
            }
        }
        return best.map { ($0.rect, $0.el) }
    }

    private static func normalise(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: #"[^a-z0-9 ]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static func frame(_ el: AXUIElement) -> CGRect? {
        guard let pv: AXValue = ContextReader.copy(el, kAXPositionAttribute),
              let sv: AXValue = ContextReader.copy(el, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(pv, .cgPoint, &p), AXValueGetValue(sv, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func frontWindowFrame(pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let win: AXUIElement = ContextReader.copy(app, kAXFocusedWindowAttribute) else { return nil }
        return frame(win)
    }

    // MARK: 2. Jev on a screenshot

    /// Box on the front window, then a check of that box drawn in red. Global top-left rect, or nil.
    static func jevFind(_ target: String, in window: CGRect, bar: Double = 0.9) -> CGRect? {
        guard Jev.isAvailable else { return nil }
        // Jev needs 280–1568 px a side: tiny windows are shot with their surroundings.
        var area = window
        if area.width < 300 || area.height < 300 { area = area.insetBy(dx: -max(0, (320 - area.width) / 2), dy: -max(0, (320 - area.height) / 2)) }
        guard let shot = capture(area), let frac = jevLocate(target, in: shot, bar: bar) else { return nil }
        return CGRect(x: area.minX + frac.minX * area.width, y: area.minY + frac.minY * area.height,
                      width: frac.width * area.width, height: frac.height * area.height)
    }

    /// Where `target` is in the image, as fractions (top-left origin), only if Jev's own check agrees.
    /// `bar`: 0.9 to click, 0.75 to only point (a near miss costs nothing when you do the clicking).
    static func jevLocate(_ target: String, in shot: CGImage, bar: Double = 0.9) -> CGRect? {
        guard let first = box(target, in: shot, askVisible: true) else { return nil }
        let p1 = check(target, frac: first, in: shot)
        if p1 >= bar { return first }
        guard p1 >= 0.3 else { return nil }
        // Close but not confirmed: look again, zoomed in around that spot (small controls get more pixels).
        let W = Double(shot.width), H = Double(shot.height)
        let side = max(0.18, max(first.width, first.height) * 4)
        let zx = max(0, min(1 - min(1, side * H / W), first.midX - side * H / W / 2)), zy = max(0, min(1 - side, first.midY - side / 2))
        let zoom = CGRect(x: zx, y: zy, width: min(1, side * H / W), height: min(1, side))
        guard let crop = shot.cropping(to: CGRect(x: zoom.minX * W, y: zoom.minY * H, width: zoom.width * W, height: zoom.height * H)),
              let inner = box(target, in: crop, askVisible: false) else { return nil }
        let refined = CGRect(x: zoom.minX + inner.minX * zoom.width, y: zoom.minY + inner.minY * zoom.height,
                             width: inner.width * zoom.width, height: inner.height * zoom.height)
        return check(target, frac: refined, in: shot) >= bar ? refined : nil
    }

    private static func box(_ target: String, in img: CGImage, askVisible: Bool) -> CGRect? {
        guard let jpg = jpeg(img, maxSide: 1440, mark: nil) else { return nil }
        let ref = "screen-\(UUID().uuidString.prefix(8))"
        var qs = ["where": Jev.box("Locate \(target) in `screen`.")]
        if askVisible { qs["visible"] = Jev.noul("Is \(target) visible in `screen`?") }
        guard let a = Jev.ask(state: ["screen": ref], questions: qs, images: [ref: jpg], timeout: 6, purpose: "screen box"),
              !askVisible || (a["visible"]?.noul ?? 0) >= 0.5, let b = a["where"]?.box else { return nil }
        return CGRect(x: b.left, y: b.top, width: max(0.002, b.right - b.left), height: max(0.002, b.bottom - b.top))
    }

    /// Jev looks at the screenshot with the box drawn in red: is that the target?
    private static func check(_ target: String, frac: CGRect, in shot: CGImage) -> Double {
        guard let marked = jpeg(shot, maxSide: 1440, mark: frac) else { return 0 }
        let mref = "marked-\(UUID().uuidString.prefix(8))"
        let p = Jev.ask(state: "A screenshot of a Mac app with one red rectangle drawn on it.",
                        questions: ["ok": Jev.noul("In this screenshot: \(mref) — is the red rectangle drawn around \(target) (and not around something else)?")],
                        images: [mref: marked], timeout: 6, purpose: "screen box check")?["ok"]?.noul ?? 0
        jarvisLog(String(format: "pointer: Jev box for '%@' checked %.2f", target, p))
        return p
    }

    /// The given global rect (points, top-left origin), via the system screenshot tool.
    static func capture(_ r: CGRect) -> CGImage? {
        let path = NSTemporaryDirectory() + "jarvis-pointer-\(UUID().uuidString).png"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let rr = "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"
        let res = runProcess("/usr/sbin/screencapture", ["-x", "-o", "-t", "png", "-R", rr, path], timeout: 5)
        guard res.code == 0, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// JPEG, longest side ≤ maxSide (≥ 280), optionally with a red rectangle at `mark` (fractions, top-left).
    static func jpeg(_ img: CGImage, maxSide: Int, mark: CGRect?) -> Data? {
        let scale = min(1, Double(maxSide) / Double(max(img.width, img.height)))
        let w = max(280, Int(Double(img.width) * scale)), h = max(280, Int(Double(img.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        if let m = mark {
            let r = CGRect(x: m.minX * Double(w) - 4, y: (1 - m.maxY) * Double(h) - 4, width: m.width * Double(w) + 8, height: m.height * Double(h) + 8)
            ctx.setStrokeColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.setLineWidth(5); ctx.stroke(r)
        }
        guard let out = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    // MARK: 3. Act

    private static func click(at p: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(40_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(30_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    private static var flashPanel: NSPanel?

    /// A brief ring around the target (main thread). Hidden from screen sharing.
    static func flash(_ r: CGRect) {
        guard let primary = NSScreen.screens.first else { return }
        let cocoa = CGRect(x: r.minX - 6, y: primary.frame.height - r.maxY - 6, width: r.width + 12, height: r.height + 12)
        let p = NSPanel(contentRect: cocoa, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true
        p.level = .screenSaver; p.sharingType = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = NSView(frame: CGRect(origin: .zero, size: cocoa.size))
        v.wantsLayer = true
        v.layer?.borderColor = NSColor(red: 0.42, green: 0.84, blue: 1, alpha: 1).cgColor
        v.layer?.borderWidth = 3; v.layer?.cornerRadius = 8
        p.contentView = v
        flashPanel?.orderOut(nil)
        flashPanel = p
        p.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; p.animator().alphaValue = 0 }, completionHandler: {
                p.orderOut(nil); if flashPanel === p { flashPanel = nil }
            })
        }
    }
}
