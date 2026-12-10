import SwiftUI

/// The Blackhole mark, drawn from the same geometry as `drawMark` in `Tools/IconGen/main.swift` and
/// `docs/logo/blackhole-mark.svg`: a 1000-unit square, y pointing down. A black horizon with its photon ring, the
/// disc's far side lensed over the top (and fainter under it), and one streak of light in front.
struct BlackholeMark: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { [displayScale] context, size in
            let side = min(size.width, size.height)
            let pixels = side * displayScale
            // As the generator does: small renderings get heavier light, so the ring and the streak survive.
            let w = min(2.4, max(1, 260 / pixels))
            context.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            context.scaleBy(x: side / 1000, y: side / 1000)
            Self.draw(in: &context, weight: w)
        }
        .accessibilityHidden(true)
    }

    static let centre = CGPoint(x: 500, y: 515)
    static let horizon: CGFloat = 190
    /// Where the horizon sits in the mark's square, as fractions of its side (for lensing around it).
    static let horizonCentre = UnitPoint(x: 0.5, y: 0.515)
    static let horizonRadius: CGFloat = 0.1975

    private static let ringWidth: CGFloat = 15
    private static let streakCentre = CGPoint(x: 500, y: 545)
    private static let tilt = Angle.degrees(-3.5)
    private static let streakHalfLength: CGFloat = 410
    private static let gradient = Gradient(stops: [
        .init(color: Theme.warmWhite, location: 0), .init(color: Theme.warmWhite, location: 0.3),
        .init(color: Theme.amber, location: 0.78), .init(color: Theme.amberDeep, location: 1),
    ])

    private static var streakTransform: CGAffineTransform {
        CGAffineTransform(translationX: streakCentre.x, y: streakCentre.y).rotated(by: tilt.radians)
    }

    private static func circle(_ c: CGPoint, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }

    private static func fillLight(_ context: inout GraphicsContext, _ path: Path) {
        context.fill(path, with: .linearGradient(gradient, startPoint: CGPoint(x: 80, y: 0), endPoint: CGPoint(x: 920, y: 0)),
                     style: FillStyle(eoFill: true))
    }

    static func draw(in context: inout GraphicsContext, weight w: CGFloat) {
        let c = centre
        let ringRadius = horizon + ringWidth * w / 2
        let above = Path(CGRect(x: -2000, y: -2000, width: 4000, height: 2000)).applying(streakTransform)
        let below = Path(CGRect(x: -2000, y: 0, width: 4000, height: 2000)).applying(streakTransform)

        // The disc's far side, bent over the top of the horizon: thickest at the top.
        var halo = circle(c, 262 + 10 * w / 2)
        halo.addPath(circle(CGPoint(x: c.x, y: c.y + 26 * w), 262 - 10 * w / 2))
        context.drawLayer { layer in
            layer.clip(to: above)
            fillLight(&layer, halo)
        }
        // ...and under it: a third of the weight, dimmer.
        var under = circle(c, 232 + 4 * w / 2)
        under.addPath(circle(CGPoint(x: c.x, y: c.y - 8 * w), 232 - 4 * w / 2))
        context.drawLayer { layer in
            layer.clip(to: below)
            layer.opacity = 0.6
            fillLight(&layer, under)
        }
        // The horizon and its photon ring, with the ring's amber glow.
        context.fill(circle(c, ringRadius), with: .color(.black))
        let ring = circle(c, ringRadius).strokedPath(StrokeStyle(lineWidth: ringWidth * w))
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: Theme.amber.opacity(0.55), radius: 17 * w))
            fillLight(&layer, ring)
        }
        // In front: the near side of the disc, one streak across the horizon, fine at both tips.
        let l = streakHalfLength, k: CGFloat = 0.55, up = 32 * w, down = 40 * w
        var streak = Path()
        streak.move(to: CGPoint(x: -l, y: 0))
        streak.addCurve(to: CGPoint(x: l, y: 0), control1: CGPoint(x: -k * l, y: -up), control2: CGPoint(x: k * l, y: -up))
        streak.addCurve(to: CGPoint(x: -l, y: 0), control1: CGPoint(x: k * l, y: down), control2: CGPoint(x: -k * l, y: down))
        streak.closeSubpath()
        fillLight(&context, streak.applying(streakTransform))
    }
}
