// WrenControl: in-process macOS perception & dual-mode control engine (P1).
//
// Design goals grounded in Skyfall, Freefall, OpenSky, DeskDive, Cua Driver, and Skyvern 3.0:
// - Minimal initial context (`look` <= ~250 tokens) + pull-on-demand `query` returning ephemeral [eN] refs.
// - Pre-click re-verification: refuses to act if an [eN] element's role, title, or frame drifted.
// - In-process ScreenCaptureKit delta JPEG (no /usr/sbin/screencapture CLI or PNG temp file).
// - In-process Apple Vision OCR (VNRecognizeTextRequest) for Canvas/image buttons (Screen2AX Tier 2).
// - Background-first execution (AXUIElementPerformAction / postToPid) before stealing foreground focus.
// - Settle-aware waits + redacted 6-clock telemetry (~/.wren/state/control-clocks.jsonl).

import AppKit
import ApplicationServices
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

final class WrenControl {
    static let shared = WrenControl()

    struct RefEntry {
        let ref: String
        let pid: pid_t
        let bundleID: String
        let element: AXUIElement?
        let role: String
        let title: String
        let frame: CGRect
        let isPassword: Bool
    }

    private let lock = NSLock()
    private var refs: [String: RefEntry] = [:]
    private var nextRefID = 1
    private var cancelled = false

    private static let clocksPath = NSString(string: "~/.wren/state/control-clocks.jsonl").expandingTildeInPath
    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTab", "AXRadioButton", "AXMenuItem", "AXMenuButton",
        "AXCheckBox", "AXPopUpButton", "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField",
    ]
    private static let chromiumHints = ["electron", "chrome", "chromium", "vscode", "slack", "teams", "cursor", "notion", "arc"]

    func stop() {
        lock.lock()
        cancelled = true
        lock.unlock()
        ProcessRegistry.shared.killAll()
    }

    private func resetCancel() {
        lock.lock()
        cancelled = false
        lock.unlock()
    }

    private func isCancelled() -> Bool {
        lock.lock()
        let c = cancelled
        lock.unlock()
        return c
    }

    // MARK: - Minimal Viewport Summary (Skyvern 3.0 style)

    func look(appName: String? = nil, maxLandmarks: Int = 16) -> [String: Any] {
        let t0 = Date()
        if Privacy.isOff { return ["ok": false, "error": "Wren is in private (off-the-record) mode."] }
        if AppHands.sharingActive() { return ["ok": false, "error": "Screen sharing is active."] }
        guard let app = resolveApp(appName) else {
            return ["ok": false, "error": "No matching running app found."]
        }
        let bid = app.bundleIdentifier ?? ""
        if SafetyGate.isSensitiveBundle(bid) {
            return ["ok": false, "error": "Sensitive app excluded from inspection.", "bundle": bid]
        }
        enableAXIfNeeded(app)

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        let win = copyElement(axApp, kAXFocusedWindowAttribute) ?? copyElement(axApp, kAXMainWindowAttribute)
        let winTitle = win.flatMap { copyString($0, kAXTitleAttribute) } ?? ""
        let docURL = win.flatMap { copyString($0, kAXDocumentAttribute) }.flatMap { ContextReader.pageAddress($0) } ?? ""

        var focusedRef: String?
        if let fEl = copyElement(axApp, kAXFocusedUIElementAttribute) {
            let entry = makeEntry(fEl, app: app)
            focusedRef = storeRef(entry)
        }

        let landmarks = win.map { walkControls(root: $0, app: app, roleFilter: nil, textFilter: nil, limit: min(max(1, maxLandmarks), 40)) } ?? []
        let landmarkJSON = landmarks.map { serializeEntry($0) }
        let sig = stateSignature(bundle: bid, windowTitle: winTitle, count: landmarks.count)
        let obsMs = Date().timeIntervalSince(t0) * 1000
        logClock(tier: "mcp", app: app.localizedName ?? bid, stateSig: sig, obsMs: obsMs, ok: true)

        return [
            "ok": true,
            "app": app.localizedName ?? bid,
            "bundle": bid,
            "pid": Int(app.processIdentifier),
            "window": String(winTitle.prefix(120)),
            "url": docURL,
            "state_sig": sig,
            "focused_ref": focusedRef ?? NSNull(),
            "landmarks": landmarkJSON,
            "obs_ms": round(obsMs * 10) / 10,
        ]
    }

    // MARK: - Pull-on-Demand AX Query

    func query(scope: String = "controls", appName: String? = nil, role: String? = nil, text: String? = nil, limit: Int = 20) -> [String: Any] {
        let t0 = Date()
        if Privacy.isOff { return ["ok": false, "error": "Wren is in private (off-the-record) mode."] }
        if AppHands.sharingActive() { return ["ok": false, "error": "Screen sharing is active."] }
        guard let app = resolveApp(appName) else {
            return ["ok": false, "error": "No matching running app found."]
        }
        let bid = app.bundleIdentifier ?? ""
        if SafetyGate.isSensitiveBundle(bid) {
            return ["ok": false, "error": "Sensitive app excluded from inspection.", "bundle": bid]
        }
        let capped = min(max(1, limit), 60)

        if scope == "menus" {
            let q = (text ?? "").lowercased()
            let items = AppHands.menuItems(app).items.filter { q.isEmpty || AppHands.pretty($0).lowercased().contains(q) }
            let rows = items.prefix(capped).map { ["path": AppHands.pretty($0)] }
            return ["ok": true, "scope": "menus", "app": app.localizedName ?? bid, "items": rows,
                    "obs_ms": round(Date().timeIntervalSince(t0) * 10000) / 10]
        }

        if scope == "windows" {
            let titles = ContextReader.windowTitles(pid: app.processIdentifier)
            let q = (text ?? "").lowercased()
            let filtered = titles.filter { q.isEmpty || $0.lowercased().contains(q) }.prefix(capped)
            return ["ok": true, "scope": "windows", "app": app.localizedName ?? bid, "items": Array(filtered),
                    "obs_ms": round(Date().timeIntervalSince(t0) * 10000) / 10]
        }

        enableAXIfNeeded(app)
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.3)
        guard let win = copyElement(axApp, kAXFocusedWindowAttribute) ?? copyElement(axApp, kAXMainWindowAttribute) else {
            return ["ok": false, "error": "No focused window for \(app.localizedName ?? bid)."]
        }
        let entries = walkControls(root: win, app: app, roleFilter: role, textFilter: text, limit: capped)
        let obsMs = Date().timeIntervalSince(t0) * 1000
        logClock(tier: "mcp", app: app.localizedName ?? bid, obsMs: obsMs, ok: true)
        return ["ok": true, "scope": "controls", "app": app.localizedName ?? bid, "items": entries.map(serializeEntry),
                "obs_ms": round(obsMs * 10) / 10]
    }

    // MARK: - In-Process ScreenCaptureKit JPEG + Vision OCR (Tier 2/3)

    func screenshot(appName: String? = nil, includeOCR: Bool = false, maxSide: Int = 1280) -> [String: Any] {
        let t0 = Date()
        guard let app = resolveApp(appName) else {
            return ["ok": false, "error": "No matching running app found."]
        }
        let bid = app.bundleIdentifier ?? ""
        let gate = SafetyGate.evaluate(SafetyRequest(
            op: "screenshot", targetLabel: "", text: "", bundleID: bid, url: "",
            mode: .background, isExternalMCP: true, isPasswordField: false, allowShare: false
        ))
        if case .deny(let reason) = gate {
            return ["ok": false, "error": reason]
        }

        guard let cgImage = captureFrontWindowImage(pid: app.processIdentifier, maxSide: maxSide) else {
            return ["ok": false, "error": "ScreenCaptureKit capture unavailable (check Screen Recording permission)."]
        }
        guard let jpegData = encodeJPEG(cgImage, quality: 0.78) else {
            return ["ok": false, "error": "JPEG encode failed."]
        }

        var result: [String: Any] = [
            "ok": true,
            "app": app.localizedName ?? bid,
            "bundle": bid,
            "width": cgImage.width,
            "height": cgImage.height,
            "bytes": jpegData.count,
            "mime": "image/jpeg",
            "image_base64": jpegData.base64EncodedString(),
        ]
        if includeOCR {
            result["ocr"] = recognizeText(cgImage, app: app)
        }
        let obsMs = Date().timeIntervalSince(t0) * 1000
        result["obs_ms"] = round(obsMs * 10) / 10
        logClock(tier: includeOCR ? "T2_ocr" : "T3_vision", app: app.localizedName ?? bid, obsMs: obsMs, ok: true)
        return result
    }

    // MARK: - Dual-Mode Batched Executor

    func act(actions: [[String: Any]], modeRaw: String, isExternalMCP: Bool = true) -> [String: Any] {
        resetCancel()
        let mode = ControlMode(rawValue: modeRaw) ?? .dryRun
        var results: [[String: Any]] = []
        var allOK = true

        for spec in actions.prefix(12) {
            if isCancelled() {
                results.append(["ok": false, "error": "Stopped by kill switch."])
                allOK = false
                break
            }
            let r = executeOne(spec, mode: mode, isExternalMCP: isExternalMCP)
            results.append(r)
            if (r["ok"] as? Bool) != true {
                allOK = false
                break
            }
        }
        return ["ok": allOK, "mode": mode.rawValue, "results": results]
    }

    private func executeOne(_ spec: [String: Any], mode: ControlMode, isExternalMCP: Bool) -> [String: Any] {
        let t0 = Date()
        let op = (spec["op"] as? String ?? "").lowercased()
        let ref = spec["ref"] as? String
        let text = spec["text"] as? String ?? ""
        let keys = spec["keys"] as? String ?? ""
        let url = spec["url"] as? String ?? ""
        let appName = spec["app"] as? String
        let entry = ref.flatMap { lookupRef($0) }
        // An expired ref must not fall back to whatever has focus.
        if let ref, entry == nil { return ["ok": false, "op": op, "error": "\(ref) has expired; call wren_look/wren_query again."] }
        let app = entry.flatMap { NSRunningApplication(processIdentifier: $0.pid) } ?? resolveApp(appName)
        let bundleID = entry?.bundleID ?? app?.bundleIdentifier ?? ""
        let label = entry?.title ?? text

        let gateStart = Date()
        let verdict = SafetyGate.evaluate(SafetyRequest(
            op: op, targetLabel: label, text: text.isEmpty ? keys : text, bundleID: bundleID, url: url,
            mode: mode, isExternalMCP: isExternalMCP, isPasswordField: entry?.isPassword ?? false, allowShare: false
        ))
        let gateMs = Date().timeIntervalSince(gateStart) * 1000

        switch verdict {
        case .deny(let reason):
            return ["ok": false, "op": op, "verdict": "deny", "error": reason]
        case .review(let reason):
            return ["ok": false, "op": op, "verdict": "review_required", "error": reason, "ref": ref ?? NSNull()]
        case .allow:
            break
        }

        if mode == .dryRun || mode == .guide {
            return [
                "ok": true, "op": op, "mode": mode.rawValue, "ref": ref ?? NSNull(),
                "simulated": true, "label": label,
                "frame": entry.map { rectDict($0.frame) } ?? NSNull(),
                "gate_ms": round(gateMs * 10) / 10,
            ]
        }

        // Pre-click re-verification (Freefall pattern): refuse if element drifted since wren_look/wren_query.
        if let e = entry, let el = e.element, !verifyUnchanged(e, element: el) {
            return ["ok": false, "op": op, "error": "Element \(e.ref) changed or moved; call wren_look/wren_query again."]
        }

        let d0 = Date()
        let outcome = dispatch(op: op, entry: entry, app: app, text: text, keys: keys, url: url, spec: spec, mode: mode)
        let dispatchMs = Date().timeIntervalSince(d0) * 1000
        let settleMs = waitForSettle(maxMs: 250)
        logClock(tier: "mcp", app: app?.localizedName ?? bundleID, gateMs: gateMs, dispatchMs: dispatchMs, settleMs: settleMs,
                 verified: outcome.ok, ok: outcome.ok)
        var out: [String: Any] = [
            "ok": outcome.ok,
            "op": op,
            "message": outcome.message,
            "dispatch_ms": round(dispatchMs * 10) / 10,
            "settle_ms": round(settleMs * 10) / 10,
            "total_ms": round(Date().timeIntervalSince(t0) * 10000) / 10,
        ]
        if let ref { out["ref"] = ref }
        return out
    }

    private func dispatch(op: String, entry: RefEntry?, app: NSRunningApplication?, text: String, keys: String,
                          url: String, spec: [String: Any], mode: ControlMode) -> (ok: Bool, message: String) {
        switch op {
        case "click":
            if let el = entry?.element, AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                return (true, "Pressed \(entry?.title ?? "element") via AX.")
            }
            if mode == .drive, let frame = entry?.frame {
                let pt = CGPoint(x: frame.midX, y: frame.midY)
                ScreenPointer.click(at: pt)
                return (true, "Clicked at (\(Int(pt.x)), \(Int(pt.y))).")
            }
            return (false, "Background AX press unsupported for target; retry with mode='drive' if needed.")
        case "set_value":
            guard let el = entry?.element else { return (false, "set_value requires a valid AX ref.") }
            let err = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, text as CFTypeRef)
            return (err == .success, err == .success ? "Value set via AX." : "AX set_value failed (\(err.rawValue)).")
        case "type":
            guard let app else { return (false, "No target app.") }
            let submit = (spec["submit"] as? Bool) ?? false
            let o = AppHands.typeText(text, into: entry?.title.isEmpty == false ? entry?.title : nil, app: app, submit: submit)
            return (o.ok, o.line)
        case "press":
            guard let app else { return (false, "No target app.") }
            let o = AppHands.pressKeys(keys.isEmpty ? text : keys, app: app)
            return (o.ok, o.line)
        case "menu":
            guard let app else { return (false, "No target app.") }
            let o = AppHands.runMenu(text, app: app, voice: false)
            return (o.ok, o.line)
        case "open":
            if let u = URL(string: url), !url.isEmpty {
                let ok = NSWorkspace.shared.open(u)
                return (ok, ok ? "Opened link." : "Failed to open link.")
            }
            guard let ref = AppHands.findApp(text) else { return (false, "App not found: \(text)") }
            let ok = AppHands.bringForward(ref) != nil
            return (ok, ok ? "Opened \(text)." : "Could not open \(text).")
        case "focus_window":
            let o = AppHands.switchWindow(text, app: app)
            return (o.ok, o.line)
        case "draft_mail":
            let to = spec["to"] as? String ?? ""
            let subject = spec["subject"] as? String ?? ""
            let body = spec["body"] as? String ?? ""
            let o = AppHands.mailDraft(to: to, subject: subject, body: body)
            return (o.ok, o.line)
        default:
            return (false, "Unsupported op: \(op)")
        }
    }

    // MARK: - Helpers

    /// What a control is called: its title, else its description, else its tooltip (icon buttons often have only that).
    static func label(title: String?, description: String?, help: String?) -> String {
        for s in [title, description, help] {
            if let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        }
        return ""
    }

    private func resolveApp(_ name: String?) -> NSRunningApplication? {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            return NSWorkspace.shared.frontmostApplication
        }
        let low = name.lowercased()
        if let exact = NSWorkspace.shared.runningApplications.first(where: {
            ($0.bundleIdentifier?.lowercased() == low) || ($0.localizedName?.lowercased() == low)
        }) {
            return exact
        }
        return NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName?.lowercased().contains(low) ?? false) || ($0.bundleIdentifier?.lowercased().contains(low) ?? false)
        })
    }

    private func enableAXIfNeeded(_ app: NSRunningApplication) {
        let bid = (app.bundleIdentifier ?? "").lowercased()
        guard Self.chromiumHints.contains(where: { bid.contains($0) }) else { return }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    private func walkControls(root: AXUIElement, app: NSRunningApplication, roleFilter: String?, textFilter: String?, limit: Int) -> [RefEntry] {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0
        var out: [RefEntry] = []
        let rf = roleFilter?.lowercased()
        let tf = textFilter?.lowercased()
        let attrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                     kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, kAXHelpAttribute] as CFArray
        let deadline = Date().addingTimeInterval(0.6)

        while head < queue.count && head < 2500 && out.count < limit && Date() < deadline {
            let (el, depth) = queue[head]
            head += 1
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attrs, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
                  let arr = values as? [AnyObject], arr.count == 8 else { continue }
            let role = arr[0] as? String ?? ""
            let subrole = arr[1] as? String ?? ""
            let title = Self.label(title: arr[2] as? String, description: arr[3] as? String, help: arr[7] as? String)
            let isPw = (subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField")

            if Self.interactiveRoles.contains(role) && !isPw {
                let roleOK = rf == nil || role.lowercased().contains(rf!)
                let textOK = tf == nil || tf!.isEmpty || title.lowercased().contains(tf!)
                if roleOK && textOK {
                    var pos = CGPoint.zero
                    var size = CGSize.zero
                    if CFGetTypeID(arr[4]) == AXValueGetTypeID() { AXValueGetValue(arr[4] as! AXValue, .cgPoint, &pos) }
                    if CFGetTypeID(arr[5]) == AXValueGetTypeID() { AXValueGetValue(arr[5] as! AXValue, .cgSize, &size) }
                    let entry = RefEntry(ref: "", pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? "",
                                         element: el, role: role, title: String(title.prefix(80)),
                                         frame: CGRect(origin: pos, size: size), isPassword: false)
                    let refID = storeRef(entry)
                    out.append(RefEntry(ref: refID, pid: entry.pid, bundleID: entry.bundleID, element: el,
                                        role: role, title: entry.title, frame: entry.frame, isPassword: false))
                }
            }
            if depth < 24, let kids = arr[6] as? [AXUIElement] {
                for kid in kids.prefix(120) {
                    queue.append((kid, depth + 1))
                }
            }
        }
        return out
    }

    private func makeEntry(_ el: AXUIElement, app: NSRunningApplication) -> RefEntry {
        let role = copyString(el, kAXRoleAttribute) ?? ""
        let subrole = copyString(el, kAXSubroleAttribute) ?? ""
        let title = currentLabel(el)
        let isPw = (subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField")
        return RefEntry(ref: "", pid: app.processIdentifier, bundleID: app.bundleIdentifier ?? "",
                        element: el, role: role, title: isPw ? "" : String(title.prefix(80)),
                        frame: copyFrame(el), isPassword: isPw)
    }

    private func storeRef(_ e: RefEntry) -> String {
        lock.lock()
        defer { lock.unlock() }
        if refs.count > 600 { refs.removeAll() }
        let id = "e\(nextRefID)"
        nextRefID += 1
        refs[id] = RefEntry(ref: id, pid: e.pid, bundleID: e.bundleID, element: e.element,
                            role: e.role, title: e.title, frame: e.frame, isPassword: e.isPassword)
        return id
    }

    private func lookupRef(_ id: String) -> RefEntry? {
        lock.lock()
        defer { lock.unlock() }
        return refs[id]
    }

    private func verifyUnchanged(_ e: RefEntry, element: AXUIElement) -> Bool {
        let curRole = copyString(element, kAXRoleAttribute) ?? ""
        if !curRole.isEmpty && curRole != e.role { return false }
        let curSubrole = copyString(element, kAXSubroleAttribute) ?? ""
        if curSubrole == (kAXSecureTextFieldSubrole as String) || curRole == "AXSecureTextField" { return false }
        let curTitle = String(currentLabel(element).prefix(80))
        if curTitle != e.title { return false }
        if !curTitle.isEmpty && SafetyGate.isRisky(curTitle) { return false }
        let curFrame = copyFrame(element)
        if e.frame.width > 0 && curFrame.width > 0 {
            if abs(curFrame.midX - e.frame.midX) > 36 || abs(curFrame.midY - e.frame.midY) > 36 {
                return false
            }
        }
        return true
    }

    private func serializeEntry(_ e: RefEntry) -> [String: Any] {
        ["ref": e.ref, "role": e.role, "title": e.title, "frame": rectDict(e.frame)]
    }

    private func rectDict(_ r: CGRect) -> [String: Int] {
        ["x": Int(r.origin.x), "y": Int(r.origin.y), "w": Int(r.size.width), "h": Int(r.size.height)]
    }

    private func stateSignature(bundle: String, windowTitle: String, count: Int) -> String {
        let raw = "\(bundle)|\(windowTitle.prefix(40))|\(count)"
        return String(format: "%08x", abs(raw.hashValue) & 0xFFFF_FFFF)
    }

    private func captureFrontWindowImage(pid: pid_t, maxSide: Int) -> CGImage? {
        let sem = DispatchSemaphore(value: 0)
        var captured: CGImage?
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, _ in
            guard let content,
                  let win = content.windows.first(where: { $0.owningApplication?.processID == pid && $0.isOnScreen && $0.frame.width > 80 }) else {
                sem.signal()
                return
            }
            let filter = SCContentFilter(desktopIndependentWindow: win)
            let cfg = SCStreamConfiguration()
            let scale = min(1.0, Double(maxSide) / max(1.0, max(Double(win.frame.width), Double(win.frame.height))))
            cfg.width = max(1, Int(Double(win.frame.width) * scale))
            cfg.height = max(1, Int(Double(win.frame.height) * scale))
            cfg.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, _ in
                captured = img
                sem.signal()
            }
        }
        _ = sem.wait(timeout: .now() + 3.0)
        return captured
    }

    private func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? (data as Data) : nil
    }

    private func recognizeText(_ image: CGImage, app: NSRunningApplication) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .fast
        req.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([req])
        for obs in (req.results ?? []).prefix(60) {
            guard let top = obs.topCandidates(1).first else { continue }
            let box = obs.boundingBox
            let x = Int(box.origin.x * CGFloat(image.width))
            let y = Int((1.0 - box.origin.y - box.size.height) * CGFloat(image.height))
            let w = Int(box.size.width * CGFloat(image.width))
            let h = Int(box.size.height * CGFloat(image.height))
            out.append(["text": String(top.string.prefix(80)), "confidence": round(Double(top.confidence) * 100) / 100,
                        "frame": ["x": x, "y": y, "w": w, "h": h]])
        }
        return out
    }

    private func waitForSettle(maxMs: Double) -> Double {
        let t0 = Date()
        usleep(useconds_t(min(maxMs, 120) * 1000))
        return Date().timeIntervalSince(t0) * 1000
    }

    private func logClock(tier: String, app: String, stateSig: String = "", obsMs: Double = 0,
                          gateMs: Double = 0, dispatchMs: Double = 0, settleMs: Double = 0,
                          verified: Bool = false, ok: Bool = true) {
        let total = obsMs + gateMs + dispatchMs + settleMs
        let obj: [String: Any] = [
            "ts": round(Date().timeIntervalSince1970 * 1000) / 1000,
            "tier": tier, "app": String(app.prefix(64)), "state_sig": stateSig,
            "obs_ms": round(obsMs * 100) / 100, "net_ms": 0.0, "infer_ms": 0.0,
            "gate_ms": round(gateMs * 100) / 100, "dispatch_ms": round(dispatchMs * 100) / 100,
            "settle_ms": round(settleMs * 100) / 100, "total_ms": round(total * 100) / 100,
            "verified": verified, "fallback": false, "ok": ok,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        let dir = (Self.clocksPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: Self.clocksPath) {
            FileManager.default.createFile(atPath: Self.clocksPath, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        if let fh = FileHandle(forWritingAtPath: Self.clocksPath) {
            fh.seekToEndOfFile()
            fh.write(Data(line.utf8))
            try? fh.close()
        }
    }

    private func copyElement(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v else { return nil }
        return (v as! AXUIElement)
    }

    private func currentLabel(_ el: AXUIElement) -> String {
        Self.label(title: copyString(el, kAXTitleAttribute), description: copyString(el, kAXDescriptionAttribute),
                   help: copyString(el, kAXHelpAttribute))
    }

    private func copyString(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private func copyFrame(_ el: AXUIElement) -> CGRect {
        var pRef: CFTypeRef?, sRef: CFTypeRef?
        var pos = CGPoint.zero, size = CGSize.zero
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pRef) == .success,
           let pv = pRef, CFGetTypeID(pv) == AXValueGetTypeID() {
            AXValueGetValue(pv as! AXValue, .cgPoint, &pos)
        }
        if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sRef) == .success,
           let sv = sRef, CFGetTypeID(sv) == AXValueGetTypeID() {
            AXValueGetValue(sv as! AXValue, .cgSize, &size)
        }
        return CGRect(origin: pos, size: size)
    }
}
