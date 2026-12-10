import SwiftUI

/// The live picture's numbers as one small badge: a disc whose colour says how the link is (`LinkLevel`: green, amber,
/// red; grey before the first frame), with the frame rate on it. A tap opens a glass popover with the round trip, the
/// picture's delay, the frame rate, the data rate, the codec and how the picture comes. It sits at the trailing end of
/// the navigation bar upright and at the top of the leading margin on its side.
struct StreamStatsView: View {
    var stats: StreamStats
    /// The round trip to the Mac in milliseconds, when known.
    var roundTripMs: Double?
    /// The live numbers, read in this view's own task once a second, so they redraw it alone and not the tab around it
    /// (whose rebuilds took taps from an open menu), and the number doesn't flicker; nil: `stats` and `roundTripMs`.
    var live: (() -> (stats: StreamStats, roundTripMs: Double?))? = nil

    @State private var shown: (stats: StreamStats, roundTripMs: Double?)?
    @State private var level: LinkLevel?
    @State private var showingDetails = false
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    private var current: (stats: StreamStats, roundTripMs: Double?) { shown ?? (stats: stats, roundTripMs: roundTripMs) }
    private var hasPicture: Bool { !current.stats.codec.isEmpty }
    private var fps: Int { Int(current.stats.framesPerSecond.rounded()) }

    var body: some View {
        Button { showingDetails = true } label: {
            badge
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingDetails) {
            details
                .presentationCompactAdaptation(.popover)
        }
        .task(id: live == nil) { await follow() }
        .onChange(of: stats) { _, _ in if live == nil { update() } }
        .accessibilityShowsLargeContentViewer {
            Label("\(word) · \(hasPicture ? "\(fps) fps" : "no picture")\(current.roundTripMs.map { " · \(ms($0)) ms" } ?? "")",
                  systemImage: "circle.fill")
        }
        .accessibilityIdentifier("streamStats")
        .accessibilityLabel("Stream statistics")
        .accessibilityValue(spoken)
        .accessibilityHint("Shows the round trip, the picture's delay, the data rate and the codec.")
    }

    // MARK: The badge

    /// 24 points across, a capsule for three digits; the width stays put while the number changes within two digits.
    private var badge: some View {
        let wide = hasPicture && fps >= 100
        return Text(hasPicture ? "\(fps)" : "–")
            .font(.system(size: 11, weight: .bold).monospacedDigit())
            .foregroundStyle(Theme.onAccent)
            .frame(width: wide ? 32 : 24, height: 24)
            .background(Self.color(level), in: .capsule)
            .overlay { ring }
            .dynamicTypeSize(.large)
    }

    /// With Differentiate Without Colour: no ring when good, a thin ring when fair, a thick dashed one when poor.
    @ViewBuilder private var ring: some View {
        if differentiateWithoutColor, let level, level != .good {
            Capsule()
                .inset(by: -3)
                .stroke(Self.color(level), style: level == .poor ? StrokeStyle(lineWidth: 2, dash: [3, 2])
                                                                   : StrokeStyle(lineWidth: 1))
        }
    }

    static func color(_ level: LinkLevel?) -> Color {
        switch level {
        case .good: .green
        case .fair: Theme.amber
        case .poor: .red
        case nil: .gray
        }
    }

    private var word: String {
        guard hasPicture else { return "No picture yet" }
        switch level {
        case .good: return "Good"
        case .fair: return "Fair"
        case .poor: return "Poor"
        case nil: return "Measuring"
        }
    }

    // MARK: The popover

    private var details: some View {
        let stats = current.stats
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                HStack(spacing: 6) {
                    Circle().fill(Self.color(level)).frame(width: 8, height: 8)
                    Text(word).font(.headline)
                }
                .gridCellColumns(2)
            }
            row("Ping", current.roundTripMs.map { "\(ms($0)) ms" })
            row("Picture delay", stats.delayMs.map { "\(ms($0)) ms" })
            row("Frame rate", hasPicture ? "\(fps) fps" + (stats.frameRateLimit.map { ", held to \($0)" } ?? "") : nil)
            row("Data", hasPicture ? "\(rate(stats)) Mbit/s" : nil)
            row("Picture", hasPicture ? [stats.codec, Self.path(stats.path)].filter { !$0.isEmpty }.joined(separator: " · ")
                                      : nil)
        }
        .font(.subheadline.monospacedDigit())
        .padding()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func row(_ name: String, _ value: String?) -> some View {
        if let value {
            GridRow {
                Text(name).foregroundStyle(.secondary)
                Text(value).gridColumnAlignment(.trailing)
            }
        }
    }

    // MARK: Reading

    /// Takes the live numbers once a second (and at once on appearing).
    private func follow() async {
        update()
        guard live != nil else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            update()
        }
    }

    private func update() {
        let now = live?() ?? (stats: stats, roundTripMs: roundTripMs)
        shown = now
        level = now.stats.codec.isEmpty ? nil
            : LinkLevel.of(roundTripMs: now.roundTripMs, delayMs: now.stats.delayMs, previous: level)
    }

    private func ms(_ value: Double) -> Int { Int(value.rounded()) }

    private func rate(_ stats: StreamStats) -> String {
        stats.megabitsPerSecond.formatted(.number.precision(.fractionLength(stats.megabitsPerSecond < 10 ? 1 : 0)))
    }

    /// "Good, ping 18 milliseconds, 60 frames per second", then the rest.
    private var spoken: String {
        let stats = current.stats
        guard hasPicture else { return "No picture yet" }
        return [
            word,
            current.roundTripMs.map { "ping \(ms($0)) milliseconds" },
            "\(fps) frames per second" + (stats.frameRateLimit.map { ", held to \($0) for the connection" } ?? ""),
            stats.delayMs.map { "picture \(ms($0)) milliseconds behind the Mac" },
            "\(rate(stats)) megabits per second",
            "\(stats.codec) \(Self.spoken(path: stats.path))",
        ].compactMap { $0 }.joined(separator: ", ")
    }

    /// How the picture comes, for the popover: straight to the Mac, or through a relay.
    private static func path(_ path: String) -> String {
        switch path {
        case "Direct": "direct"
        case "Relay": "relayed"
        case "DERP": "relayed (DERP)"
        default: path
        }
    }

    /// The path in words, for VoiceOver.
    private static func spoken(path: String) -> String {
        switch path {
        case "Direct": "over UDP, straight to the Mac"
        case "Relay": "over UDP, through a Tailscale peer relay"
        case "DERP": "over UDP, through a Tailscale relay server"
        case "UDP": "over UDP"
        default: "over TCP"
        }
    }
}
