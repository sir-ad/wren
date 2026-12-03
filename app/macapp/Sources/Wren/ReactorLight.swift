// ReactorLight — the reactor's light, drawn by the GPU.
//
// The core, the glow it emits and the halo ring come from one fragment shader. Its source is the Metal twin of
// `shaders/reactor.wgsl` (the website draws that file with WebGPU); change both together.
//
// Budgets (DESIGN.md → Budgets): the shader is compiled once, at first use, from source (no Metal toolchain needed
// at build time). A light only animates while `running` and its window is on screen; otherwise it draws one frame and
// stops. Reduce Motion freezes time. Gallery and render modes get a still frame read back from an offscreen texture,
// because a window snapshot can't see a Metal layer.

import AppKit
import MetalKit
import SwiftUI

/// The Metal twin of `shaders/reactor.wgsl`.
enum ReactorShader {
    static let msl = """
    #include <metal_stdlib>
    using namespace metal;

    struct U { float2 size; float time; float level; float4 color; float power; float mode; float2 pad; };
    struct VOut { float4 pos [[position]]; float2 p; };

    vertex VOut reactor_vs(uint vid [[vertex_id]]) {
        float2 q = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);   // one triangle covers the view
        VOut o; o.pos = float4(q, 0.0, 1.0); o.p = q; return o;
    }

    float4 reactor(float2 p, float t, float level, float mode, float power, float3 col) {
        float r = length(p);
        float a = atan2(p.y, p.x);
        float working = (mode >= 0.5 && mode < 3.5) ? 1.0 : 0.0;
        float sleep = mode > 5.5 ? 1.0 : 0.0;
        float breathe = 0.5 + 0.5 * sin(t * 1.5708);

        float core = smoothstep(0.44, 0.405, r);
        float2 h = p - float2(-0.12, 0.13);
        float hot = exp(-dot(h, h) * 14.0);
        float bands = 0.94 + 0.06 * sin(a * 3.0 + r * 16.0 - t * (0.6 + 1.4 * working));
        float3 coreCol = mix(col * bands, float3(1.0), clamp(hot, 0.0, 1.0) * 0.85);

        float amt = (0.55 + 0.2 * breathe + 0.5 * level) * power * (1.0 - 0.6 * sleep);
        float glow = exp(-5.5 * max(r - 0.40, 0.0)) * smoothstep(1.0, 0.5, r) * amt;

        float rr = r - 0.72 - 0.035 * level * sin(a * 6.0 + t * 5.0);
        float halo = exp(-320.0 * rr * rr) * (0.18 + 0.42 * working) * power;

        float outer = (glow + halo) * (1.0 - core);
        float alpha = clamp(core + outer, 0.0, 1.0);
        float3 rgb = min(coreCol * core * (1.0 - 0.45 * sleep) + col * outer, float3(alpha));
        return float4(rgb, alpha);
    }

    fragment float4 reactor_fs(VOut in [[stage_in]], constant U& u [[buffer(0)]]) {
        return reactor(in.p, u.time, u.level, u.mode, u.power, u.color.rgb);
    }
    """
}

/// What the shader reads each frame. The layout matches `struct U` in the shader (48 bytes).
struct ReactorUniforms {
    var size: SIMD2<Float> = .zero
    var time: Float = 0
    var level: Float = 0
    var color: SIMD4<Float> = .zero
    var power: Float = 1
    var mode: Float = 0
    var pad: SIMD2<Float> = .zero

    static func mode(_ m: ReactorMode) -> Float {
        switch m {
        case .idle: return 0
        case .listening: return 1
        case .thinking: return 2
        case .speaking: return 3
        case .done: return 4
        case .attention: return 5
        case .sleep: return 6
        }
    }

    static func rgba(_ c: Color) -> SIMD4<Float> {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
        return SIMD4(Float(n.redComponent), Float(n.greenComponent), Float(n.blueComponent), 1)
    }
}

/// The one device, queue and pipeline every reactor light shares. Built lazily, on the main thread, at first use.
@MainActor
final class ReactorRenderer {
    static let shared = ReactorRenderer()
    let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?
    private var stills: [String: CGImage] = [:]

    var available: Bool { pipeline != nil }

    private init() {
        let d = MTLCreateSystemDefaultDevice()
        device = d
        queue = d?.makeCommandQueue()
        guard let d, let lib = try? d.makeLibrary(source: ReactorShader.msl, options: nil) else {
            pipeline = nil
            return
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "reactor_vs")
        desc.fragmentFunction = lib.makeFunction(name: "reactor_fs")
        if let ca = desc.colorAttachments[0] {
            ca.pixelFormat = .bgra8Unorm
            ca.isBlendingEnabled = true          // premultiplied over
            ca.sourceRGBBlendFactor = .one
            ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
            ca.sourceAlphaBlendFactor = .one
            ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        pipeline = try? d.makeRenderPipelineState(descriptor: desc)
    }

    func encode(_ enc: MTLRenderCommandEncoder, _ uniforms: ReactorUniforms) {
        guard let pipeline else { return }
        var u = uniforms
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<ReactorUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    func commandBuffer() -> MTLCommandBuffer? { queue?.makeCommandBuffer() }

    /// One frame read back into a CGImage, for galleries and window snapshots. Cached by look and size.
    func still(_ u: ReactorUniforms, side: Int) -> CGImage? {
        let key = "\(u.color)|\(u.mode)|\(u.level)|\(side)"
        if let hit = stills[key] { return hit }
        guard let device, side > 0, let cb = commandBuffer() else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side,
                                                          mipmapped: false)
        td.usage = [.renderTarget]
        td.storageMode = .managed
        guard let tex = device.makeTexture(descriptor: td) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encode(enc, u)
        enc.endEncoding()
        if let blit = cb.makeBlitCommandEncoder() {
            blit.synchronize(resource: tex)
            blit.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        tex.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: space, bitmapInfo: info),
              let img = ctx.makeImage() else { return nil }
        stills[key] = img
        return img
    }
}

/// The reactor's light at any size. Put the ring, ticks and eyes on top of it.
struct ReactorLight: View {
    var color: Color
    var mode: ReactorMode = .idle
    var level: CGFloat = 0
    /// false while hidden or at rest: one frame, then nothing runs.
    var running = true

    /// Galleries and `--render-ui` snapshot windows, which can't see a Metal layer: draw a still instead.
    static let stills: Bool = {
        let a = CommandLine.arguments
        return a.contains("--island-gallery") || a.contains("--welcome-gallery") || a.contains("--render-ui")
    }()

    var body: some View {
        GeometryReader { g in
            if ReactorLight.stills || !ReactorRenderer.shared.available {
                still(g.size)
            } else {
                ReactorMetal(uniforms: uniforms(g.size, time: 0), running: running && !Motion.reduce)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func uniforms(_ size: CGSize, time: Float) -> ReactorUniforms {
        ReactorUniforms(size: SIMD2(Float(size.width), Float(size.height)), time: time, level: Float(level),
                        color: ReactorUniforms.rgba(color), power: 1, mode: ReactorUniforms.mode(mode))
    }

    @ViewBuilder private func still(_ size: CGSize) -> some View {
        let scale: CGFloat = 2
        let side = Int(ceil(min(size.width, size.height) * scale))
        if let img = ReactorRenderer.shared.still(uniforms(size, time: 1), side: side) {
            Image(decorative: img, scale: scale).resizable().frame(width: size.width, height: size.height)
        } else {
            // No GPU: the old soft disc, so Wren still has a face.
            Circle()
                .fill(RadialGradient(colors: [HUDInk.base, color, color.opacity(0)], center: .center,
                                     startRadius: 0, endRadius: min(size.width, size.height) / 2))
        }
    }
}

/// The live layer: an MTKView that draws at 30 fps while running and visible, and once otherwise.
private struct ReactorMetal: NSViewRepresentable {
    var uniforms: ReactorUniforms
    var running: Bool

    func makeNSView(context: Context) -> ReactorView {
        let v = ReactorView(frame: .zero, device: ReactorRenderer.shared.device)
        v.apply(uniforms, running: running)
        return v
    }

    func updateNSView(_ v: ReactorView, context: Context) { v.apply(uniforms, running: running) }

    static func dismantleNSView(_ v: ReactorView, coordinator: ()) { v.stop() }
}

private final class ReactorView: MTKView, MTKViewDelegate {
    private var uniforms = ReactorUniforms()
    private var wantsRunning = false
    private let born = CACurrentMediaTime()
    private var occlusion: NSObjectProtocol?

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        delegate = self
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        framebufferOnly = true
        preferredFramesPerSecond = 30
        layer?.isOpaque = false
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        isPaused = true
        enableSetNeedsDisplay = true
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func apply(_ u: ReactorUniforms, running: Bool) {
        let looks = u.color != uniforms.color || u.mode != uniforms.mode || u.level != uniforms.level
        uniforms.color = u.color
        uniforms.mode = u.mode
        uniforms.level = u.level
        wantsRunning = running
        updatePause()
        if isPaused && looks { needsDisplay = true }
    }

    func stop() {
        wantsRunning = false
        updatePause()
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        occlusion = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        occlusion = nil
        if let w = window {
            occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                               object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePause() }
            }
        }
        updatePause()
        needsDisplay = true
    }

    /// Animate only while asked to and actually on screen; otherwise draw on demand.
    private func updatePause() {
        let visible = window?.occlusionState.contains(.visible) ?? false
        let run = wantsRunning && visible
        if run == !isPaused { return }
        isPaused = !run
        enableSetNeedsDisplay = !run
        if !run { needsDisplay = true }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDisplay = true }

    func draw(in view: MTKView) {
        let renderer = ReactorRenderer.shared
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cb = renderer.commandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        let age = CACurrentMediaTime() - born
        var u = uniforms
        u.size = SIMD2(Float(drawableSize.width), Float(drawableSize.height))
        u.time = Motion.reduce ? 0 : Float(age.truncatingRemainder(dividingBy: 3600))
        u.power = Motion.reduce ? 1 : Float(min(1, age / 0.7))
        renderer.encode(enc, u)
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
        // The ignite takes 0.7 s; a paused light keeps drawing until it has finished.
        if isPaused && age < 0.75 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { [weak self] in self?.needsDisplay = true }
        }
    }
}
