import Foundation
import Synchronization

/// Whether the picture on screen is the Mac's as it is now. The screen connection carries a frame or a one-byte "still
/// here" (`StreamKeepalive`) at least every 20 ms while it works, so a few seconds of neither means the picture shown is
/// a dead one, however live it looks. The Mac also says when it has nothing to capture (`ScreenStreamInfo.paused`).
nonisolated enum PictureLiveness: Equatable, Sendable {
    case live
    /// Nothing came for `stallAfter`: the picture is frozen, and the phone asks for it again.
    case stalled
    /// The Mac said it isn't capturing, and why (`ScreenStreamInfo.pausedNoDisplay`, or a reason this version doesn't
    /// know); it sends the picture again by itself.
    case paused(String)

    static let stallAfter: TimeInterval = 3
    /// `ScreenStreamInfo.paused` when someone at the Mac stopped the capture: it comes back only when this phone asks.
    static let stoppedAtMac = "stopped"

    /// Only the person can bring the picture back (`stoppedAtMac`); the phone never asks again by itself.
    var waitsForPerson: Bool { self == .paused(Self.stoppedAtMac) }

    /// The Mac refused a request because someone stopped the capture there (`WireError.stopped`): the same as being told
    /// `stoppedAtMac`.
    static func isStopRefusal(_ error: Error) -> Bool { (error as? WireError)?.code == WireError.stopped.code }

    /// Times are the phone's uptime in seconds. Only a stream the phone expects, with the app in front, can stall; what
    /// the Mac says wins over what arrives.
    static func decide(lastFrame: TimeInterval?, lastKeepalive: TimeInterval?, now: TimeInterval, foreground: Bool,
                       expecting: Bool, paused: String?) -> PictureLiveness {
        guard foreground, expecting else { return .live }
        if let paused { return .paused(paused) }
        guard let last = [lastFrame, lastKeepalive].compactMap({ $0 }).max(), now - last < stallAfter else {
            return .stalled
        }
        return .live
    }

    /// How long to wait before the `attempt`th try to get a stalled picture back: 1, 2, 4, 8, then 15 seconds.
    static func retryDelay(attempt: Int) -> TimeInterval {
        min(15, pow(2, Double(max(attempt, 1) - 1)))
    }

    /// The line over a picture that isn't live; nil while it is.
    var notice: String? {
        switch self {
        case .live: nil
        case .stalled: "Picture paused · reconnecting"
        case .paused(ScreenStreamInfo.pausedNoDisplay): "The Mac's display is off"
        case .paused(Self.stoppedAtMac): "Screen sharing was stopped on the Mac"
        case .paused: "The Mac paused the picture"
        }
    }
}

/// When the screen connection last brought a frame, and last brought anything else, by the phone's uptime; written by
/// the receiving loop, read by `ScreenClient` twice a second. It outlives each connection, so a reconnect that brings
/// nothing still counts as nothing.
nonisolated final class ScreenHeard: Sendable {
    private let times = Mutex<(frame: TimeInterval?, keepalive: TimeInterval?)>((nil, nil))

    var last: (frame: TimeInterval?, keepalive: TimeInterval?) { times.withLock { $0 } }

    func frame() {
        let now = ProcessInfo.processInfo.systemUptime
        times.withLock { $0.frame = now }
    }

    func keepalive() {
        let now = ProcessInfo.processInfo.systemUptime
        times.withLock { $0.keepalive = now }
    }

    /// A stream starts: it has until `PictureLiveness.stallAfter` from now to bring something.
    func reset() {
        let now = ProcessInfo.processInfo.systemUptime
        times.withLock { $0 = (nil, now) }
    }
}
