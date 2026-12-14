import SwiftUI

struct ClearPoofBurst: Equatable, Identifiable {
    let id: UUID
    let origins: [CGPoint]

    init(id: UUID = UUID(), origins: [CGPoint]) {
        self.id = id
        self.origins = origins
    }
}

private func smoothRamp(_ value: Double) -> Double {
    let t = min(1, max(0, value))
    return t * t * (3 - 2 * t)
}

extension View {
    /// Applies progressive jiggle while holding Escape to clear the queue.
    func clearHoldJiggle(progress: Double, seed: Int, reduceMotion: Bool) -> some View {
        modifier(ClearHold(progress: progress, seed: seed, reduceMotion: reduceMotion))
    }
}

private struct ClearHold: ViewModifier, Animatable {
    var progress: Double
    let seed: Int
    let reduceMotion: Bool

    // Interpolate the envelope on release while the oscillator keeps its phase.
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    @ViewBuilder func body(content: Content) -> some View {
        let p = min(1, max(0, progress))
        if reduceMotion {
            content.opacity(1 - 0.30 * p)
        } else {
            TimelineView(.animation(paused: p <= 0.001)) { frame in
                let phase = Double(seed & 0xffff) * 2.399963
                let time = frame.date.timeIntervalSinceReferenceDate
                let anticipation = smoothRamp((p - 0.001) / 0.34)
                let tension = smoothRamp((p - 0.38) / 0.62)
                let angle = time * 39 + phase
                let shake = time * 73 + phase * 1.7
                let rotation = 1.2 * anticipation * sin(angle) + 3.6 * tension * sin(shake)
                let travel = 0.35 * anticipation + 1.65 * tension
                content
                    .scaleEffect(1 - 0.07 * tension)
                    .rotationEffect(.degrees(rotation))
                    .offset(x: travel * cos(shake), y: travel * 0.68 * sin(angle + phase))
            }
        }
    }
}

struct ClearPoofOverlay: View {
    let burst: ClearPoofBurst?
    let scheme: ColorScheme
    let reduceMotion: Bool
    var onFinished: (() -> Void)? = nil

    var body: some View {
        if let burst {
            PoofFlight(origins: burst.origins, scheme: scheme,
                       reduceMotion: reduceMotion, onFinished: onFinished)
                .id(burst.id)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct PoofFlight: View {
    let origins: [CGPoint]
    let scheme: ColorScheme
    let reduceMotion: Bool
    let onFinished: (() -> Void)?

    @SwiftUI.State private var grains: [Grain] = []
    @SwiftUI.State private var start: TimeInterval = 0
    @SwiftUI.State private var finished = false
    private let duration = 0.60

    private struct Grain {
        let origin: CGPoint
        let reach: CGVector
        let radius: Double
    }

    private func makeGrains() -> [Grain] {
        guard !origins.isEmpty else { return [] }
        let groups = min(384, origins.count)
        let count = min(24, 384 / groups)
        var result: [Grain] = []
        result.reserveCapacity(groups * count)
        for i in 0..<groups {
            let origin = origins[i * origins.count / groups]
            let phase = Double.random(in: 0..<(2 * .pi))
            for j in 0..<count {
                let slot = Double(j) + Double.random(in: -0.38...0.38)
                let angle = phase + 2 * .pi * slot / Double(count)
                let distance = Double.random(in: 15...57)
                let reach = CGVector(dx: cos(angle) * distance, dy: sin(angle) * distance * 0.86)
                result.append(Grain(origin: origin, reach: reach, radius: .random(in: 0.6...1.35)))
            }
        }
        return result
    }

    var body: some View {
        ZStack {
            if !reduceMotion && !grains.isEmpty && !finished {
                TimelineView(.animation(paused: finished)) { _ in
                    let t = min(1, max(0, (ProcessInfo.processInfo.systemUptime - start) / duration))
                    Canvas { context, _ in
                        let travel = 1 - exp(-4.3 * t)
                        let fade = 1 - smoothRamp((t - 0.12) / 0.88)
                        let dark = scheme == .dark
                        let ink = dark ? Color(red: 1, green: 0.84, blue: 0.64)
                                       : Color(red: 0.92, green: 0.28, blue: 0.045)
                        // Batch the stipple and its faint halo into two fills per frame.
                        var dots = Path()
                        var halo = Path()
                        for grain in grains {
                            let x = grain.origin.x + grain.reach.dx * travel
                            let y = grain.origin.y + grain.reach.dy * travel - 12 * t
                            let r = grain.radius * (1 - 0.42 * t)
                            let rect = CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
                            dots.addEllipse(in: rect)
                            halo.addEllipse(in: rect.insetBy(dx: -r, dy: -r))
                        }
                        context.opacity = fade * (dark ? 0.38 : 0.34)
                        context.fill(halo, with: .color(ink.opacity(0.15)))
                        context.fill(dots, with: .color(ink))
                    }
                }
            }
        }
        .task(id: reduceMotion) { @MainActor in
            guard !finished, !Task.isCancelled else { return }
            if !reduceMotion && !origins.isEmpty {
                grains = makeGrains()
                start = ProcessInfo.processInfo.systemUptime
                try? await Task.sleep(for: .seconds(duration))
            }
            guard !Task.isCancelled, !finished else { return }
            finished = true
            onFinished?()
        }
    }
}
