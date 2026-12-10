import CoreMotion
import SwiftUI

/// A quiet star field bent by the mark's gravity, as a lens bends light. Each star is a point source behind a point
/// mass, so it shows twice: its main image pushed out from the hole and stretched along the Einstein ring, and a faint
/// second image just inside the ring on the far side. The field drifts slowly and leans a little with the phone.
/// Still under Reduce Motion and whenever it isn't on screen or the app isn't in front.
///
/// Drawn on the CPU in a `Canvas`: the physics is per star rather than per pixel, about 300 small ellipses a frame at
/// 30 frames a second.
struct LensedStarField: View {
    /// The black hole's centre in this view's coordinates, and its horizon radius in points.
    var centre: CGPoint
    var horizon: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var onScreen = false
    @State private var tilt = TiltReader()

    private var running: Bool { onScreen && scenePhase == .active && !reduceMotion }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !running)) { timeline in
            let time = running ? timeline.date.timeIntervalSinceReferenceDate : 0
            let lean = running ? tilt.read() : .zero
            Canvas { context, size in
                Self.draw(&context, size: size, centre: centre, horizon: horizon, time: time, lean: lean)
            }
        }
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .onChange(of: running, initial: true) { _, running in
            if running { tilt.start() } else { tilt.stop() }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private struct Star {
        var x: Double, y: Double
        var brightness: Double
        var size: Double
        /// 0 far … 1 near: nearer stars drift and lean more.
        var depth: Double
        var cool: Bool
    }

    private static let stars: [Star] = {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        return (0..<150).map { _ in
            let depth = next()
            return Star(x: next(), y: next(), brightness: 0.25 + 0.75 * pow(next(), 2.2), size: 0.5 + depth * 1.1,
                        depth: depth, cool: next() < 0.22)
        }
    }()

    private static func draw(_ context: inout GraphicsContext, size: CGSize, centre: CGPoint, horizon: CGFloat,
                             time: Double, lean: CGVector) {
        let einstein = max(horizon * 2.4, 1)
        // A faint Einstein ring: where all that light piles up.
        let ring = Path(ellipseIn: CGRect(x: centre.x - einstein, y: centre.y - einstein, width: 2 * einstein, height: 2 * einstein))
        context.stroke(ring, with: .color(Theme.coolLight.opacity(0.05)), lineWidth: 1)
        let span = CGSize(width: size.width + 60, height: size.height + 60)
        for star in stars {
            let drift = time * (1.5 + 4 * star.depth)
            var x = (star.x * span.width + drift).truncatingRemainder(dividingBy: span.width) - 30
            var y = star.y * span.height - 30
            x += lean.dx * 10 * star.depth
            y += lean.dy * 6 * star.depth
            let dx = x - centre.x, dy = y - centre.y
            let beta = max(hypot(dx, dy), 0.5)
            let ux = dx / beta, uy = dy / beta
            let u = beta / einstein
            let root = (beta * beta + 4 * einstein * einstein).squareRoot()
            let base = (u * u + 2) / (2 * u * (u * u + 4).squareRoot())
            let color = star.cool ? Theme.coolLight : Theme.warmWhite
            // The main image, outside the ring, and the second one, inside it on the far side.
            for (theta, magnification) in [((beta + root) / 2, base + 0.5), ((beta - root) / 2, base - 0.5)] {
                let distance = abs(theta)
                guard distance > horizon * 1.08 else { continue }
                let alpha = star.brightness * min(magnification, 2.2) * (theta < 0 ? 0.8 : 1)
                guard alpha > 0.03 else { continue }
                // Stretched along the ring by θ/β, squeezed across it so the area keeps the magnification.
                let along = min(distance / beta, 7)
                let across = max(min(magnification / along, 1.4), 0.35)
                let width = star.size * along, height = star.size * across
                let px = centre.x + ux * theta, py = centre.y + uy * theta
                var dot = context
                dot.translateBy(x: px, y: py)
                dot.rotate(by: .radians(atan2(uy, ux) + .pi / 2))
                dot.fill(Path(ellipseIn: CGRect(x: -width, y: -height, width: 2 * width, height: 2 * height)),
                         with: .color(color.opacity(min(alpha, 1))))
            }
        }
    }
}

/// The phone's lean, read when drawn (not pushed), smoothed a little. Only while the field moves.
@MainActor
private final class TiltReader {
    private let manager = CMMotionManager()
    private var smoothed = CGVector.zero

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates()
    }

    func stop() {
        if manager.isDeviceMotionActive { manager.stopDeviceMotionUpdates() }
    }

    func read() -> CGVector {
        guard let gravity = manager.deviceMotion?.gravity else { return smoothed }
        smoothed.dx += (gravity.x - smoothed.dx) * 0.15
        smoothed.dy += (gravity.y + 0.6 - smoothed.dy) * 0.15
        return smoothed
    }
}
