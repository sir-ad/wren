// FloatingCards — answers that float out of the notch as glass cards you can keep.
//
// • A rich answer (one with widgets) floats out when the notch folds away; it fades after
//   30 s unless you hover it or pin it. "Float" in the answer pins one straight away.
// • Cards are draggable (anywhere on the card), stack top-right, max 3 (oldest unpinned goes).
// • A pinned live agenda ("pin my agenda") refreshes itself: a mini-window that follows you
//   across Spaces and full-screen apps.
// • Every card disappears while you share your screen, and comes back after.

import AppKit
import SwiftUI

/// Where the notch's "Float" button and voice commands reach the card manager.
enum FloatHub {
    static var floatCurrent: () -> Void = {}
}

final class CardModel: ObservableObject, Identifiable {
    let id = UUID()
    @Published var title: String
    @Published var body: String
    @Published var widgets: [JarvisWidget]
    @Published var pinned: Bool
    @Published var hovering = false
    var live: (() -> (String, [JarvisWidget]))?   // refresh source for live cards
    weak var panel: NSWindow?
    private var grab: CGPoint?

    /// Drag the card by following the pointer (works for borderless, non-key panels).
    func drag(ended: Bool) {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        if ended { grab = nil; return }
        if grab == nil { grab = CGPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY) }
        if let g = grab { panel.setFrameOrigin(CGPoint(x: mouse.x - g.x, y: mouse.y - g.y)) }
        pinned = true   // moved it somewhere on purpose: keep it
    }

    init(title: String, body: String, widgets: [JarvisWidget], pinned: Bool) {
        self.title = title; self.body = body; self.widgets = widgets; self.pinned = pinned
    }
}

final class FloatingCards {
    private var panels: [(model: CardModel, panel: NSPanel, timer: DispatchWorkItem?)] = [] {
        didSet { if panels.count != oldValue.count { onCount(panels.count) } }
    }
    var onCount: (Int) -> Void = { _ in }

    /// Gestures: pin the newest card, or close the newest one you haven't pinned.
    func pinNewest() { if let m = panels.last?.model, !m.pinned { togglePin(m) } }
    func closeNewest() {
        if let e = panels.last(where: { !$0.model.pinned }) ?? panels.last { close(e.model) }
    }
    private var hidden = false
    private var liveTimer: Timer?

    // MARK: Spawning

    func spawn(title: String, body: String, widgets: [JarvisWidget], pinned: Bool,
               live: (() -> (String, [JarvisWidget]))? = nil) {
        DispatchQueue.main.async {
            guard !widgets.isEmpty || !body.isEmpty else { return }
            // Keep it to three: drop the oldest unpinned (or the oldest of all).
            if self.panels.count >= 3, let i = self.panels.firstIndex(where: { !$0.model.pinned }) ?? self.panels.indices.first {
                self.close(self.panels[i].model)
            }
            let m = CardModel(title: title, body: body, widgets: widgets, pinned: pinned)
            m.live = live
            let view = GlassCard(model: m, onClose: { [weak self] in self?.close(m) },
                                 onPin: { [weak self] in self?.togglePin(m) })
            let host = FirstClickHostingView(rootView: view)
            let size = host.fittingSize
            let w: CGFloat = 380, h = min(max(size.height, 120), 560)
            let p = CardPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.level = .floating
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.sharingType = .none
            host.frame = NSRect(x: 0, y: 0, width: w, height: h)
            p.contentView = host
            m.panel = p
            self.panels.append((m, p, nil))
            self.layout(animatedNew: p)
            if !self.hidden { p.orderFrontRegardless() }
            self.scheduleFade(m)
            if live != nil { self.startLiveRefresh() }
        }
    }

    /// Top-right stack below the menu bar, newest on top.
    private func layout(animatedNew: NSPanel? = nil) {
        guard let s = NSScreen.main else { return }
        var y = s.visibleFrame.maxY - 16
        for entry in panels.reversed() {
            let f = entry.panel.frame
            let target = NSRect(x: s.visibleFrame.maxX - f.width - 16, y: y - f.height, width: f.width, height: f.height)
            y -= f.height + 12
            if entry.panel === animatedNew {
                entry.panel.setFrame(target.offsetBy(dx: 30, dy: 0), display: false)
                entry.panel.alphaValue = 0
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = Motion.reduce ? 0.12 : 0.32
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
                    entry.panel.animator().setFrame(target, display: true)
                    entry.panel.animator().alphaValue = 1
                }
            } else if !entry.model.pinned || entry.panel.frame.origin.x > s.visibleFrame.maxX - f.width - 40 {
                // only re-stack cards the user hasn't dragged elsewhere
                entry.panel.animator().setFrame(target, display: true)
            }
        }
    }

    private func scheduleFade(_ m: CardModel) {
        guard let i = panels.firstIndex(where: { $0.model === m }) else { return }
        panels[i].timer?.cancel()
        guard !m.pinned else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if m.hovering || m.pinned { self.scheduleFade(m); return }
            self.close(m)
        }
        panels[i].timer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
    }

    func togglePin(_ m: CardModel) {
        m.pinned.toggle()
        if m.pinned, let i = panels.firstIndex(where: { $0.model === m }) { panels[i].timer?.cancel() }
        else { scheduleFade(m) }
    }

    func close(_ m: CardModel) {
        guard let i = panels.firstIndex(where: { $0.model === m }) else { return }
        let p = panels[i].panel
        panels[i].timer?.cancel()
        panels.remove(at: i)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
        layout()
        if !panels.contains(where: { $0.model.live != nil }) { liveTimer?.invalidate(); liveTimer = nil }
    }

    /// Screen share / panic: every card leaves the screen (and comes back after).
    func setHidden(_ h: Bool) {
        hidden = h
        for e in panels { if h { e.panel.orderOut(nil) } else { e.panel.orderFrontRegardless() } }
    }

    private func startLiveRefresh() {
        guard liveTimer == nil else { return }
        let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in
            for e in self?.panels ?? [] {
                if let src = e.model.live {
                    let (body, ws) = src()
                    withAnimation(Motion.state) { e.model.body = body; e.model.widgets = ws }
                }
            }
        }
        t.tolerance = 20
        RunLoop.main.add(t, forMode: .common)
        liveTimer = t
    }
}

/// A floating panel that can take a click without stealing focus from your app.
final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - The card

struct GlassCard: View {
    @ObservedObject var model: CardModel
    var onClose: () -> Void
    var onPin: () -> Void
    @ObservedObject private var live = NotchLive.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Reactor(mode: .idle, color: Color(red: 0.42, green: 0.84, blue: 1.0), size: 22, showEyes: false, running: false)
                Text(model.title).font(.system(size: 12.5, weight: .semibold)).foregroundColor(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 6)
                CardIcon(symbol: model.pinned ? "pin.fill" : "pin", active: model.pinned, action: onPin)
                    .help(model.pinned ? "Unpin" : "Keep this card")
                CardIcon(symbol: "xmark", active: false, action: onClose)
                    .help("Close")
            }
            if !model.body.isEmpty {
                Text(model.body).font(.system(size: 13.5)).foregroundColor(.white.opacity(0.88))
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if !model.widgets.isEmpty { WidgetStack(widgets: model.widgets) }
        }
        .padding(16)
        .frame(width: 380, alignment: .topLeading)
        .background(
            ZStack {
                Glass()
                LinearGradient(colors: [Color.black.opacity(0.42), Color.black.opacity(0.62)], startPoint: .top, endPoint: .bottom)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.7))
        .onHover { model.hovering = $0 }
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { _ in model.drag(ended: false) }
            .onEnded { _ in model.drag(ended: true) })
        .environment(\.colorScheme, .dark)
    }
}

private struct CardIcon: View {
    var symbol: String
    var active: Bool
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                .foregroundColor(active ? Color(red: 0.42, green: 0.84, blue: 1.0) : .white.opacity(hover ? 0.9 : 0.5))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(hover ? 0.14 : 0.06)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(label)
    }

    private var label: String {
        switch symbol {
        case "xmark": return "Close"
        case "pin.fill": return "Unpin"
        case "pin": return "Keep this card"
        default: return symbol
        }
    }
}
