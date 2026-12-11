import Foundation
import ScreenCaptureKit

/// What a capture's stop means, from ScreenCaptureKit's error (SCError.h).
enum CaptureStop: Equatable {
    /// Nothing to capture right now (the lid closed, the display slept): the phones are told, and it starts again by
    /// itself once a display may be back.
    case noDisplay
    /// A person stopped it at the Mac (macOS's own screen-recording control): the phones are told, and it stays
    /// stopped (`StopAtTheMac`).
    case stopped
    /// Anything else: the phones' connections close; the capture starts again when a phone asks again.
    case other

    /// `nil`: a stop that came without an error.
    init(_ error: Error?) {
        guard let error else {
            self = .noDisplay
            return
        }
        // The display isn't there (`ScreenStreamer`'s and `AudioStreamer`'s `notFound`), as when a restart finds none.
        if (error as? WireError)?.code == "not_found" {
            self = .noDisplay
            return
        }
        switch (error as? SCStreamError)?.code {
        case .noCaptureSource?, .noDisplayList?, .noWindowList?: self = .noDisplay
        case .userStopped?, .userDeclined?: self = .stopped
        default: self = .other
        }
    }

    /// `ScreenStreamInfo.paused` for the phones watching; nil when they aren't told.
    var paused: String? {
        switch self {
        case .noDisplay: ScreenStreamInfo.pausedNoDisplay
        case .stopped: "stopped"
        case .other: nil
        }
    }

    /// What the phones watching a stream hear (`screen.stream`) when it is paused (`paused`) or live again (nil). Nil:
    /// a video stream live again, whose frame rate `ScreenService.steer` tells.
    static func streamInfo(paused: String?, video: Bool, maxFramesPerSecond: Int) -> ScreenStreamInfo? {
        guard video else {
            // Equal rates: a phone reads a lower `framesPerSecond` as a frame-rate limit, and JPEG has none to tell.
            return ScreenStreamInfo(framesPerSecond: maxFramesPerSecond, maxFramesPerSecond: maxFramesPerSecond, paused: paused)
        }
        return paused.map { ScreenStreamInfo(framesPerSecond: 0, maxFramesPerSecond: maxFramesPerSecond, paused: $0) }
    }
}

/// A person's Stop at the Mac (macOS's own screen-recording control), for the picture and the sound together, whichever
/// stream reported it: every capture stops with it (`haltEverything`). It holds for as long as the hub runs: the last
/// phone leaving, a phone's own reconnects and re-asks (`screen.start` without `resume`, `screen.audio`,
/// `screen.transport`), a wake, the lid and a display change all leave it. Only the phone's person starting again
/// (`screen.start` with `resume`) or the live screen turned off ends it.
@MainActor
final class StopAtTheMac {
    private(set) var on = false
    /// Each `CaptureRecovery`'s way to stop every capture it looks after.
    private var halts: [() -> Void] = []

    func onStop(_ halt: @escaping () -> Void) {
        halts.append(halt)
    }

    /// A person's stop began: every capture, picture and sound, stops now, not only the one that reported it.
    func haltEverything() {
        for halt in halts { halt() }
    }

    /// A capture stopped (`CaptureStop`): a person's stop is remembered, and while one holds, a capture that lost its
    /// display is stopped too, so nothing starts it by itself.
    func stopped(_ stop: CaptureStop) -> CaptureStop {
        if stop == .stopped { on = true }
        return on && stop == .noDisplay ? .stopped : stop
    }

    /// Before `screen.start` (`resume`: its person asked to start again) or `screen.audio` (never a resume) starts
    /// anything: refused with `WireError.stopped` while a person's stop holds.
    func ask(resume: Bool) throws {
        if resume { on = false }
        guard !on else { throw WireError.stopped }
    }

    /// The live screen was turned off: it comes back on with nothing stopped.
    func liveScreenOff() {
        on = false
    }
}

/// The captures (`Key`: a display's stream, or the sound) that stopped while phones still want them. One with nothing
/// to capture is tried again after the stop and after each sign that a display may be back (`retry`: the Mac or its
/// screens woke, the displays changed, the lid opened, a phone's UDP came back), a few times over the next seconds, as a
/// display that just came back can take a moment to be capturable; then it waits for the next sign. While a person's
/// stop holds (`StopAtTheMac`) none is tried, and one with nothing to capture is told it's stopped instead. Nothing runs
/// while nobody wants a capture.
@MainActor
final class CaptureRecovery<Key: Hashable> {
    /// The waits before each try, after a stop or a sign: about 8 s in all.
    static var waits: [Duration] {
        [.milliseconds(250), .milliseconds(500), .milliseconds(750), .seconds(1), .seconds(2), .seconds(4)]
    }

    /// Shared by the picture's and the sound's recovery.
    private let atTheMac: StopAtTheMac
    /// Tells a capture's phones it is paused and why (`CaptureStop.paused`), or live again (nil).
    private let tell: (Key, String?) -> Void
    /// Closes a capture's phones' connections, so they ask again (`CaptureStop.other`).
    private let drop: (Key) -> Void
    /// Stops every capture that runs, with nothing said to its phones and no `stopped` from it; returns those phones
    /// still want.
    private let halt: () -> [Key]
    /// Starts a capture again; it calls `started` once it runs.
    private let restart: (Key) async -> Void
    private let wait: (Duration) async -> Void
    /// The captures that are down while phones want them, and why.
    private(set) var held: [Key: CaptureStop] = [:]
    private var tries: Task<Void, Never>?
    private var restarting = false

    init(atTheMac: StopAtTheMac, tell: @escaping (Key, String?) -> Void, drop: @escaping (Key) -> Void,
         halt: @escaping () -> [Key], restart: @escaping (Key) async -> Void,
         wait: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.atTheMac = atTheMac
        self.tell = tell
        self.drop = drop
        self.halt = halt
        self.restart = restart
        self.wait = wait
        atTheMac.onStop { [weak self] in self?.stopEverything() }
    }

    /// A capture stopped by itself; `watched`: phones still want it.
    func stopped(_ key: Key, error: Error?, watched: Bool) {
        let began = !atTheMac.on
        let stop = atTheMac.stopped(CaptureStop(error))
        // After this capture's own phones have heard it.
        defer { if began && atTheMac.on { atTheMac.haltEverything() } }
        guard watched else { return left(key) }
        guard stop != .other else {
            left(key)
            return drop(key)
        }
        held[key] = stop
        tell(key, stop.paused)
        if stop == .noDisplay { tryAgain() }
    }

    /// Whether a capture may start now: never while a person's stop holds.
    var mayStart: Bool { !atTheMac.on }

    /// A capture awaited its start, restart or change of settings, and anything may have happened meanwhile: it runs on
    /// only if it is still the one its service keeps (`current`: no stop, last phone leaving or newer start took it
    /// off), phones still want it (`watched`), and no person's stop holds (one can land where `halt` doesn't see the
    /// capture yet). Otherwise its service stops it at once, before any other await.
    func keeps(current: Bool, watched: Bool) -> Bool {
        current && watched && mayStart
    }

    /// A capture runs (again), after `keeps` let it: its phones hear it's live if they were told it wasn't.
    func started(_ key: Key) {
        guard held.removeValue(forKey: key) != nil else { return }
        tell(key, nil)
    }

    /// A phone's person asked for the live screen again (a `screen.start` that `StopAtTheMac` let through): a capture
    /// held for any reason is tried now.
    func asked(_ key: Key) {
        guard held[key] != nil else { return }
        held[key] = .noDisplay
        tryAgain()
    }

    /// A display may be back, or a phone's transport asked again: the captures with nothing to capture are tried now.
    /// One a person stopped stays stopped.
    func retry() {
        guard held.values.contains(.noDisplay) else { return }
        tryAgain()
    }

    /// No phone wants this capture any more.
    func left(_ key: Key) {
        held[key] = nil
        if !held.values.contains(.noDisplay) { cancelTries() }
    }

    /// A person's stop began, reported by this recovery's capture or another's: each capture that runs or waits for a
    /// display ends as if it had reported the stop itself, held as stopped with its phones told so.
    private func stopEverything() {
        for key in Set(halt()).union(held.filter { $0.value == .noDisplay }.keys) {
            held[key] = .stopped
            tell(key, CaptureStop.stopped.paused)
        }
    }

    /// The live screen was turned off: nothing is wanted.
    func reset() {
        held = [:]
        cancelTries()
    }

    /// For the tests: returns when the rounds of tries are over, including any a round began.
    func settled() async {
        while let round = tries {
            await round.value
            if tries == round { return }
        }
    }

    private func cancelTries() {
        tries?.cancel()
        tries = nil
    }

    private func tryAgain() {
        tries?.cancel()
        tries = Task { [weak self] in
            for delay in Self.waits {
                await self?.wait(delay)
                guard let self, !Task.isCancelled else { return }
                let due = self.held.filter { $0.value == .noDisplay }.map(\.key)
                guard !due.isEmpty else { return }
                guard !self.atTheMac.on else {
                    for key in due {
                        self.held[key] = .stopped
                        self.tell(key, CaptureStop.stopped.paused)
                    }
                    return
                }
                // A try still under way from an earlier round answers for this one.
                guard !self.restarting else { continue }
                self.restarting = true
                for key in due where self.held[key] == .noDisplay && !self.atTheMac.on { await self.restart(key) }
                self.restarting = false
                // A stop or a sign while it started began a newer round, which decides from what holds now.
                guard !Task.isCancelled, self.held.values.contains(.noDisplay) else { return }
            }
        }
    }
}
