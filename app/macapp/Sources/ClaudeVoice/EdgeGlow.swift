// EdgeGlow — presence without taking space. A thin light along the screen edges that
// breathes while Jarvis listens (coral), thinks (accent, slow) or speaks (accent), and
// pulses once when it has something for you. Core Animation only (no per-frame CPU); the
// edge windows exist only while lit. Never shown during a call or a screen share.

import AppKit
import QuartzCore

final class EdgeGlow {
    enum Mode: Equatable { case off, listening, thinking, speaking }

    private var panels: [NSPanel] = []
    private var mode: Mode = .off
    private var suppressed = false
    private var pulseWork: DispatchWorkItem?
    var accent: () -> NSColor = { NSColor(srgbRed: 0.42, green: 0.84, blue: 1.0, alpha: 1) }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "edgeGlow") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "edgeGlow") }
    }

    func set(_ m: Mode) {
        guard m != mode else { return }
        mode = m
        render()
    }

    /// Calls and screen shares: nothing on the edges at all.
    func setSuppressed(_ s: Bool) {
        suppressed = s
        render()
    }

    /// One soft flash ("I have something for you").
    func pulse() {
        guard Self.enabled, !suppressed, mode == .off else { return }
        show(color: accent(), breathe: nil, peak: 0.55)
        pulseWork?.cancel()
        let w = DispatchWorkItem { [weak self] in if self?.mode == .off { self?.hide() } }
        pulseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
    }

    private func render() {
        guard Self.enabled, !suppressed else { hide(); return }
        switch mode {
        case .off: hide()
        case .listening: show(color: NSColor(srgbRed: 1.0, green: 0.42, blue: 0.36, alpha: 1), breathe: 0.9, peak: 0.75)
        case .thinking: show(color: accent(), breathe: 2.4, peak: 0.55)
        case .speaking: show(color: accent(), breathe: 1.4, peak: 0.65)
        }
    }

    private func screen() -> NSScreen? { NSScreen.main ?? NSScreen.screens.first }

    private func makePanels() {
        guard panels.isEmpty, let s = screen() else { return }
        let f = s.frame, t: CGFloat = 5
        let rects = [CGRect(x: f.minX, y: f.maxY - t, width: f.width, height: t),   // top
                     CGRect(x: f.minX, y: f.minY, width: f.width, height: t),       // bottom
                     CGRect(x: f.minX, y: f.minY, width: t, height: f.height),      // left
                     CGRect(x: f.maxX - t, y: f.minY, width: t, height: f.height)]  // right
        for (i, r) in rects.enumerated() {
            let p = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            p.sharingType = .none
            let v = NSView(frame: CGRect(origin: .zero, size: r.size))
            v.wantsLayer = true
            let g = CAGradientLayer()
            g.frame = v.bounds
            // Brightest at the very edge, fading inward.
            switch i {
            case 0: g.startPoint = CGPoint(x: 0.5, y: 1); g.endPoint = CGPoint(x: 0.5, y: 0)
            case 1: g.startPoint = CGPoint(x: 0.5, y: 0); g.endPoint = CGPoint(x: 0.5, y: 1)
            case 2: g.startPoint = CGPoint(x: 0, y: 0.5); g.endPoint = CGPoint(x: 1, y: 0.5)
            default: g.startPoint = CGPoint(x: 1, y: 0.5); g.endPoint = CGPoint(x: 0, y: 0.5)
            }
            v.layer?.addSublayer(g)
            p.contentView = v
            panels.append(p)
        }
    }

    private func show(color: NSColor, breathe: Double?, peak: Float) {
        makePanels()
        for p in panels {
            guard let g = p.contentView?.layer?.sublayers?.first as? CAGradientLayer else { continue }
            g.colors = [color.withAlphaComponent(0.95).cgColor, color.withAlphaComponent(0).cgColor]
            g.removeAllAnimations()
            if let period = breathe, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = peak * 0.35; a.toValue = peak
                a.duration = period; a.autoreverses = true; a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                g.add(a, forKey: "breathe")
            } else {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 0; a.toValue = peak; a.duration = 0.35; a.autoreverses = true
                a.timingFunction = CAMediaTimingFunction(name: .easeOut)
                g.opacity = 0
                g.add(a, forKey: "pulse")
            }
            if breathe != nil { g.opacity = peak }
            p.orderFrontRegardless()
        }
    }

    private func hide() {
        for p in panels { p.orderOut(nil) }
        panels.forEach { ($0.contentView?.layer?.sublayers?.first)?.removeAllAnimations() }
    }
}
