import Foundation

/// One Mac's control connection as a state machine: where it stands, and what to do next. It holds no connection
/// itself, so it can be checked without a network; `MacConnection` feeds it events and carries out its effects.
nonisolated struct MacLink: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// Not wanted: the app is in the background.
        case idle
        case connecting
        case online(host: String)
        /// The last try failed; another follows after a back-off while the app is in front.
        case offline(reason: String)
    }

    enum Event: Equatable, Sendable {
        /// The app came to the front (or the person asked to try again).
        case start
        /// The app went to the background, or the Mac was removed.
        case stop
        case connected(host: String)
        case failed(reason: String)
        /// An open connection closed.
        case dropped
        /// The back-off ran out.
        case retryDue
    }

    enum Effect: Equatable, Sendable {
        case none
        case connect
        case disconnect
        case retry(after: Duration)
    }

    private(set) var phase: Phase
    private(set) var wanted: Bool
    /// Failed tries in a row, for the back-off.
    private(set) var failures = 0

    init(phase: Phase = .idle) {
        self.phase = phase
        wanted = phase != .idle
    }

    var isOnline: Bool {
        if case .online = phase { true } else { false }
    }

    /// 1, 2, 4, 8, 16, then 30 seconds.
    static func backoff(failures: Int) -> Duration {
        .seconds(min(30, 1 << min(max(failures - 1, 0), 5)))
    }

    mutating func handle(_ event: Event) -> Effect {
        switch event {
        case .start:
            wanted = true
            switch phase {
            case .idle, .offline:
                phase = .connecting
                return .connect
            case .connecting, .online:
                return .none
            }
        case .stop:
            wanted = false
            failures = 0
            defer { phase = .idle }
            return phase == .idle ? .none : .disconnect
        case .connected(let host):
            guard wanted else { return .disconnect }
            phase = .online(host: host)
            failures = 0
            return .none
        case .failed(let reason):
            guard wanted, phase == .connecting else { return .none }
            failures += 1
            phase = .offline(reason: reason)
            return .retry(after: Self.backoff(failures: failures))
        case .dropped:
            guard wanted, isOnline else { return .none }
            phase = .connecting
            return .connect
        case .retryDue:
            guard wanted, case .offline = phase else { return .none }
            phase = .connecting
            return .connect
        }
    }
}
