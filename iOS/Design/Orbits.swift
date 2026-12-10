import SwiftUI

/// A Mac's glyph with its state as an orbit: connecting is a point of light circling it, online a steady ring, offline
/// none (and a dimmed glyph). The card's text says the same in words.
struct OrbitGlyph: View {
    enum State {
        case connecting, online, offline
    }

    var symbol: String
    var state: State
    var size: CGFloat = 52
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.06))
            switch state {
            case .online:
                Circle()
                    .strokeBorder(Theme.amber.opacity(0.9), lineWidth: 1.5)
                    .shadow(color: Theme.amber.opacity(0.45), radius: 4)
            case .connecting:
                Circle()
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                TimelineView(.animation(paused: reduceMotion)) { timeline in
                    let turn = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                    Circle()
                        .fill(Theme.warmWhite)
                        .frame(width: 5, height: 5)
                        .shadow(color: Theme.amber, radius: 3)
                        .offset(y: -(size / 2 - 0.5))
                        .rotationEffect(.degrees(turn * 360))
                }
            case .offline:
                EmptyView()
            }
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .regular))
                .foregroundStyle(state == .offline ? Color.secondary : Theme.warmWhite)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static func symbol(for record: MacRecord) -> String {
        let model = (record.model ?? record.name).lowercased()
        if record.isLaptop { return "laptopcomputer" }
        if model.contains("mini") { return "macmini" }
        if model.contains("studio") { return "macstudio" }
        if model.contains("pro") { return "macpro.gen3" }
        return "desktopcomputer"
    }
}

/// The app's 7-day signing window as an orbit that completes as the days run out: a faint track, the part already
/// used, and a point of light where it stands now. Amber, and orange in the last day.
struct SigningOrbit: View {
    var expiry: Date?
    var size: CGFloat = 22

    /// How much of the 7 days is used, 0…1.
    static func used(expiry: Date?, now: Date = .now) -> Double {
        guard let expiry else { return 0 }
        return min(max(1 - expiry.timeIntervalSince(now) / (7 * 86_400), 0), 1)
    }

    var body: some View {
        let used = Self.used(expiry: expiry)
        let lastDay = expiry.map { $0.timeIntervalSinceNow < 86_400 } ?? false
        let color = lastDay ? Color.orange : Theme.amber
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: 1.5)
            Circle()
                .trim(from: 0, to: used)
                .stroke(color.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .fill(color)
                .frame(width: 4, height: 4)
                .offset(y: -size / 2)
                .rotationEffect(.degrees(used * 360))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Space curved by a mass: a faint grid whose lines dip toward one point, behind empty states and Add a Mac. Still.
struct CurvedGrid: View {
    /// Where the well is, as a fraction of the view.
    var well = UnitPoint(x: 0.5, y: 0.38)

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width * well.x, y: size.height * well.y)
            let reach = min(size.width, size.height) * 0.42
            let spacing: CGFloat = 30
            func bend(_ point: CGPoint) -> CGPoint {
                let dx = centre.x - point.x, dy = centre.y - point.y
                let pull = 0.55 * exp(-(dx * dx + dy * dy) / (reach * reach))
                return CGPoint(x: point.x + dx * pull, y: point.y + dy * pull)
            }
            var path = Path()
            var x: CGFloat = centre.x.truncatingRemainder(dividingBy: spacing)
            while x <= size.width {
                path.move(to: bend(CGPoint(x: x, y: 0)))
                for y in stride(from: CGFloat(8), through: size.height, by: 8) { path.addLine(to: bend(CGPoint(x: x, y: y))) }
                x += spacing
            }
            var y: CGFloat = centre.y.truncatingRemainder(dividingBy: spacing)
            while y <= size.height {
                path.move(to: bend(CGPoint(x: 0, y: y)))
                for x in stride(from: CGFloat(8), through: size.width, by: 8) { path.addLine(to: bend(CGPoint(x: x, y: y))) }
                y += spacing
            }
            // Fainter toward the edges, a little brighter where it falls in.
            context.stroke(path, with: .radialGradient(Gradient(colors: [Theme.coolLight.opacity(0.16), Color.white.opacity(0.04)]),
                                                       center: centre, startRadius: 0, endRadius: reach * 1.6),
                           lineWidth: 0.6)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
