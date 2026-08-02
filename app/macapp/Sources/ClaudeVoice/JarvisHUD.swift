// JarvisHUD — floating Siri-style soundwave shown while ClaudeVoice is
// listening / transcribing / thinking / speaking. Borderless, click-through,
// bottom-center of the main screen. Layered sine waves whose amplitude is
// driven by REAL audio levels: the mic while recording, the synthesized
// voice while speaking. Cyan for the AI, warm red while the mic is live.

import AppKit

final class JarvisHUD {
    enum Mode { case recording, transcribing, thinking, speaking }

    private var panel: NSPanel?
    private var view: JarvisView?
    private var generation = 0

    func show(_ mode: Mode) {
        DispatchQueue.main.async {
            self.generation += 1
            self.ensurePanel()
            guard let panel = self.panel, let view = self.view else { return }
            view.mode = mode
            view.start()
            if !panel.isVisible || panel.alphaValue < 1 {
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    panel.animator().alphaValue = 1
                }
            }
        }
    }

    func hide() {
        DispatchQueue.main.async {
            self.generation += 1
            let gen = self.generation
            guard let panel = self.panel, panel.isVisible else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.4
                panel.animator().alphaValue = 0
            }, completionHandler: {
                guard gen == self.generation else { return } // re-shown meanwhile
                panel.orderOut(nil)
                self.view?.stop()
            })
        }
    }

    /// Feed a live audio level, 0…1 (mic while recording, voice while speaking).
    func setLevel(_ level: CGFloat) {
        DispatchQueue.main.async { self.view?.targetLevel = level }
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let width: CGFloat = 480
        let height: CGFloat = 170
        let screen = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(
            x: screen.midX - width / 2,
            y: screen.minY + 48,
            width: width, height: height
        )
        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.alphaValue = 0
        let v = JarvisView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        p.contentView = v
        panel = p
        view = v
    }
}

final class JarvisView: NSView {
    var mode: JarvisHUD.Mode = .thinking
    var targetLevel: CGFloat = 0

    private var level: CGFloat = 0
    private var phase: CGFloat = 0
    private var timer: Timer?

    // Layered waves: (speed, frequency, amplitude multiplier, alpha, line width)
    private let waves: [(speed: CGFloat, freq: CGFloat, amp: CGFloat,
                         alpha: CGFloat, width: CGFloat)] = [
        (1.00, 1.9, 1.00, 0.95, 3.0),
        (1.45, 2.8, 0.62, 0.55, 2.0),
        (0.75, 1.3, 0.48, 0.40, 2.0),
        (1.90, 3.7, 0.30, 0.30, 1.5),
    ]

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        phase += 0.055
        // Ambient floor keeps the wave alive; real levels ride on top of it.
        let ambient: CGFloat
        switch mode {
        case .recording:    ambient = 0.05
        case .transcribing: ambient = 0.20 + 0.08 * sin(phase * 3.0)
        case .thinking:     ambient = 0.14 + 0.08 * sin(phase * 1.4)
        case .speaking:     ambient = 0.08
        }
        let goal = max(ambient, targetLevel)
        // Fast attack, slower release — reads as speech cadence.
        level += (goal - level) * (goal > level ? 0.55 : 0.18)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let accent: NSColor = mode == .recording
            ? NSColor(calibratedRed: 1.00, green: 0.36, blue: 0.30, alpha: 1)
            : NSColor(calibratedRed: 0.30, green: 0.85, blue: 1.00, alpha: 1)

        let midY = bounds.midY
        let inset: CGFloat = 16
        let usable = bounds.width - inset * 2
        let maxAmp = bounds.height * 0.40

        ctx.setShadow(offset: .zero, blur: 10,
                      color: accent.withAlphaComponent(0.8).cgColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Faint baseline the waves ride on.
        ctx.setStrokeColor(accent.withAlphaComponent(0.20).cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: inset, y: midY))
        ctx.addLine(to: CGPoint(x: inset + usable, y: midY))
        ctx.strokePath()

        let steps = 140
        for wave in waves {
            ctx.setStrokeColor(accent.withAlphaComponent(wave.alpha).cgColor)
            ctx.setLineWidth(wave.width)
            var started = false
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps) // 0…1 across the width
                let x = inset + t * usable
                // Envelope pins the wave to the baseline at both edges and
                // gives it a full belly in the middle, Siri-style.
                let envelope = pow(sin(t * .pi), 1.4)
                // Two summed sines per layer so crests wander instead of
                // looking like a static standing wave.
                let s1 = sin(t * wave.freq * 2 * .pi + phase * wave.speed * 3.0)
                let s2 = sin(t * wave.freq * 1.5 * .pi - phase * wave.speed * 1.9 + 1.3)
                let y = midY + maxAmp * level * wave.amp * envelope * (0.65 * s1 + 0.35 * s2)
                if started {
                    ctx.addLine(to: CGPoint(x: x, y: y))
                } else {
                    ctx.move(to: CGPoint(x: x, y: y))
                    started = true
                }
            }
            ctx.strokePath()
        }
    }
}
