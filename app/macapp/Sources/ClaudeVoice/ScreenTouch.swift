// ScreenTouch — turns the MacBook display into a touchscreen with the built-in camera and a small
// mirror clipped over it (the "Sistine" idea, Anish Athalye et al., 2018). The mirror makes the camera
// look down across the screen at a grazing angle. A fingertip and its reflection in the glossy display
// approach each other; when they meet, the finger is touching. The meeting point maps to the screen
// through a homography learnt in a 4-point calibration.
//
// Pipeline (15 fps, 640×480 420v, nothing stored):
//  1. Skin mask on a 160×120 grid (YCbCr thresholds, with an adjustable brightness floor).
//  2. Connected blobs. Finger + reflection = two blobs stacked vertically with overlapping x → HOVER;
//     the contact point is midway between them. One blob that pinches in the middle ("waist") → TOUCH
//     at the waist.
//  3. Two frames of evidence for down and up. Touch = click; move while touching = drag.
// While it's on, hand gestures and presence step aside (the camera is looking at the screen, not you).

import AppKit
import AVFoundation
import SwiftUI

// MARK: - Pure parts (testable)

struct Homography {
    var h: [Double]   // 9 values, h[8] = 1

    /// Solve from 4+ correspondences (camera → screen) with h33 = 1 (least squares via normal equations).
    static func solve(from src: [CGPoint], to dst: [CGPoint]) -> Homography? {
        guard src.count >= 4, src.count == dst.count else { return nil }
        var A: [[Double]] = [], b: [Double] = []
        for (s, d) in zip(src, dst) {
            let x = Double(s.x), y = Double(s.y), u = Double(d.x), v = Double(d.y)
            A.append([x, y, 1, 0, 0, 0, -u * x, -u * y]); b.append(u)
            A.append([0, 0, 0, x, y, 1, -v * x, -v * y]); b.append(v)
        }
        // Normal equations: (AᵀA) h = Aᵀb
        var M = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<8 {
            for j in 0..<8 { M[i][j] = zip(A, A).reduce(0) { $0 + $1.0[i] * $1.1[j] } }
            M[i][8] = zip(A, b).reduce(0) { $0 + $1.0[i] * $1.1 }
        }
        // Gaussian elimination with partial pivoting
        for c in 0..<8 {
            guard let p = (c..<8).max(by: { abs(M[$0][c]) < abs(M[$1][c]) }), abs(M[p][c]) > 1e-12 else { return nil }
            M.swapAt(c, p)
            for r in 0..<8 where r != c {
                let f = M[r][c] / M[c][c]
                for k in c..<9 { M[r][k] -= f * M[c][k] }
            }
        }
        return Homography(h: (0..<8).map { M[$0][8] / M[$0][$0] } + [1])
    }

    func map(_ p: CGPoint) -> CGPoint {
        let x = Double(p.x), y = Double(p.y)
        let w = h[6] * x + h[7] * y + h[8]
        return CGPoint(x: (h[0] * x + h[1] * y + h[2]) / w, y: (h[3] * x + h[4] * y + h[5]) / w)
    }
}

struct TouchReading: Equatable {
    enum State { case none, hover, touch }
    var state: State
    var point: CGPoint      // grid coordinates (0…W, 0…H), y down
}

/// Finds the finger/reflection pair (hover) or the merged blob with a waist (touch) in a skin mask.
struct TouchDetector {
    static let W = 160, H = 120
    static var minBlob = 18          // cells
    static var waistRatio = 0.55     // waist width / narrower lobe width that counts as "touching"

    struct Blob { var cells: [(Int, Int)]; var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min }

    static func blobs(_ m: [Bool]) -> [Blob] {
        var seen = [Bool](repeating: false, count: m.count), out: [Blob] = []
        for start in 0..<m.count where m[start] && !seen[start] {
            var b = Blob(cells: []), stack = [start]
            seen[start] = true
            while let i = stack.popLast() {
                let x = i % W, y = i / W
                b.cells.append((x, y))
                b.minX = min(b.minX, x); b.maxX = max(b.maxX, x); b.minY = min(b.minY, y); b.maxY = max(b.maxY, y)
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < W, ny >= 0, ny < H else { continue }
                    let j = ny * W + nx
                    if m[j] && !seen[j] { seen[j] = true; stack.append(j) }
                }
            }
            if b.cells.count >= minBlob { out.append(b) }
        }
        return out.sorted { $0.cells.count > $1.cells.count }
    }

    static func detect(_ mask: [Bool]) -> TouchReading {
        let bs = Array(blobs(mask).prefix(3))
        guard let a = bs.first else { return TouchReading(state: .none, point: .zero) }
        // Two lobes stacked vertically with overlapping columns: finger above its reflection → hover.
        if bs.count >= 2 {
            let b = bs[1]
            let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
            let narrow = min(a.maxX - a.minX, b.maxX - b.minX) + 1
            if overlap > narrow / 3 {
                let (top, bottom) = a.minY < b.minY ? (a, b) : (b, a)
                if bottom.minY > top.maxY {
                    let x = Double(max(a.minX, b.minX) + min(a.maxX, b.maxX)) / 2
                    let y = Double(top.maxY + bottom.minY) / 2
                    return TouchReading(state: .hover, point: CGPoint(x: x, y: y))
                }
            }
        }
        // One blob: look for a waist (narrow rows between two wider lobes) → touching at the waist.
        let height = a.maxY - a.minY + 1
        guard height >= 8 else { return TouchReading(state: .none, point: .zero) }
        var rows = [Int](repeating: 0, count: height), sumX = [Int](repeating: 0, count: height)
        for (x, y) in a.cells { rows[y - a.minY] += 1; sumX[y - a.minY] += x }
        let lo = height / 5, hi = height - height / 5
        guard hi > lo, let waist = (lo..<hi).min(by: { rows[$0] < rows[$1] }) else { return TouchReading(state: .none, point: .zero) }
        let upper = rows[..<waist].max() ?? 0, lower = rows[(waist + 1)...].max() ?? 0
        let lobe = min(upper, lower)
        if lobe >= 3, Double(rows[waist]) <= Double(lobe) * waistRatio {
            let x = Double(sumX[waist]) / Double(max(1, rows[waist]))
            return TouchReading(state: .touch, point: CGPoint(x: x, y: Double(a.minY + waist)))
        }
        return TouchReading(state: .none, point: .zero)
    }
}

// MARK: - Engine

final class ScreenTouch: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "screentouch.enabled") }
        set { UserDefaults.standard.set(newValue, forKey: "screentouch.enabled") }
    }
    /// Skin brightness floor (Y, 16–235). Raise it if the screen's glow is read as skin.
    static var lumaFloor: Int {
        get { UserDefaults.standard.object(forKey: "screentouch.luma") as? Int ?? 60 }
        set { UserDefaults.standard.set(newValue, forKey: "screentouch.luma") }
    }
    static var calibration: Homography? {
        get { (UserDefaults.standard.array(forKey: "screentouch.h") as? [Double]).flatMap { $0.count == 9 ? Homography(h: $0) : nil } }
        set { UserDefaults.standard.set(newValue?.h, forKey: "screentouch.h") }
    }

    var allowed: () -> Bool = { true }
    var onReading: (TouchReading, [Bool]) -> Void = { _, _ in }   // for the alignment view / calibration
    /// While calibrating, readings go to the calibrator instead of becoming clicks.
    var calibrating = false

    private let queue = DispatchQueue(label: "jarvis.screentouch", qos: .userInteractive)
    private var session: AVCaptureSession?
    private var downFrames = 0, upFrames = 0
    private var touching = false
    private var lastScreen: CGPoint?
    private var smooth: CGPoint?

    var running: Bool { session != nil }

    func reconcile() {
        if Self.enabled && allowed() { start() } else { stop() }
    }

    private func start() {
        guard session == nil else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { if ok { self.reconcile() } } }
            return
        }
        queue.async {
            guard self.session == nil, let dev = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: dev) else { return }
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
            AmbientTouch.cameraActive = true
            s.startRunning()
            self.session = s
            jarvisLog("screen touch: camera on")
        }
    }

    func stop() {
        queue.async {
            guard let s = self.session else { return }
            s.stopRunning()
            self.session = nil
            if self.touching { self.post(.leftMouseUp, at: self.lastScreen ?? .zero) }
            self.touching = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { AmbientTouch.cameraActive = false }
            jarvisLog("screen touch: camera off")
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let px = CMSampleBufferGetImageBuffer(sb) else { return }
        let mask = Self.skinMask(px, lumaFloor: Self.lumaFloor)
        let r = TouchDetector.detect(mask)
        DispatchQueue.main.async { self.onReading(r, mask) }
        guard !calibrating, let H = Self.calibration else { return }

        // Debounce: two frames to press, two to release.
        if r.state == .touch { downFrames += 1; upFrames = 0 } else { upFrames += 1; downFrames = 0 }
        let p: CGPoint? = r.state == .none ? nil : {
            let raw = H.map(r.point)
            smooth = smooth.map { CGPoint(x: $0.x * 0.5 + raw.x * 0.5, y: $0.y * 0.5 + raw.y * 0.5) } ?? raw
            return smooth
        }()
        if r.state == .none { smooth = nil }
        if !touching, downFrames >= 2, let p {
            touching = true; lastScreen = p
            post(.leftMouseDown, at: p)
        } else if touching, upFrames >= 2 {
            touching = false
            post(.leftMouseUp, at: lastScreen ?? p ?? .zero)
        } else if touching, let p, r.state == .touch {
            if hypot(p.x - (lastScreen?.x ?? p.x), p.y - (lastScreen?.y ?? p.y)) > 3 {
                lastScreen = p
                post(.leftMouseDragged, at: p)
            }
        } else if !touching, r.state == .hover, let p {
            post(.mouseMoved, at: p)          // hovering moves the pointer, so you see where you'll touch
        }
    }

    private func post(_ type: CGEventType, at p: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    /// 160×120 skin mask from a 640×480 420v buffer (every 4th pixel; Cb/Cr from the half-res plane).
    static func skinMask(_ px: CVPixelBuffer, lumaFloor: Int) -> [Bool] {
        CVPixelBufferLockBaseAddress(px, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        let W = TouchDetector.W, H = TouchDetector.H
        var m = [Bool](repeating: false, count: W * H)
        guard CVPixelBufferGetPlaneCount(px) >= 2,
              let yb = CVPixelBufferGetBaseAddressOfPlane(px, 0), let cb = CVPixelBufferGetBaseAddressOfPlane(px, 1) else { return m }
        let pw = CVPixelBufferGetWidthOfPlane(px, 0), ph = CVPixelBufferGetHeightOfPlane(px, 0)
        let yr = CVPixelBufferGetBytesPerRowOfPlane(px, 0), cr = CVPixelBufferGetBytesPerRowOfPlane(px, 1)
        let Y = yb.assumingMemoryBound(to: UInt8.self), C = cb.assumingMemoryBound(to: UInt8.self)
        let sx = max(1, pw / W), sy = max(1, ph / H)
        for gy in 0..<H {
            let y = min(ph - 1, gy * sy)
            for gx in 0..<W {
                let x = min(pw - 1, gx * sx)
                let l = Int(Y[y * yr + x])
                let ci = (y / 2) * cr + (x / 2) * 2
                let cbv = Int(C[ci]), crv = Int(C[ci + 1])
                m[gy * W + gx] = l >= lumaFloor && cbv >= 77 && cbv <= 127 && crv >= 133 && crv <= 173
            }
        }
        return m
    }
}

// MARK: - Calibration + alignment view

/// Full-screen: four targets, touch each one. Shows the camera's skin mask so you can aim the mirror.
final class ScreenTouchCalibrator {
    private var panel: NSPanel?
    private let model = CalibModel()
    private var engine: ScreenTouch?
    private var samples: [CGPoint] = []
    private var collected: [CGPoint] = []
    private var wasTouching = false

    func begin(engine: ScreenTouch) {
        guard let s = NSScreen.main else { return }
        self.engine = engine
        engine.calibrating = true
        collected = []; samples = []
        let f = s.frame
        // Targets 12% in from each corner, in CG (top-left origin) coordinates.
        let cgTop = (NSScreen.screens.first?.frame.height ?? f.height) - f.maxY
        model.targets = [(0.12, 0.12), (0.88, 0.12), (0.88, 0.88), (0.12, 0.88)].map {
            CGPoint(x: f.minX + f.width * $0.0, y: cgTop + f.height * $0.1)
        }
        model.index = 0
        model.message = "Clip the mirror over the camera, then touch the glowing dot."
        let p = KeyablePanel(contentRect: f, styleMask: [.borderless], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false; p.backgroundColor = .clear
        p.sharingType = .none
        p.contentView = NSHostingView(rootView: CalibView(model: model, onCancel: { [weak self] in self?.finish(save: false) }))
        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel = p
        engine.onReading = { [weak self] r, mask in self?.reading(r, mask) }
        engine.reconcile()
    }

    private func reading(_ r: TouchReading, _ mask: [Bool]) {
        model.mask = mask
        model.state = r.state
        if r.state == .touch { samples.append(r.point) }
        let touching = r.state == .touch
        if wasTouching && !touching && samples.count >= 3 {
            // Use the median of the touch's frames for this target.
            let xs = samples.map(\.x).sorted(), ys = samples.map(\.y).sorted()
            collected.append(CGPoint(x: xs[xs.count / 2], y: ys[ys.count / 2]))
            samples = []
            model.index += 1
            if model.index >= model.targets.count {
                finish(save: true)
            } else {
                model.message = "Good. Now the next dot."
            }
        }
        if !touching && !wasTouching { samples = [] }
        wasTouching = touching
    }

    private func finish(save: Bool) {
        if save, let h = Homography.solve(from: collected, to: model.targets) {
            ScreenTouch.calibration = h
            jarvisLog("screen touch: calibrated")
        }
        engine?.calibrating = false
        engine?.onReading = { _, _ in }
        panel?.orderOut(nil)
        panel = nil
    }
}

final class CalibModel: ObservableObject {
    @Published var targets: [CGPoint] = []
    @Published var index = 0
    @Published var message = ""
    @Published var mask: [Bool] = []
    @Published var state: TouchReading.State = .none
}

struct CalibView: View {
    @ObservedObject var model: CalibModel
    var onCancel: () -> Void
    private let ion = Color(red: 0.42, green: 0.84, blue: 1.0)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.82)
                if model.index < model.targets.count {
                    let t = model.targets[model.index]
                    let origin = NSScreen.main?.frame.origin ?? .zero
                    let cgTop = (NSScreen.screens.first?.frame.height ?? geo.size.height) - (NSScreen.main?.frame.maxY ?? geo.size.height)
                    ZStack {
                        Circle().stroke(ion.opacity(0.4), lineWidth: 2).frame(width: 64, height: 64)
                        Circle().fill(ion).frame(width: 14, height: 14)
                    }
                    .position(x: t.x - origin.x, y: t.y - cgTop)
                }
                VStack(spacing: 14) {
                    Text("Screen touch calibration · \(min(model.index + 1, 4)) of 4")
                        .font(.system(size: 22, weight: .light)).foregroundColor(.white)
                    Text(model.message).font(.system(size: 14)).foregroundColor(.white.opacity(0.7))
                    // What the camera sees as skin: aim the mirror until your finger and its reflection both show.
                    Canvas { ctx, size in
                        let W = TouchDetector.W, H = TouchDetector.H
                        let cw = size.width / CGFloat(W), ch = size.height / CGFloat(H)
                        for (i, on) in model.mask.enumerated() where on {
                            ctx.fill(Path(CGRect(x: CGFloat(i % W) * cw, y: CGFloat(i / W) * ch, width: cw, height: ch)),
                                     with: .color(ion.opacity(0.8)))
                        }
                    }
                    .frame(width: 320, height: 240)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
                    Text(model.state == .touch ? "Touching" : model.state == .hover ? "Finger and reflection seen" : "No finger seen")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(model.state == .touch ? ion : .white.opacity(0.6))
                    Button("Cancel (Esc)", action: onCancel).keyboardShortcut(.cancelAction)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .ignoresSafeArea()
    }
}
