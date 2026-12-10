import Foundation

/// The hub's two tries-again, which run only while there is something to do: listening on the tailnet once Tailscale
/// has the address its interface already shows (for at most ten minutes), and putting the stored lock back up once
/// macOS lets it. Each tries again 2 s after the first failed try, then twice as long each time, at most a minute apart.
enum Retry {
    static func delay(after attempt: Int) -> Duration {
        .seconds(min(2 << min(max(attempt, 0), 5), 60))
    }

    /// When to ask Tailscale again for this Mac's tailnet address: nil (stop) once the hub listens on an address
    /// Tailscale's interface has, when no interface has one, or after `tailnetGiveUp` of asking. At login the interface
    /// has its address before `tailscale status` does; an address in that range that Tailscale never answers with (another
    /// overlay, a carrier's NAT, a CLI without its daemon) must not keep the hub asking for ever.
    static func tailnet(interfaces: [String], listening: [String], attempt: Int) -> Duration? {
        guard !interfaces.isEmpty, !interfaces.contains(where: listening.contains),
              (0...max(attempt, 0)).reduce(Duration.zero, { $0 + delay(after: $1) }) <= tailnetGiveUp else { return nil }
        return delay(after: attempt)
    }

    /// The most the hub waits in all while asking Tailscale again; the next change of the network starts it afresh.
    static let tailnetGiveUp: Duration = .seconds(600)

    /// Puts the stored lock back up (`show`), trying again while it can't (a new build not yet allowed in
    /// Accessibility), until it is up or `wanted` says the lock is no longer stored (a phone took it down). The stored
    /// lock is never cleared here: only a phone or someone unlocking at the Mac clears it. True once it is up.
    @MainActor
    static func lock(wanted: () -> Bool, show: () async throws -> Void, wait: (Duration) async -> Void,
                     log: (String) -> Void = { Log.warn($0) }) async -> Bool {
        var attempt = 0
        while wanted() {
            do {
                try await show()
                return true
            } catch {
                if attempt == 0 {
                    log("privacy screen: couldn't put the lock back yet, trying again: "
                        + ((error as? WireError)?.message ?? error.localizedDescription))
                }
                await wait(delay(after: attempt))
                attempt += 1
            }
        }
        return false
    }
}
