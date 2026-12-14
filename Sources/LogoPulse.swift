import SwiftUI
import MetalKit

// Mounted exclusively behind the empty-state wordmark.
struct LogoPulse: NSViewRepresentable {
    var dropActive: Bool = false
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> PulseSurface {
        PulseSurface(frame: .zero, device: MTLCreateSystemDefaultDevice())
    }

    func updateNSView(_ view: PulseSurface, context: Context) {
        view.dark = scheme == .dark
        view.setDropActive(dropActive)
    }

    static func dismantleNSView(_ view: PulseSurface, coordinator: ()) {
        view.stop()
    }
}

final class PulseSurface: MTKView, MTKViewDelegate {
    var dark = false
    private var stopped = false
    private var dropActive = false
    private var pointerInside = false
    private var simTime: Float = 0
    private var lastFrame = CACurrentMediaTime()
    private var lastInteraction = CACurrentMediaTime()

    private var cursor = SIMD2<Float>.zero
    private var trail = SIMD2<Float>.zero
    private var velocity = SIMD2<Float>.zero
    private var influence: Float = 0
    private var dropBoost: Float = 0
    private var calm: Float = 1
    private var trackingArea: NSTrackingArea?
    private var lastPulse: CFTimeInterval = -100
    private var clickMonitor: Any?
    private var screenMaxFPS: Int = 60

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private struct FrameUniforms {
        var time: Float
        var scale: Float
        var baseOpacity: Float
        var isDark: Float
        var calm: Float
        var dropBoost: Float
        var dt: Float
        var pad: Float = 0
    }

    private struct PointerUniforms {
        var pos: SIMD2<Float>
        var trail: SIMD2<Float>
        var vel: SIMD2<Float>
        var influence: Float
        var pulseAge: Float
    }

    // Keep immutable GPU resources across repeated clears of the queue.
    // `state` holds each grain's pointer-driven offset and velocity (32 bytes a grain).
    private struct Field {
        let queue: MTLCommandQueue
        let render: MTLRenderPipelineState
        let step: MTLComputePipelineState
        let points: MTLBuffer
        let state: MTLBuffer
        let count: Int
    }

    private static var cachedField: Field?
    private static var fieldLoadStarted = false
    private static var fieldWaiters: [() -> Void] = []

    private static func ensureField(onReady: @escaping () -> Void) {
        if cachedField != nil { return }
        fieldWaiters.append(onReady)
        guard !fieldLoadStarted else { return }
        fieldLoadStarted = true
        DispatchQueue.global(qos: .userInitiated).async {
            let built = buildField()
            DispatchQueue.main.async {
                cachedField = built
                let waiters = fieldWaiters
                fieldWaiters.removeAll()
                for waiter in waiters { waiter() }
            }
        }
    }

    private static func buildField() -> Field? {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue() else { return nil }
        // Prefer the precompiled library; fall back to the bundled shader source
        // when the build machine had no Metal toolchain.
        let library: MTLLibrary? = {
            if let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
               let compiled = try? gpu.makeLibrary(URL: url) {
                return compiled
            }
            guard let url = Bundle.main.url(forResource: "Ripple", withExtension: "metal"),
                  let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return try? gpu.makeLibrary(source: source, options: nil)
        }()
        guard let library,
              let vertex = library.makeFunction(name: "contourVertex"),
              let fragment = library.makeFunction(name: "contourFragment"),
              let kernel = library.makeFunction(name: "contourStep"),
              let step = try? gpu.makeComputePipelineState(function: kernel) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let render = try? gpu.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        let seeds = contourSeeds()
        let count = seeds.count / 2
        guard count > 0, let points = seeds.withUnsafeBytes({ bytes in
            gpu.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }), let state = gpu.makeBuffer(length: count * 32, options: .storageModePrivate) else { return nil }
        // Private memory is not guaranteed to start zeroed.
        if let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() {
            blit.fill(buffer: state, range: 0..<state.length, value: 0)
            blit.endEncoding()
            command.commit()
        }
        return Field(queue: queue, render: render, step: step, points: points, state: state, count: count)
    }

    // Derive rays from the SVG at 3x. Reject paths into counters and neighbouring
    // strokes, then spread the exposed edges into a soft outward fan.
    private static func contourSeeds() -> [SIMD4<Float>] {
        let w = 336, h = 221
        guard let url = Bundle.main.url(forResource: "otherform-word-box", withExtension: "svg"),
              let image = NSImage(contentsOf: url),
              let mask = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
              else { return [] }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: mask, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = mask.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        func solid(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < w && y < h && data[y * mask.bytesPerRow + x * 4 + 3] >= 128
        }
        var result = [SIMD4<Float>]()
        result.reserveCapacity(6400)
        for y in 0..<h {
            for x in 0..<w where solid(x, y) {
                if solid(x - 1, y) && solid(x + 1, y) && solid(x, y - 1) && solid(x, y + 1) { continue }
                var normal = SIMD2<Float>.zero
                for j in -3...3 {
                    for i in -3...3 where solid(x + i, y + j) { normal -= SIMD2(Float(i), Float(j)) }
                }
                guard simd_length(normal) > 0 else { continue }
                normal = simd_normalize(normal)
                let origin = SIMD2<Float>((Float(x) + 0.5) / 3 - 56, (Float(y) + 0.5) / 3 - 36.83)
                let outward = simd_normalize(origin)
                for _ in 0..<6 {
                    let tilt = Float.random(in: -0.68...0.68)
                    let tangent = SIMD2(-normal.y, normal.x)
                    let ray = simd_normalize(normal + outward * 0.55 + tangent * tilt)
                    guard simd_dot(ray, outward) > 0.18, simd_dot(ray, normal) > 0.35 else { continue }
                    var escapes = false
                    for step in 2...410 {
                        let point = SIMD2(Float(x), Float(y)) + ray * Float(step)
                        let px = Int(point.x.rounded()), py = Int(point.y.rounded())
                        if px < 0 || px >= w || py < 0 || py >= h { escapes = true; break }
                        if solid(px, py) { break }
                    }
                    guard escapes else { continue }
                    result.append(SIMD4(origin.x, origin.y, ray.x, ray.y))
                    result.append(SIMD4(0, .random(in: 0...1), .random(in: 0...1), .random(in: 0...1)))
                }
            }
        }

        let bearings = stride(from: 0, to: result.count, by: 2).map { i in
            let e = result[i]
            return (index: i, angle: atan2(e.y + 65 * e.w, e.x + 65 * e.z))
        }.sorted { $0.angle < $1.angle }
        for (rank, bearing) in bearings.enumerated() {
            let theta = 2 * Float.pi * (Float(rank) + 0.5) / Float(bearings.count) - Float.pi
            result[bearing.index + 1].x = theta
        }
        return result
    }

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        isPaused = true
        layer?.isOpaque = false
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        preferredFramesPerSecond = 60
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("Programmatic view") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        wakeForInteraction()
    }

    override func mouseMoved(with event: NSEvent) {
        pointerInside = true
        wakeForInteraction()
    }

    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        lastInteraction = CACurrentMediaTime()
    }

    func setDropActive(_ active: Bool) {
        guard dropActive != active else { return }
        dropActive = active
        if active { pulse(); wakeForInteraction() }
        else { lastInteraction = CACurrentMediaTime() }
    }

    private var isVisible: Bool {
        #if MOTION_PREVIEW
        if Self.demo { return window != nil }
        #endif
        return window?.occlusionState.contains(.visible) == true
    }

    // Animate only for the key window or an incoming drag; everything else sleeps.
    private var isActive: Bool {
        #if MOTION_PREVIEW
        if Self.demo { return true }
        #endif
        return window?.isKeyWindow == true || dropActive
    }

    private func wakeForInteraction() {
        lastInteraction = CACurrentMediaTime()
        guard !stopped, isVisible, isActive else { return }
        guard Self.cachedField != nil else {
            Self.ensureField { [weak self] in self?.visibilityChanged() }
            return
        }
        if isPaused {
            lastFrame = CACurrentMediaTime()
            isPaused = false
        }
        updateRefreshRate()
    }

    private func updateRefreshRate() {
        let targetFPS = (pointerInside || dropActive || influence > 0.02) ? screenMaxFPS : 45
        if preferredFramesPerSecond != targetFPS {
            preferredFramesPerSecond = targetFPS
        }
    }

    @objc private func screenChanged() {
        screenMaxFPS = min(120, window?.screen?.maximumFramesPerSecond ?? 60)
        updateRefreshRate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        if let window {
            for event in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didResignKeyNotification, NSWindow.didBecomeKeyNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: event, object: window)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSWindow.didChangeScreenNotification, object: window)
            screenMaxFPS = min(120, window.screen?.maximumFramesPerSecond ?? 60)
        }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor); self.clickMonitor = nil }
        if window != nil {
            // The view ignores hits so the empty-state button keeps its clicks; watch them instead.
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                if let self, event.window === self.window,
                   self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.pulse()
                    self.wakeForInteraction()
                }
                return event
            }
        }
        visibilityChanged()
    }

    /// Sends one strong ring out from the pointer.
    private func pulse() {
        lastPulse = CACurrentMediaTime()
    }

    func stop() {
        stopped = true
        isPaused = true
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor); self.clickMonitor = nil }
    }

    @objc private func visibilityChanged() {
        guard !stopped, isVisible else {
            isPaused = true
            return
        }
        guard Self.cachedField != nil else {
            isPaused = true
            Self.ensureField { [weak self] in self?.visibilityChanged() }
            return
        }
        guard isActive else {
            // Clear the previous frame once, then sleep at 0% GPU while another window is active.
            calm = 0
            influence = 0
            velocity = .zero
            isPaused = true
            draw()
            return
        }
        lastFrame = CACurrentMediaTime()
        lastInteraction = lastFrame
        isPaused = false
        updateRefreshRate()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !stopped, let field = Self.cachedField, bounds.width > 0,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let command = field.queue.makeCommandBuffer() else { return }

        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, max(1.0 / 240.0, now - lastFrame)))
        lastFrame = now

        var inside = false
        if let window, isActive {
            var target: SIMD2<Float>?
            let mouse = window.mouseLocationOutsideOfEventStream
            if window.contentView?.frame.contains(mouse) == true {
                let point = convert(mouse, from: nil)
                target = SIMD2(Float(point.x - bounds.midX), Float((point.y - bounds.midY) * (isFlipped ? 1 : -1)))
            }
            #if MOTION_PREVIEW
            if Self.demo { target = Self.demoPointer(now) }
            #endif
            if let target {
                inside = true
                let previous = cursor
                let follow = Float(1 - exp(-Double(dt) * 22.0))
                cursor = influence < 0.01 ? target : cursor + (target - cursor) * follow
                let instant = influence < 0.01 ? SIMD2<Float>.zero : (cursor - previous) / max(0.004, dt)
                velocity += (instant - velocity) * Float(1 - exp(-Double(dt) * 14.0))
                if simd_length(instant) > 6 { lastInteraction = now }
            }
        }
        if !inside {
            velocity -= velocity * Float(1 - exp(-Double(dt) * 10.0))
        }
        pointerInside = inside

        let trailBlend = Float(1 - exp(-Double(dt) * 7.5))
        trail = influence < 0.01 ? cursor : trail + (cursor - trail) * trailBlend

        // Ease in over ~0.25 s so entering the window never snaps the field.
        let infBlend = Float(1 - exp(-Double(dt) * (inside ? 9.0 : 5.0)))
        influence += ((inside ? 1.0 : 0.0) - influence) * infBlend

        let dropBlend = Float(1 - exp(-Double(dt) * 12.0))
        dropBoost += ((dropActive ? 1.0 : 0.0) - dropBoost) * dropBlend

        // Idle power discipline: settle and pause after 8 s untouched; wake instantly on mouse or drag.
        let idleSeconds = now - lastInteraction
        let shouldSleep = !inside && !dropActive && idleSeconds > 8.0
        let targetCalm: Float = shouldSleep ? 0.0 : 1.0
        let calmRate = shouldSleep ? 1.8 : 5.5
        calm += (targetCalm - calm) * Float(1 - exp(-Double(dt) * calmRate))

        simTime += dt * (1.0 + 0.35 * dropBoost)
        updateRefreshRate()

        let drawing = calm > 0.004
        var frame = FrameUniforms(
            time: simTime,
            scale: Float(drawableSize.width / bounds.width),
            baseOpacity: dark ? 0.38 : 0.34,
            isDark: dark ? 1 : 0,
            calm: calm,
            dropBoost: dropBoost,
            dt: dt
        )
        if drawing, let compute = command.makeComputeCommandEncoder() {
            #if MOTION_PREVIEW
            if Self.demo, now - lastPulse > 4 { lastPulse = now }
            #endif
            var pointer = PointerUniforms(pos: cursor, trail: trail, vel: velocity, influence: influence,
                                          pulseAge: Float(min(10, now - lastPulse)))
            var count = UInt32(field.count)
            compute.setComputePipelineState(field.step)
            compute.setBuffer(field.points, offset: 0, index: 0)
            compute.setBuffer(field.state, offset: 0, index: 1)
            compute.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
            compute.setBytes(&pointer, length: MemoryLayout<PointerUniforms>.stride, index: 3)
            compute.setBytes(&count, length: MemoryLayout<UInt32>.stride, index: 4)
            let width = field.step.threadExecutionWidth
            compute.dispatchThreads(MTLSize(width: field.count, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
            compute.endEncoding()
        }

        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        if drawing {
            encoder.setRenderPipelineState(field.render)
            encoder.setVertexBuffer(field.points, offset: 0, index: 0)
            encoder.setVertexBuffer(field.state, offset: 0, index: 1)
            encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 2)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: field.count)
        } else if shouldSleep {
            calm = 0
            isPaused = true
        }
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }

    #if MOTION_PREVIEW
    // OTHERFORM_PULSE_DEMO=1 drives a synthetic pointer so the swirl can be
    // reviewed and captured without a hand on the mouse.
    private static let demo = ProcessInfo.processInfo.environment["OTHERFORM_PULSE_DEMO"] == "1"
    private static func demoPointer(_ now: Double) -> SIMD2<Float> {
        // Twelve-second cycle: a figure-eight sweep for 7.5 s, then a still hover
        // where the sweep ended, so both stirring and the resting orbit show.
        let cycle = Float(now.truncatingRemainder(dividingBy: 12))
        let t = min(cycle, 7.5)
        return SIMD2(150 * sin(t * 0.9), 70 * sin(t * 1.8))
    }
    #endif
}

// MARK: - 60/120 Hz Metal Format Flow (Complete Under-Button SDF Fill + 640-Grain Stream)

struct FormatFlightRequest: Equatable {
    let token: Int
    let sourceRect: CGRect?
    let targetRect: CGRect
    let duration: Double
    let isIntro: Bool
}

enum FormatFlowMetrics {
    static let padding: CGFloat = 18
    #if MOTION_PREVIEW
    static let slowMotion: Double = Double(ProcessInfo.processInfo.environment["OTHERFORM_SLOWMO"] ?? "") ?? 1.0
    #else
    static let slowMotion: Double = 1.0
    #endif

    static func duration(from source: CGRect?, to target: CGRect) -> Double {
        guard let source else { return 0.28 * slowMotion }
        let dist = hypot(target.midX - source.midX, target.midY - source.midY)
        return min(0.35, max(0.25, 0.235 + Double(dist) / 1500.0)) * slowMotion
    }
}

struct FormatFlowMetalView: NSViewRepresentable {
    let request: FormatFlightRequest?
    let animated: Bool
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> FormatFlowSurface {
        FormatFlowSurface(frame: .zero, device: MTLCreateSystemDefaultDevice())
    }

    func updateNSView(_ view: FormatFlowSurface, context: Context) {
        view.dark = scheme == .dark
        guard animated, let request else {
            view.clearAndPause()
            return
        }
        view.triggerIfNeeded(request)
    }

    static func dismantleNSView(_ view: FormatFlowSurface, coordinator: ()) {
        view.stop()
    }
}

final class FormatFlowSurface: MTKView, MTKViewDelegate {
    var dark = false
    private var stopped = false
    private var lastToken = -1

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private struct FillUniforms {
        var viewSize: SIMD2<Float>
        var center: SIMD2<Float>
        var halfSize: SIMD2<Float>
        var flowDir: SIMD2<Float>
        var progress: Float
        var alpha: Float
        var isSource: Float
        var scale: Float
        var color: SIMD4<Float>
    }

    private struct GrainSeed {
        var origin: SIMD2<Float>
        var target: SIMD2<Float>
        var delay: Float
        var scatter: Float
        var size: Float
        var bright: Float
    }

    private struct GrainUniforms {
        var viewSize: SIMD2<Float>
        var phase: Float
        var scale: Float
        var color: SIMD4<Float>
    }

    private struct ActiveFlight {
        let start: CFTimeInterval
        let duration: Double
        let sourceRect: CGRect?
        let targetRect: CGRect
        let flowDir: SIMD2<Float>
        let seeds: [GrainSeed]
        let buffer: MTLBuffer
    }

    private struct Pipelines {
        let queue: MTLCommandQueue
        let fill: MTLRenderPipelineState
        let grain: MTLRenderPipelineState
    }

    private static let grainCount = 640

    // Low-discrepancy unit coordinates inside a capsule (no grid lines, uniform organic coverage).
    private static let unitSamples: [(u: Float, v: Float, scatter: Float, size: Float, bright: Float)] = {
        func halton(_ index: Int, base: Int) -> Float {
            var f: Float = 1
            var r: Float = 0
            var i = index
            while i > 0 {
                f /= Float(base)
                r += f * Float(i % base)
                i /= base
            }
            return r
        }
        return (0..<grainCount).map { i in
            let idx = i + 1
            let u = halton(idx, base: 2)
            let v = halton(idx, base: 3)
            let h1 = halton(idx, base: 5)
            let h2 = halton(idx, base: 7)
            let h3 = halton(idx, base: 11)
            return (u, v, h1 * 2 - 1, 1.35 + h2 * 1.25, h3)
        }
    }()

    private static var cachedPipelines: Pipelines?
    private static var pipelinesLoadStarted = false
    private static var pipelinesWaiters: [() -> Void] = []

    private static func ensurePipelines(onReady: (() -> Void)? = nil) {
        if cachedPipelines != nil { return }
        if let onReady { pipelinesWaiters.append(onReady) }
        guard !pipelinesLoadStarted else { return }
        pipelinesLoadStarted = true
        DispatchQueue.global(qos: .userInitiated).async {
            let built = buildPipelines()
            DispatchQueue.main.async {
                cachedPipelines = built
                let waiters = pipelinesWaiters
                pipelinesWaiters.removeAll()
                for waiter in waiters { waiter() }
            }
        }
    }

    private static func buildPipelines() -> Pipelines? {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue() else { return nil }
        let library: MTLLibrary? = {
            if let url = Bundle.main.url(forResource: "default", withExtension: "metallib"),
               let compiled = try? gpu.makeLibrary(URL: url) {
                return compiled
            }
            guard let url = Bundle.main.url(forResource: "Ripple", withExtension: "metal"),
                  let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return try? gpu.makeLibrary(source: source, options: nil)
        }()
        guard let library,
              let fillV = library.makeFunction(name: "formatFillVertex"),
              let fillF = library.makeFunction(name: "formatFillFragment"),
              let grainV = library.makeFunction(name: "formatGrainVertex"),
              let grainF = library.makeFunction(name: "formatGrainFragment") else { return nil }

        func makePipeline(_ v: MTLFunction, _ f: MTLFunction) -> MTLRenderPipelineState? {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = v
            desc.fragmentFunction = f
            let att = desc.colorAttachments[0]!
            att.pixelFormat = .bgra8Unorm
            att.isBlendingEnabled = true
            att.sourceRGBBlendFactor = .one
            att.destinationRGBBlendFactor = .oneMinusSourceAlpha
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? gpu.makeRenderPipelineState(descriptor: desc)
        }

        guard let fill = makePipeline(fillV, fillF),
              let grain = makePipeline(grainV, grainF) else { return nil }
        return Pipelines(queue: queue, fill: fill, grain: grain)
    }

    private var flight: ActiveFlight?
    private var pendingRequest: FormatFlightRequest?

    override init(frame: CGRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        isPaused = true
        enableSetNeedsDisplay = false
        layer?.isOpaque = false
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        preferredFramesPerSecond = 120
        delegate = self
        Self.ensurePipelines()
    }

    required init(coder: NSCoder) { fatalError("Programmatic view") }

    func stop() {
        stopped = true
        flight = nil
        pendingRequest = nil
        isPaused = true
    }

    func clearAndPause() {
        pendingRequest = nil
        guard flight != nil || !isPaused else { return }
        flight = nil
        if bounds.width > 0 && bounds.height > 0 { draw() }
        isPaused = true
    }

    private static func pointInsideCapsule(_ rect: CGRect, u: Float, v: Float) -> SIMD2<Float> {
        let pad = FormatFlowMetrics.padding
        let r = min(rect.width, rect.height) * 0.5
        let cx = Float(rect.midX + pad)
        let cy = Float(rect.midY + pad)
        let hx = Float(max(1, rect.width * 0.5 - 1.5))
        let hy = Float(max(1, rect.height * 0.5 - 1.5))
        let rr = Float(max(1, r - 1.5))
        let flat = max(0, hx - rr)
        // Map (u, v) cleanly inside the capsule silhouette (no hollow rim, no corner spill).
        let x = (u * 2 - 1) * hx
        var y = (v * 2 - 1) * hy
        let ax = abs(x)
        if ax > flat {
            let capX = ax - flat
            let maxY = sqrt(max(0, rr * rr - capX * capX))
            y = (v * 2 - 1) * maxY
        }
        return SIMD2(cx + x, cy + y)
    }

    private static func sampleLivePosition(_ seed: GrainSeed, phase: Float) -> SIMD2<Float> {
        let localT = min(1, max(0, (phase - seed.delay) / max(0.08, 1 - seed.delay)))
        let eased = 1 - pow(1 - localT, 2.7)
        let delta = seed.target - seed.origin
        let dist = max(1, simd_length(delta))
        let dir = delta / dist
        let perp = SIMD2(-dir.y, dir.x)
        let arc = sin(Float.pi * eased)
        let spread = arc * seed.scatter * min(11, dist * 0.075) * (1 - eased * 0.35)
        return seed.origin + delta * eased + perp * spread
    }

    func triggerIfNeeded(_ request: FormatFlightRequest) {
        guard !stopped, request.token != lastToken else { return }
        guard let device = Self.cachedPipelines?.queue.device else {
            pendingRequest = request
            Self.ensurePipelines { [weak self] in
                guard let self, let pending = self.pendingRequest else { return }
                self.pendingRequest = nil
                self.triggerIfNeeded(pending)
            }
            return
        }
        pendingRequest = nil
        lastToken = request.token

        let now = CACurrentMediaTime()
        let pad = FormatFlowMetrics.padding
        let targetCenter = SIMD2<Float>(Float(request.targetRect.midX + pad), Float(request.targetRect.midY + pad))
        let flowDir: SIMD2<Float> = {
            if let src = request.sourceRect {
                let d = SIMD2<Float>(Float(request.targetRect.midX - src.midX), Float(request.targetRect.midY - src.midY))
                let len = simd_length(d)
                if len > 0.5 { return d / len }
            }
            return SIMD2<Float>(1, 0)
        }()

        // Mid-flight retargeting: if a flight is already running, snapshot every grain's exact live position.
        let livePositions: [SIMD2<Float>]? = flight.map { active in
            let phase = Float(min(1, max(0, (now - active.start) / max(0.01, active.duration))))
            return active.seeds.map { Self.sampleLivePosition($0, phase: phase) }
        }

        var seeds = [GrainSeed]()
        seeds.reserveCapacity(Self.grainCount)

        for i in 0..<Self.grainCount {
            let s = Self.unitSamples[i]
            let targetPt = Self.pointInsideCapsule(request.targetRect, u: s.u, v: s.v)
            let originPt: SIMD2<Float>
            if let live = livePositions {
                originPt = live[i]
            } else if let src = request.sourceRect {
                originPt = Self.pointInsideCapsule(src, u: s.u, v: s.v)
            } else {
                // Intro gather: pull grains in smoothly from just outside the target capsule.
                let out = targetPt - targetCenter
                let len = max(1, simd_length(out))
                let reach: Float = 14 + s.bright * 24
                originPt = targetPt + (out / len) * reach
            }

            // Directional front-to-back wave: leading grains launch at t=0, trailing grains follow within 22%.
            let rel = originPt - targetCenter
            let distAlong = -simd_dot(rel, flowDir)
            let normFront: Float
            if let src = request.sourceRect {
                let span = max(16, Float(max(src.width, src.height)))
                let srcCenter = SIMD2<Float>(Float(src.midX + pad), Float(src.midY + pad))
                let proj = simd_dot(originPt - srcCenter, flowDir) / span
                normFront = min(1, max(0, 0.5 - proj * 0.5))
            } else {
                normFront = min(1, max(0, distAlong / 60))
            }
            let delay = normFront * 0.16 + s.bright * 0.08
            seeds.append(GrainSeed(origin: originPt, target: targetPt, delay: delay, scatter: s.scatter, size: s.size, bright: s.bright))
        }

        // Submitted command buffers retain their own flight's immutable data.
        let buffer = seeds.withUnsafeBytes { bytes in
            bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
        }
        guard let buffer else { clearAndPause(); return }

        flight = ActiveFlight(
            start: now,
            duration: max(0.05, request.duration),
            sourceRect: request.sourceRect,
            targetRect: request.targetRect,
            flowDir: flowDir,
            seeds: seeds, buffer: buffer
        )
        preferredFramesPerSecond = min(120, window?.screen?.maximumFramesPerSecond ?? 60)
        isPaused = false
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !stopped, let pipelines = Self.cachedPipelines,
              bounds.width > 0, bounds.height > 0,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let command = pipelines.queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }

        guard let active = flight else {
            encoder.endEncoding()
            command.present(drawable)
            command.commit()
            isPaused = true
            return
        }

        let now = CACurrentMediaTime()
        let elapsed = now - active.start
        let handoffTail = 0.13 * FormatFlowMetrics.slowMotion
        let total = active.duration + handoffTail

        if elapsed >= total {
            flight = nil
            encoder.endEncoding()
            command.present(drawable)
            command.commit()
            isPaused = true
            return
        }

        let phase = Float(min(1, max(0, elapsed / active.duration)))
        let viewSize = SIMD2<Float>(Float(bounds.width), Float(bounds.height))
        let scale = Float(drawableSize.width / max(1, bounds.width))
        let pad = FormatFlowMetrics.padding
        // Matched to QueueGeometry.selection (0.015, 0.36, 0.84) through Liquid Glass.
        let fillColor = dark
            ? SIMD4<Float>(0.015, 0.34, 0.80, 1.0)
            : SIMD4<Float>(0.015, 0.37, 0.85, 1.0)
        let grainColor = dark
            ? SIMD4<Float>(0.10, 0.52, 1.0, 0.96)
            : SIMD4<Float>(0.04, 0.45, 0.96, 0.95)

        // 1. Departing source capsule peel-away (0 -> 38% of flight).
        if let src = active.sourceRect, phase < 0.42 {
            let srcProgress = min(1, phase / 0.38)
            var u = FillUniforms(
                viewSize: viewSize,
                center: SIMD2<Float>(Float(src.midX + pad), Float(src.midY + pad)),
                halfSize: SIMD2<Float>(Float(src.width * 0.5), Float(src.height * 0.5)),
                flowDir: active.flowDir,
                progress: srcProgress,
                alpha: 1.0 - srcProgress * 0.25,
                isSource: 1.0,
                scale: scale,
                color: fillColor
            )
            encoder.setRenderPipelineState(pipelines.fill)
            encoder.setVertexBytes(&u, length: MemoryLayout<FillUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<FillUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }

        // 2. Arriving destination capsule smooth fluid fill (sweeps to 100% solid underneath the button,
        // then cross-fades cleanly out during handoffTail as native Liquid Glass .tint takes over).
        if phase > 0.16 {
            let fillProgress = min(1, (phase - 0.16) / 0.68)
            let tailFade: Float = elapsed > active.duration
                ? max(0, 1 - Float((elapsed - active.duration) / max(0.01, handoffTail)))
                : 1.0
            var u = FillUniforms(
                viewSize: viewSize,
                center: SIMD2<Float>(Float(active.targetRect.midX + pad), Float(active.targetRect.midY + pad)),
                halfSize: SIMD2<Float>(Float(active.targetRect.width * 0.5), Float(active.targetRect.height * 0.5)),
                flowDir: active.flowDir,
                progress: fillProgress,
                alpha: tailFade,
                isSource: 0.0,
                scale: scale,
                color: fillColor
            )
            encoder.setRenderPipelineState(pipelines.fill)
            encoder.setVertexBytes(&u, length: MemoryLayout<FillUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<FillUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }

        // 3. 640 silky 60/120 Hz GPU particles streaming from source to destination.
        if phase < 1.0 {
            var gu = GrainUniforms(viewSize: viewSize, phase: phase, scale: scale, color: grainColor)
            encoder.setRenderPipelineState(pipelines.grain)
            encoder.setVertexBuffer(active.buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&gu, length: MemoryLayout<GrainUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: Self.grainCount)
        }

        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}
