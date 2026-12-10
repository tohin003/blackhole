import Foundation

/// What the Screen tab's readout shows about the live picture. `ScreenClient` keeps it up to date.
struct StreamStats: Equatable {
    var framesPerSecond: Double = 0
    /// Picture data received over the last couple of seconds.
    var megabitsPerSecond: Double = 0
    /// "HEVC 4:4:4", "HEVC", "H.264" or "JPEG"; empty before the first frame.
    var codec: String = ""
    /// Round trip to the Mac in milliseconds, measured by the UDP session while the picture comes over it; nil
    /// otherwise (the Screen tab then shows the control connection's).
    var roundTripMs: Double?
    /// How the picture comes: "Direct", "Relay" or "DERP" (Tailscale's path) over UDP, "UDP" before Tailscale says
    /// which, "TCP" over the WebSocket; empty before the first frame.
    var path: String = ""
    /// Delay from the Mac's screen to this phone's in milliseconds, when known: each frame's capture time against the
    /// Mac's clock as the phone tracks it (`MacClock`), the display's refresh and any lip-sync hold included
    /// (`MediaSync.shownPictureDelay`). Until the Mac's clock is known, capture to decoded over UDP.
    var delayMs: Double?
    /// The frame rate the hub holds the picture to, when the link or the motion keeps it under the most it runs at
    /// (`ScreenStreamInfo`); nil while it runs at full rate.
    var frameRateLimit: Int?
}

/// How the link to the Mac is, for the badge's colour: the worse of the round trip (good under 50 ms, fair to 120 ms,
/// poor above) and the picture's delay when known (good under 100 ms, fair to 200 ms, poor above).
enum LinkLevel: Int, Comparable {
    case good, fair, poor

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// nil when neither is known. A level gets worse as soon as a number crosses its boundary, but better only once
    /// the number is clear of it by a margin (5 ms of round trip, 10 ms of delay), so a reading that sits on a
    /// boundary doesn't flick the colour back and forth each second.
    static func of(roundTripMs: Double?, delayMs: Double?, previous: LinkLevel?) -> LinkLevel? {
        let levels = [
            roundTripMs.map { level($0, fairFrom: 50, poorAbove: 120, margin: 5, previous: previous) },
            delayMs.map { level($0, fairFrom: 100, poorAbove: 200, margin: 10, previous: previous) },
        ].compactMap { $0 }
        return levels.max()
    }

    private static func level(_ ms: Double, fairFrom: Double, poorAbove: Double, margin: Double,
                              previous: LinkLevel?) -> LinkLevel {
        func plain(_ ms: Double) -> LinkLevel { ms < fairFrom ? .good : ms <= poorAbove ? .fair : .poor }
        let now = plain(ms)
        guard let previous, now < previous else { return now }
        return min(previous, plain(ms + margin))
    }
}
