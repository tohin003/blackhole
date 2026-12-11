import Darwin

/// Exactly one hub runs, and it is the newest: a hub that starts while another copy runs (launchd's, one opened by
/// hand, one macOS reopened after a permission) asks it to quit before it does anything else. The older one lets go
/// as it quits (keys up, the displays back, the speakers given back) and exits successfully, so
/// launchd doesn't start it again; only then does the new one listen, switch sleep off, mute and lock.
///
/// The ask is a Darwin notification (`notification`) whose state is the new hub's process ID: a running hub that
/// hears the ID of another running copy of this app, for this user, makes way. Any process can post the notification,
/// so the ID is checked, not trusted. Two starting at once both post: each makes way for the ID that is there when it
/// reads, so the last to post stays. A copy that makes way leaves the sleep setting to the new hub, which sets it as it
/// decided once the older one has gone; a new hub that quits before it took over gives normal sleep back itself.
///
/// A copy too old to hear the ask gets SIGTERM: it lets go, normal sleep included, and ends by the signal. launchd
/// counts that as an unsuccessful exit, so if launchd started that copy it starts the app again, and that newer copy
/// asks this one to make way in turn: only the copies running when the new hub asked are waited for and signalled. The
/// copy gets `letGoLimit` to finish letting go before it is killed, so its `pmset` can't land after the new hub's. One
/// that still runs is killed; the new hub then repairs what it left (`Hub.begin`).
enum HubTakeover {
    /// The longest a quitting hub's let-go takes: its sudo for pmset gets `sudoLimit`, then up to 2 s more while
    /// `Shell.runSync` ends it, and a second to spare.
    static let sudoLimit: Double = 5
    static let letGoLimit: Duration = .seconds(8)
    /// How long the older hubs get to quit when asked, then after SIGTERM, then after SIGKILL before the new hub
    /// goes ahead anyway.
    static let asked: Duration = .seconds(2)
    static let terminated: Duration = letGoLimit
    static let killed: Duration = .seconds(1)

    static func notification(bundleID: String) -> String { "\(bundleID).hub-starting" }

    /// A running hub heard that a hub started: it makes way only for another process that `isHub` says is a running
    /// copy of this app for this user.
    static func makesWay(me: Int32, announced: UInt64, isHub: (Int32) -> Bool) -> Bool {
        guard announced != UInt64(me), let pid = Int32(exactly: announced), pid > 0 else { return false }
        return isHub(pid)
    }

    /// Whether a quitting hub gives normal sleep back itself: not when it makes way for a newer copy, whose own
    /// setting it could otherwise land after. A copy that quits before it took over does too once it `announced`
    /// itself, as the copies that heard left sleep to it; one that didn't leaves sleep to the copies still running.
    static func letGoGivesSleepBack(tookOver: Bool, announced: Bool, madeWay: Bool, hasLid: Bool, sleepOff: Bool) -> Bool {
        (tookOver || announced) && !madeWay && hasLid && sleepOff
    }

    enum Step: Equatable {
        /// Nobody else is left (or the wait is over): this hub starts.
        case takeOver
        /// The older ones are letting go.
        case wait
        /// Sent to these, once each.
        case terminate([Int32])
        case kill([Int32])
    }

    /// What a starting hub does next, `waited` after it asked: `older` are the copies that ran when it asked,
    /// `running` the other copies running now, `signalled` the last signal each was sent. A copy that appeared since is
    /// newer (launchd starting a signalled one again): it is left alone, and asks this hub to make way.
    static func next(older: [Int32], running: [Int32], waited: Duration, signalled: [Int32: Int32]) -> Step {
        let still = older.filter(running.contains)
        guard !still.isEmpty, waited < asked + terminated + killed else { return .takeOver }
        if waited >= asked + terminated {
            let left = still.filter { signalled[$0] != SIGKILL }
            return left.isEmpty ? .wait : .kill(left)
        }
        if waited >= asked {
            let left = still.filter { signalled[$0] == nil }
            return left.isEmpty ? .wait : .terminate(left)
        }
        return .wait
    }
}
