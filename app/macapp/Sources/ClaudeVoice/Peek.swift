import SwiftUI
import AppKit

/// One motion for "slide out, respond, slip away" (DESIGN.md → Motion). Music track changes, new cards and
/// "agent done" all go through here, so they share timing, hover-hold and dismissal.
///
/// A peek is a thing that shows itself by flipping model state inside `show` and undoes it in `hide`;
/// the host owns the rest: one visible at a time, a single waiting slot, a TTL that pauses while the
/// pointer is on the island, and Esc / swipe-up to let it go. In: `Motion.open`. Out: `Motion.close`
/// (both turn into fades under Reduce Motion). A peek may fire a LightCue, but the two stay separate.
/// Not for AgentAsk's approval panel: that surface is deliberately its own thing.
final class PeekHost {
    static let shared = PeekHost()

    struct Item {
        let kind: String            // "music", "card", "agent-done": for the log and for replacing
        let ttl: Double
        let priority: Int           // higher preempts a visible peek; equal waits its turn
        let show: () -> Void
        let hide: () -> Void
    }

    static let defaultTTL = 5.0

    private var current: Item?
    private var pending: Item?
    private var timer: DispatchWorkItem?
    private var deadline = Date()
    private var remaining = 0.0
    private var held = false
    private var hovering = false
    private var monitors: [Any] = []
    private var swipe: CGFloat = 0

    var visibleKind: String? { current?.kind }

    /// Slides a peek out. Queue of one visible; one waiting (the newest of the highest priority).
    func present(kind: String, ttl: Double = PeekHost.defaultTTL, priority: Int = 0,
                 show: @escaping () -> Void, hide: @escaping () -> Void) {
        DispatchQueue.main.async {
            let item = Item(kind: kind, ttl: ttl, priority: priority, show: show, hide: hide)
            if let cur = self.current {
                if cur.kind == kind {                     // same thing again: refresh in place
                    self.current = item
                    withAnimation(Motion.open) { item.show() }
                    jarvisLog("peek: show \(kind) (refresh)")
                    self.arm(item.ttl)
                } else if priority > cur.priority {
                    self.end("preempted", then: item)
                } else if self.pending == nil || priority >= self.pending!.priority || self.pending!.kind == kind {
                    self.pending = item
                    jarvisLog("peek: queued \(kind) behind \(cur.kind)")
                }
                return
            }
            self.start(item)
        }
    }

    /// The pointer is on the island: stop the clock. Off it: finish what was left (at least 1.5 s).
    func hover(_ on: Bool) {
        hovering = on
        guard current != nil else { return }
        if on, !held {
            held = true
            remaining = max(deadline.timeIntervalSinceNow, 1.5)
            timer?.cancel()
            jarvisLog("peek: hold (hover)")
        } else if !on, held {
            held = false
            arm(max(remaining, 1.5))
        }
    }

    /// Lets go of the visible peek (or only `kind`'s, if given). Drops a waiting one of that kind too.
    func dismiss(_ why: String, kind: String? = nil) {
        DispatchQueue.main.async {
            if let k = kind, self.pending?.kind == k { self.pending = nil }
            guard let cur = self.current, kind == nil || cur.kind == kind else { return }
            if kind == nil { self.pending = nil }
            self.end(why, then: nil)
        }
    }

    // MARK: Internals

    private func start(_ item: Item) {
        current = item
        held = hovering
        withAnimation(Motion.open) { item.show() }
        jarvisLog("peek: show \(item.kind)")
        if hovering { remaining = item.ttl; jarvisLog("peek: hold (hover)") } else { arm(item.ttl) }
        installMonitors()
    }

    private func arm(_ seconds: Double) {
        timer?.cancel()
        deadline = Date().addingTimeInterval(seconds)
        let w = DispatchWorkItem { [weak self] in self?.end("ttl", then: nil) }
        timer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    private func end(_ why: String, then next: Item?) {
        timer?.cancel(); timer = nil
        removeMonitors()
        if let cur = current {
            current = nil
            withAnimation(Motion.close) { cur.hide() }
            jarvisLog("peek: dismiss \(why) · \(cur.kind)")
        }
        held = false
        guard let n = next ?? pending else { return }
        if next == nil { pending = nil }
        // Let the slip-away read before the next one slides out.
        DispatchQueue.main.asyncAfter(deadline: .now() + (Motion.reduce ? 0.15 : 0.35)) { [weak self] in
            guard let self else { return }
            if self.current == nil { self.start(n) } else { self.pending = n }
        }
    }

    // Esc and a swipe up dismiss. Monitors exist only while a peek is up (event sources, no polling).
    private func installMonitors() {
        removeMonitors()
        let key: (NSEvent) -> Void = { [weak self] e in if e.keyCode == 53 { self?.dismiss("esc") } }
        let scroll: (NSEvent) -> Void = { [weak self] e in self?.scrolled(e) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: key) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: scroll) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { e in key(e); return e }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { e in scroll(e); return e }) { monitors.append(m) }
        swipe = 0
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
    }

    private func scrolled(_ e: NSEvent) {
        guard hovering, current != nil else { return }      // only a swipe on the island itself
        let up = e.isDirectionInvertedFromDevice ? e.scrollingDeltaY < 0 : e.scrollingDeltaY > 0
        swipe = up ? swipe + abs(e.scrollingDeltaY) : 0
        if swipe > 24 { swipe = 0; dismiss("swipe") }
    }
}

extension AnyTransition {
    /// The Peek entrance/exit for content drawn inside the island: from under the notch, scale 0.92→1 and
    /// y -8→0; leaves up and fading. Reduce Motion: a plain fade.
    static var peek: AnyTransition {
        Motion.reduce ? .opacity
            : .opacity.combined(with: .scale(scale: 0.92, anchor: .top)).combined(with: .offset(y: -8))
    }
}
