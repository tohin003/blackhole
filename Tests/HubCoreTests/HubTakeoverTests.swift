import Foundation
import Network
import Testing

/// One hub runs, the newest: who makes way and for whom, in what order the older copies are asked, signalled and
/// killed, who sets sleep after, a port held by some other program ending in one line and a stop, and a failure on one
/// address leaving the others. Nothing here launches a copy; the only sockets are on a port that isn't the hub's.
@Suite("One hub")
@MainActor
struct HubTakeoverTests {
    /// Processes 200 and 300 are copies of the app; every other process is something else.
    static func isHub(_ pid: Int32) -> Bool { [200, 300].contains(pid) }

    @Test func aRunningHubMakesWayForAnotherThatStarted() {
        #expect(HubTakeover.makesWay(me: 100, announced: 200, isHub: Self.isHub))
        #expect(!HubTakeover.makesWay(me: 200, announced: 200, isHub: Self.isHub), "its own announcement")
        #expect(!HubTakeover.makesWay(me: 100, announced: 0, isHub: Self.isHub), "nothing announced yet")
    }

    @Test func anAnnouncementFromAProcessThatIsNotThisAppIsIgnored() {
        // Any process may post the notification with any state: another user's, a stranger's, a gone copy's ID.
        #expect(!HubTakeover.makesWay(me: 100, announced: 4242, isHub: Self.isHub))
        #expect(!HubTakeover.makesWay(me: 100, announced: 1, isHub: Self.isHub), "launchd")
        #expect(!HubTakeover.makesWay(me: 100, announced: UInt64(Int32.max) + 200, isHub: { _ in true }),
                "not a process ID at all")
        var asked: [Int32] = []
        _ = HubTakeover.makesWay(me: 100, announced: 4242, isHub: { asked.append($0); return false })
        #expect(asked == [4242], "the announced process is the one looked up")
    }

    @Test func twoStartingAtOnceLeaveTheLastToAnnounce() {
        // Both posted; each reads the state as the last one left it.
        let last: UInt64 = 300
        let stays = [Int32(200), 300].filter { !HubTakeover.makesWay(me: $0, announced: last, isHub: Self.isHub) }
        #expect(stays == [300])
    }

    @Test func nobodyElseRunning() {
        #expect(HubTakeover.next(older: [], running: [], waited: .zero, signalled: [:]) == .takeOver)
    }

    @Test func theOlderCopyIsAskedThenSignalledThenKilled() {
        let older: [Int32] = [41]
        func next(_ waited: Duration, _ signalled: [Int32: Int32]) -> HubTakeover.Step {
            HubTakeover.next(older: older, running: older, waited: waited, signalled: signalled)
        }
        // Asked (the notification): it gets time to let go and quit by itself.
        #expect(next(.zero, [:]) == .wait)
        #expect(next(.milliseconds(1900), [:]) == .wait)
        // Too old to hear it: SIGTERM, once.
        #expect(next(.seconds(2), [:]) == .terminate([41]))
        #expect(next(.seconds(3), [41: SIGTERM]) == .wait)
        // Still there once its let-go had all the time it may take: SIGKILL, once.
        #expect(next(.seconds(10), [41: SIGTERM]) == .kill([41]))
        #expect(next(.milliseconds(10_500), [41: SIGKILL]) == .wait)
        // It never goes: the new hub starts anyway rather than never.
        #expect(next(.seconds(11), [41: SIGKILL]) == .takeOver)
    }

    @Test func theNewHubStartsAsSoonAsTheOlderHasGone() {
        #expect(HubTakeover.next(older: [41], running: [], waited: .milliseconds(300), signalled: [:]) == .takeOver)
        #expect(HubTakeover.next(older: [41], running: [], waited: .seconds(3), signalled: [41: SIGTERM]) == .takeOver)
    }

    @Test func aCopyThatAppearsLateIsLeftAlone() {
        // 41 ran when this hub asked. Sent SIGTERM, it ended, and launchd started the app again as 42, before 42 could
        // announce itself: 42 is newer than this hub, and will ask it to make way.
        let late: [Int32: Int32] = [41: SIGTERM]
        #expect(HubTakeover.next(older: [41], running: [41, 42], waited: .seconds(3), signalled: late) == .wait)
        #expect(HubTakeover.next(older: [41], running: [42], waited: .seconds(3), signalled: late) == .takeOver)
        #expect(HubTakeover.next(older: [41], running: [41, 42], waited: .seconds(10), signalled: late) == .kill([41]))
        // One that appears while the first are still asked, before any signal, is not signalled when they are.
        #expect(HubTakeover.next(older: [41], running: [41, 43], waited: .seconds(2), signalled: [:]) == .terminate([41]))
        #expect(HubTakeover.next(older: [], running: [43], waited: .zero, signalled: [:]) == .takeOver)
    }

    // MARK: The sleep setting after a takeover

    /// The old hub's let-go runs `sudo pmset -a disablesleep 0`, which can take until `letGoLimit` (a slow sudo). Killed
    /// before then, its orphaned pmset would land after the new hub's `pmset 1`, and the Mac would sleep at the next lid
    /// close while the new hub believes it won't.
    @Test func noLatePmsetFromTheOldHubLandsAfterTheNewHubs() {
        func givesBack(madeWay: Bool, hasLid: Bool = true, sleepOff: Bool = true) -> Bool {
            HubTakeover.letGoGivesSleepBack(tookOver: true, announced: true, madeWay: madeWay, hasLid: hasLid, sleepOff: sleepOff)
        }
        // Asked by the notification: it leaves sleep to the new hub, so the only pmset is the new hub's, at its start.
        #expect(!givesBack(madeWay: true))
        // Quitting for any other reason (the menu, launchd's SIGTERM, or a SIGTERM it got because it didn't hear the
        // ask): it gives normal sleep back.
        #expect(givesBack(madeWay: false))
        #expect(!givesBack(madeWay: false, hasLid: false))
        #expect(!givesBack(madeWay: false, sleepOff: false))
        // Sent SIGTERM, it runs that pmset in its let-go: the new hub neither kills it nor starts (and sets sleep)
        // until the let-go had all the time it may take.
        let signalled = HubTakeover.asked
        var waited = signalled
        while waited < signalled + HubTakeover.letGoLimit {
            #expect(HubTakeover.next(older: [41], running: [41], waited: waited, signalled: [41: SIGTERM]) == .wait,
                    "at \(waited)")
            waited += .milliseconds(100)
        }
        // The let-go's own bound: its sudo's time, then the 2 s `Shell.runSync` takes to end one that overruns.
        #expect(.seconds(HubTakeover.sudoLimit) + .seconds(2) < HubTakeover.letGoLimit)
    }

    /// Hub A had sleep switched off. Hub B started and announced itself; A heard, made way without pmset, and exited 0,
    /// so launchd leaves it. B is quit from its menu while it still says "Starting…": nobody else would give sleep back.
    @Test func aCopyQuitWhileStartingGivesSleepBack() {
        func givesBack(announced: Bool, madeWay: Bool) -> Bool {
            HubTakeover.letGoGivesSleepBack(tookOver: false, announced: announced, madeWay: madeWay, hasLid: true, sleepOff: true)
        }
        #expect(givesBack(announced: true, madeWay: false))
        // B was itself making way for a newer copy C, which sets sleep once B has gone.
        #expect(!givesBack(announced: true, madeWay: true))
        // B couldn't announce itself: no copy left sleep to it, and those still running keep it.
        #expect(!givesBack(announced: false, madeWay: false))
        // Its pmset is in its let-go too, which a newer copy waits for as for any older one (above).
    }

    // MARK: A port held by another program

    @Test func aPortInUseEndsInOneLineAndAStop() throws {
        let port = 54_871
        let server = HubServer(port: port, tailnet: TailnetGuard(tailscale: { _, _ in nil }))
        var told = 0
        server.onChange = { told += 1 }
        // The loopback listener, at the start: no address of this Mac's own can be busy with this hub's socket yet.
        server.failed("127.0.0.1", .posix(.EADDRINUSE))
        server.failed("100.64.0.1", .posix(.EADDRINUSE))
        #expect(told == 1)
        #expect(server.problem?.contains("Port \(port) is in use by another program") == true)
        // It doesn't try again: a later bind (a network change) opens nothing.
        server.bind(hosts: ["127.0.0.1"])
        #expect(server.boundHosts.isEmpty)
        Log.flush()
        let log = try String(contentsOf: Log.url, encoding: .utf8)
        #expect(log.components(separatedBy: "Port \(port) is in use").count - 1 == 1)
    }

    @Test func aFailureOnOneAddressLeavesTheOthersListening() {
        // Real listeners on this Mac's own addresses, on a port that isn't the hub's.
        let server = HubServer(port: 54_872, tailnet: TailnetGuard(tailscale: { _, _ in nil }))
        defer { server.stop() }
        var told = 0
        server.onChange = { told += 1 }
        let hosts = ["127.0.0.1", "::1"]
        server.bind(hosts: hosts)
        #expect(server.boundHosts == hosts.sorted())
        // Tailscale's address went and came back, and its new listener met the old socket still closing.
        server.failed("::1", .posix(.EADDRINUSE))
        #expect(server.problem == nil, "not concluded: it may be this hub's own socket")
        #expect(server.boundHosts == ["127.0.0.1"], "the others keep listening")
        #expect(told == 1, "the hub hears what it listens on now")
        // The next network change binds again: that address is tried again, and nothing else is touched.
        server.bind(hosts: hosts)
        #expect(server.boundHosts == hosts.sorted())
        // Any other failure, on any address, this Mac's own too.
        server.failed("127.0.0.1", .posix(.EADDRNOTAVAIL))
        #expect(server.problem == nil && server.boundHosts == ["::1"])
    }
}
