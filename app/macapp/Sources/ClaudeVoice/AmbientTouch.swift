// AmbientTouch — hand gestures and presence through the built-in camera, using Apple's Vision.
// The patterns come from open-source projects (Apple's WWDC20 sample, gesture-mac, AuraMotion,
// AirMac, precog, Glance, Lookout, Ensemble); no code is copied from them.
//
// Camera discipline (the camera alone costs ~7–10% of a core, so it is OFF at idle):
//  • On only while something can be gestured at: the ⌥⌘J HUD, a floating card, or a notch hint.
//    It turns off ~4 s after the last of those goes away.
//  • Presence (opt-in, mains power only): face check ~3×/s to dim Jarvis when you walk away.
//  • Never in a call or screen share, never while locked, and ⌥⌘H stops it. 640×480, 420v,
//    late frames dropped, and no frame is stored or shown (feedback is a skeleton, not your image).
//
// Gestures (one hand, upper part of the frame, close enough, never while you're typing):
//  • Open palm held still 0.6 s → summon Jarvis (a ring fills first)
//  • Pinch (thumb + index)       → accept: ask the hint, or pin the top card
//  • Open-palm swipe left/right  → switch radar lanes in ⌥⌘J, or swipe the hint/card away
//  • Fist held 0.7 s             → dismiss: hint, HUD, or the top card

import AppKit
import AVFoundation
import IOKit.ps
import SwiftUI
import Vision

// MARK: - Pure gesture logic (testable without a camera)

struct HandFrame {
    var t: TimeInterval
    /// Normalised, MIRRORED (x grows to the user's right), y grows up. Keys: wrist, thumbTip, indexTip,
    /// indexPIP, indexMCP, middleTip, middlePIP, middleMCP, ringTip, ringPIP, littleTip, littlePIP.
    var p: [String: CGPoint]
}

enum GestureEvent: Equatable { case summon, pinch, swipe(Int), dismiss }

struct GestureFeedback: Equatable {
    var symbol: String
    var label: String
    var progress: Double        // 0…1 for holds, 1 when fired
    var points: [CGPoint]
}

struct GestureRecognizer {
    // Tunables (from the projects above: arm first, frames of evidence, hysteresis, cooldowns)
    static let palmHold = 0.6, fistHold = 0.7
    static let pinchIn = 0.30, pinchOut = 0.48      // thumb–index distance / palm size
    static let minPalm = 0.07                        // hand must be close enough
    static let minWristY = 0.22                      // and not down at the keyboard
    static let swipeWindow = 0.45, swipeDX = 0.20

    private var palmSince: TimeInterval?
    private var openSince: TimeInterval?      // open palm visible (moving or not): arms the swipe
    private var fistSince: TimeInterval?
    private var palmAnchor: CGPoint?
    private var pinchFrames = 0
    private var pinched = false
    private var pinchSince: TimeInterval?
    private var history: [(TimeInterval, CGPoint)] = []
    private var cooldownUntil: TimeInterval = 0
    private var needRelease = false

    private(set) var feedback: GestureFeedback?

    static func d(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }

    static func extended(_ f: HandFrame, tip: String, pip: String) -> Bool {
        guard let w = f.p["wrist"], let t = f.p[tip], let pp = f.p[pip] else { return false }
        return d(t, w) > d(pp, w) * 1.12
    }

    mutating func reset() {
        palmSince = nil; openSince = nil; fistSince = nil; palmAnchor = nil; pinchFrames = 0; pinched = false
        pinchSince = nil; history = []; feedback = nil; needRelease = false
    }

    /// Feed one frame (nil = no hand). Returns a gesture when one completes.
    mutating func feed(_ frame: HandFrame?) -> GestureEvent? {
        guard let f = frame, let w = f.p["wrist"], let mm = f.p["middleMCP"] else {
            reset(); return nil
        }
        let palm = Self.d(w, mm)
        guard palm > Self.minPalm, w.y > Self.minWristY else { reset(); return nil }   // out of the zone
        let fingers = [("indexTip", "indexPIP"), ("middleTip", "middlePIP"), ("ringTip", "ringPIP"), ("littleTip", "littlePIP")]
            .filter { Self.extended(f, tip: $0.0, pip: $0.1) }.count
        let pinchRatio: Double = {
            guard let t = f.p["thumbTip"], let i = f.p["indexTip"] else { return 9 }
            return Self.d(t, i) / palm
        }()
        let pts = Array(f.p.values)
        let now = f.t

        // Pinch: 3 frames of evidence and 90 ms of contact, release hysteresis, then one event.
        if pinchRatio < Self.pinchIn && fingers <= 3 {
            pinchFrames += 1
            if pinchSince == nil { pinchSince = now }
        } else if pinchRatio > Self.pinchOut {
            pinchFrames = 0; pinchSince = nil; pinched = false
        }
        if !pinched, pinchFrames >= 3, let s = pinchSince, now - s >= 0.09, now >= cooldownUntil {
            pinched = true
            cooldownUntil = now + 0.6
            feedback = GestureFeedback(symbol: "hand.pinch.fill", label: "Pinch", progress: 1, points: pts)
            return .pinch
        }

        let openPalm = fingers == 4 && pinchRatio > Self.pinchOut
        let fist = fingers == 0 && pinchRatio > 0.2

        if needRelease {   // after a hold fires, the hand must change shape before the next one
            if !openPalm && !fist { needRelease = false }
            feedback = GestureFeedback(symbol: "hand.raised", label: "", progress: 0, points: pts)
            return nil
        }

        // Swipe: an armed open palm moving fast and mostly sideways.
        if openPalm {
            if openSince == nil { openSince = now }
            history.append((now, w))
            history.removeAll { now - $0.0 > Self.swipeWindow }
            if let first = history.first, now - (openSince ?? now) >= 0.15, now >= cooldownUntil {
                let dx = Double(w.x - first.1.x), dy = Double(w.y - first.1.y)
                if abs(dx) > Self.swipeDX && abs(dy) < abs(dx) * 0.5 {
                    cooldownUntil = now + 0.8
                    history = []; palmSince = nil; palmAnchor = nil; openSince = nil
                    feedback = GestureFeedback(symbol: dx > 0 ? "hand.point.right.fill" : "hand.point.left.fill",
                                               label: "Swipe", progress: 1, points: pts)
                    return .swipe(dx > 0 ? 1 : -1)
                }
            }
        } else {
            history = []; openSince = nil
        }

        // Open palm held still → summon.
        if openPalm {
            if palmSince == nil { palmSince = now; palmAnchor = w }
            if let a = palmAnchor, Self.d(a, w) > 0.06 { palmSince = now; palmAnchor = w }   // moving: not a hold
            let prog = min(1, (now - (palmSince ?? now)) / Self.palmHold)
            feedback = GestureFeedback(symbol: "hand.raised.fill", label: "Hold to summon", progress: prog, points: pts)
            if prog >= 1, now >= cooldownUntil {
                cooldownUntil = now + 2; needRelease = true; palmSince = nil
                feedback?.label = "Jarvis"
                return .summon
            }
        } else {
            palmSince = nil; palmAnchor = nil
        }

        // Fist held → dismiss.
        if fist {
            if fistSince == nil { fistSince = now }
            let prog = min(1, (now - (fistSince ?? now)) / Self.fistHold)
            feedback = GestureFeedback(symbol: "hand.raised.slash.fill", label: "Hold to dismiss", progress: prog, points: pts)
            if prog >= 1, now >= cooldownUntil {
                cooldownUntil = now + 1; needRelease = true; fistSince = nil
                return .dismiss
            }
        } else {
            fistSince = nil
        }
        if !openPalm && !fist {
            feedback = GestureFeedback(symbol: "hand.raised", label: "", progress: 0, points: pts)
        }
        return nil
    }
}

// MARK: - Presence logic (pure)

struct PresenceTracker {
    static let grace: TimeInterval = 3
    private(set) var away = false
    private var lastSeen: TimeInterval = 0
    private var awaySince: TimeInterval = 0

    /// face: true/false, or nil when the image is too dark to tell (never counts as away).
    mutating func feed(t: TimeInterval, face: Bool?, recentInput: Bool) -> (left: Bool, back: TimeInterval?) {
        if face == true || recentInput || face == nil {
            lastSeen = t
            if away { away = false; return (false, t - awaySince) }
            return (false, nil)
        }
        if !away, t - lastSeen > Self.grace {
            away = true; awaySince = t
            return (true, nil)
        }
        return (false, nil)
    }
}

// MARK: - Camera engine

final class AmbientTouch: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static var gesturesEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "touch.gestures") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "touch.gestures") }
    }
    static var presenceEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "touch.presence") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "touch.presence") }
    }
    /// True while Jarvis itself holds the camera (so the meeting detector ignores it).
    static var cameraActive = false

    var allowed: () -> Bool = { true }                 // not in a call / share / locked / hidden
    var onGesture: (GestureEvent) -> Void = { _ in }
    var onFeedback: (GestureFeedback?) -> Void = { _ in }
    var onAway: () -> Void = {}
    var onReturn: (TimeInterval) -> Void = { _ in }

    private let queue = DispatchQueue(label: "jarvis.touch", qos: .userInitiated)
    private var session: AVCaptureSession?
    private var reasons = Set<String>()
    private var offWork: DispatchWorkItem?
    private var recognizer = GestureRecognizer()
    private var presence = PresenceTracker()
    private var lastProcessed: TimeInterval = 0
    private var handArmedUntil: TimeInterval = 0
    private var lastFeedback: GestureFeedback?
    private var powerTimer: Timer?
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 1
        return r
    }()
    private let faceRequest = VNDetectFaceRectanglesRequest()

    /// Seconds since the last key press (set by the writing monitor); gestures pause while typing.
    static var lastKeyAt = Date.distantPast

    func start() {
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.refreshPresence() }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        powerTimer = t
        refreshPresence()
    }

    /// Something gesture-able appeared or went away ("hud", "cards", "hint", "presence").
    func want(_ reason: String, _ on: Bool) {
        DispatchQueue.main.async {
            if on { self.reasons.insert(reason) } else { self.reasons.remove(reason) }
            self.reconcile()
        }
    }

    func refreshPresence() {
        want("presence", Self.presenceEnabled && Self.onMainsPower())
    }

    /// Re-check after calls, shares, locks or menu toggles.
    func reconcile() {
        let gestureReasons = reasons.subtracting(["presence"])
        let needed = allowed() && ((Self.gesturesEnabled && !gestureReasons.isEmpty) || reasons.contains("presence"))
        if needed {
            offWork?.cancel(); offWork = nil
            if session == nil { startCamera() }
        } else if session != nil, offWork == nil {
            let w = DispatchWorkItem { [weak self] in self?.stopCamera() }
            offWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + (allowed() ? 4 : 0), execute: w)
        }
    }

    func stopNow() { offWork?.cancel(); offWork = nil; stopCamera() }

    private var fastMode: Bool { Self.gesturesEnabled && !reasons.subtracting(["presence"]).isEmpty }

    private func startCamera() {
        let why = reasons.sorted().joined(separator: ", ")      // read on main, not on the camera queue
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { if ok { self.reconcile() } }
            }
            return
        default:
            return   // denied: stay off quietly (System Settings → Privacy → Camera)
        }
        queue.async {
            guard self.session == nil, let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }
            let s = AVCaptureSession()
            s.beginConfiguration()
            s.sessionPreset = .vga640x480
            guard s.canAddInput(input) else { return }
            s.addInput(input)
            let out = AVCaptureVideoDataOutput()
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            out.alwaysDiscardsLateVideoFrames = true
            out.setSampleBufferDelegate(self, queue: self.queue)
            guard s.canAddOutput(out) else { return }
            s.addOutput(out)
            s.commitConfiguration()
            Self.cameraActive = true
            s.startRunning()
            self.session = s
            self.recognizer.reset()
            jarvisLog("touch: camera on (\(why))")
            // The reason may have gone away while the camera was starting: settle it now.
            DispatchQueue.main.async { self.reconcile() }
        }
    }

    private func stopCamera() {
        offWork = nil
        queue.async {
            guard let s = self.session else { return }
            s.stopRunning()
            self.session = nil
            self.recognizer.reset()
            DispatchQueue.main.async { self.onFeedback(nil) }
            // Let the camera's "running" flag settle before the meeting detector listens again.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Self.cameraActive = false }
            jarvisLog("touch: camera off")
        }
    }

    // Frames arrive at 15 fps (the camera's minimum). Hands are checked every frame while something
    // is gesture-able; presence-only checks ~3×/s, and a raised hand switches to full rate for 4 s.
    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let px = CMSampleBufferGetImageBuffer(sb) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let fast = fastMode || now < handArmedUntil
        guard now - lastProcessed >= (fast ? 0.06 : 0.33) else { return }
        lastProcessed = now

        let handler = VNImageRequestHandler(cvPixelBuffer: px, orientation: .up, options: [:])
        var requests: [VNRequest] = [handRequest]
        let presenceOn = reasons.contains("presence")
        if presenceOn { requests.append(faceRequest) }
        try? handler.perform(requests)

        // Presence
        if presenceOn {
            let faces = (faceRequest.results ?? []).filter { $0.boundingBox.width > 0.08 }
            let dark = Self.meanLuma(px) < 14          // covered or pitch dark: can't tell, never "away"
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            let r = presence.feed(t: now, face: dark ? nil : !faces.isEmpty, recentInput: idle < 2.5)
            if r.left { DispatchQueue.main.async { self.onAway() } }
            if let back = r.back { DispatchQueue.main.async { self.onReturn(back) } }
            if faces.count > 1 { recognizer.reset(); return }   // someone's with you: no gestures
        }

        // Hands
        guard Self.gesturesEnabled, Date().timeIntervalSince(Self.lastKeyAt) > 1.5 else {
            recognizer.reset(); publish(nil); return
        }
        var frame: HandFrame?
        if let obs = (handRequest.results ?? []).first, obs.confidence > 0.5,
           let all = try? obs.recognizedPoints(.all) {
            let names: [(String, VNHumanHandPoseObservation.JointName)] = [
                ("wrist", .wrist), ("thumbTip", .thumbTip), ("indexTip", .indexTip), ("indexPIP", .indexPIP),
                ("indexMCP", .indexMCP), ("middleTip", .middleTip), ("middlePIP", .middlePIP), ("middleMCP", .middleMCP),
                ("ringTip", .ringTip), ("ringPIP", .ringPIP), ("littleTip", .littleTip), ("littlePIP", .littlePIP)]
            var p: [String: CGPoint] = [:]
            for (k, j) in names {
                if let pt = all[j], pt.confidence > 0.3 { p[k] = CGPoint(x: 1 - pt.location.x, y: pt.location.y) }  // mirror
            }
            if p.count >= 9 { frame = HandFrame(t: now, p: p) }
        }
        if frame != nil { handArmedUntil = now + 4 }
        let ev = recognizer.feed(frame)
        publish(recognizer.feedback)
        if let ev {
            jarvisLog("touch: \(ev)")
            DispatchQueue.main.async { self.onGesture(ev) }
        }
    }

    private func publish(_ fb: GestureFeedback?) {
        guard fb != lastFeedback else { return }
        lastFeedback = fb
        DispatchQueue.main.async { self.onFeedback(fb) }
    }

    static func meanLuma(_ px: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(px, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(px, 0) else { return 255 }
        let w = CVPixelBufferGetWidthOfPlane(px, 0), h = CVPixelBufferGetHeightOfPlane(px, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(px, 0)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, n = 0
        var y = 0
        while y < h { var x = 0; while x < w { sum += Int(ptr[y * row + x]); n += 1; x += 16 }; y += 16 }
        return n > 0 ? Double(sum) / Double(n) : 255
    }

    static func onMainsPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return true }
        return type == kIOPMACPowerKey
    }
}

// MARK: - Feedback overlay (a skeleton and a ring, never the camera image)

final class TouchOverlay {
    private var panel: NSPanel?
    private let model = TouchOverlayModel()
    private var hideWork: DispatchWorkItem?

    func show(_ fb: GestureFeedback?) {
        hideWork?.cancel()
        guard let fb else {
            let w = DispatchWorkItem { [weak self] in self?.panel?.orderOut(nil) }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
            return
        }
        if panel == nil { build() }
        model.fb = fb
        if panel?.isVisible == false { panel?.orderFrontRegardless() }
    }

    func hide() { hideWork?.cancel(); panel?.orderOut(nil) }

    private func build() {
        guard let s = NSScreen.main else { return }
        let size = CGSize(width: 118, height: 132)
        let p = NSPanel(contentRect: NSRect(x: s.frame.midX - size.width / 2, y: s.frame.maxY - 44 - size.height,
                                            width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        p.sharingType = .none
        p.contentView = NSHostingView(rootView: TouchOverlayView(model: model))
        panel = p
    }
}

final class TouchOverlayModel: ObservableObject {
    @Published var fb: GestureFeedback?
}

struct TouchOverlayView: View {
    @ObservedObject var model: TouchOverlayModel
    private let ion = Color(red: 0.42, green: 0.84, blue: 1.0)

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(Color.black.opacity(0.55))
                Circle().stroke(Color.white.opacity(0.1), lineWidth: 2)
                Circle().trim(from: 0, to: model.fb?.progress ?? 0)
                    .stroke(ion, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.08), value: model.fb?.progress)
                Canvas { ctx, size in
                    for pt in model.fb?.points ?? [] {
                        let r = CGRect(x: pt.x * size.width - 2, y: (1 - pt.y) * size.height - 2, width: 4, height: 4)
                        ctx.fill(Path(ellipseIn: r), with: .color(ion.opacity(0.85)))
                    }
                }
                .padding(14)
                Image(systemName: model.fb?.symbol ?? "hand.raised")
                    .font(.system(size: 20, weight: .semibold)).foregroundColor(.white.opacity(0.9))
                    .opacity((model.fb?.progress ?? 0) >= 1 ? 1 : 0.0)
            }
            .frame(width: 92, height: 92)
            Text(model.fb?.label ?? "").font(.system(size: 10.5, weight: .semibold)).foregroundColor(.white.opacity(0.75))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity((model.fb?.label ?? "").isEmpty ? 0 : 0.5)))
        }
        .frame(width: 118, height: 132)
    }
}
