import Foundation
import ScreenCaptureKit
import Testing

/// A capture that stops while phones watch: what its phones are told, whether it starts again by itself (nothing to
/// capture: yes, once a display is back; a person stopped it at the Mac: never, and the phones' own requests are
/// refused until its person starts again or the live screen is turned off; anything else: the phones ask again), and
/// that nothing runs while nobody wants it. The fakes stand where `ScreenService` and `AudioService` tell phones, close
/// connections and start captures.
@Suite("Capture recovery")
@MainActor
struct CaptureRecoveryTests {
    static let noDisplay = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.noCaptureSource.rawValue)
    static let userStopped = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userStopped.rawValue)

    /// Captures by display: one starts only while `displays` has it; the sound starts while any display is there. It
    /// records what the phones were told, and which captures run (`streams`, `soundRuns`), as `ScreenService` and
    /// `AudioService` keep them. The picture's and the sound's recovery share one `StopAtTheMac`, as in `Hub`.
    @MainActor
    final class Fake {
        var displays: Set<Int> = []
        var streams: Set<Int> = []
        var soundRuns = false
        var tries: [Int] = []
        var soundTries = 0
        var told: [String] = []
        var dropped: [Int] = []
        var waited: [Duration] = []
        /// What happens while the next capture starts, between its record and ScreenCaptureKit's answer.
        var whileStarting: (() -> Void)?
        let atTheMac = StopAtTheMac()
        var recovery: CaptureRecovery<Int>!
        var sound: CaptureRecovery<String>!

        init() {
            recovery = CaptureRecovery(atTheMac: atTheMac,
                                       tell: { [unowned self] key, paused in told.append("\(key): \(paused ?? "live")") },
                                       drop: { [unowned self] in dropped.append($0) },
                                       halt: { [unowned self] in
                                           defer { streams = [] }
                                           return Array(streams)
                                       },
                                       restart: { [unowned self] key in
                                           tries.append(key)
                                           guard displays.contains(key) else { return }
                                           // On the records before its start is awaited, as `ScreenService.startVideo`.
                                           streams.insert(key)
                                           landWhileStarting()
                                           guard recovery.keeps(current: streams.contains(key), watched: true) else {
                                               streams.remove(key)
                                               return
                                           }
                                           recovery.started(key)
                                       },
                                       wait: { [unowned self] in waited.append($0) })
            sound = CaptureRecovery(atTheMac: atTheMac,
                                    tell: { [unowned self] key, paused in told.append("\(key): \(paused ?? "live")") },
                                    drop: { _ in },
                                    halt: { [unowned self] in
                                        defer { soundRuns = false }
                                        return soundRuns ? ["sound"] : []
                                    },
                                    restart: { [unowned self] key in
                                        soundTries += 1
                                        guard !displays.isEmpty else { return }
                                        // Not on the records until it runs, as `AudioService.capture`: `halt` doesn't
                                        // see it meanwhile.
                                        landWhileStarting()
                                        guard sound.keeps(current: true, watched: true) else { return }
                                        soundRuns = true
                                        sound.started(key)
                                    },
                                    wait: { _ in })
        }

        private func landWhileStarting() {
            let landing = whileStarting
            whileStarting = nil
            landing?()
        }

        /// A display's stream ends by itself, as `ScreenService.stopped` hands it on.
        func streamStopped(_ display: Int, _ error: Error) {
            streams.remove(display)
            recovery.stopped(display, error: error, watched: true)
        }

        /// The sound ends by itself, as `AudioService.stopped` hands it on.
        func soundStopped(_ error: Error) {
            soundRuns = false
            sound.stopped("sound", error: error, watched: true)
        }

        /// Everything that may come while nobody at the Mac or on the phone asks: the phone's UDP set up again
        /// (`screen.transport`: `ScreenService.mediaStarted`), and the Mac waking, the lid and a display change
        /// (`Hub.displaysMayBeBack`), which reach both.
        func signs() async {
            recovery.retry()
            sound.retry()
            await recovery.settled()
            await sound.settled()
        }
    }

    // MARK: The stop, by its error

    @Test func eachStopIsDecidedFromItsError() {
        func stop(_ code: SCStreamError.Code) -> CaptureStop {
            CaptureStop(NSError(domain: SCStreamErrorDomain, code: code.rawValue))
        }
        // Nothing to capture right now.
        #expect(stop(.noCaptureSource) == .noDisplay, "the lid closed: \"Failed to find any displays or windows to capture\"")
        #expect(stop(.noDisplayList) == .noDisplay)
        #expect(stop(.noWindowList) == .noDisplay)
        #expect(CaptureStop(nil) == .noDisplay, "a stop that came without an error")
        // A person at the Mac.
        #expect(stop(.userStopped) == .stopped)
        #expect(stop(.userDeclined) == .stopped)
        // Anything else.
        #expect(stop(.systemStoppedStream) == .other)
        #expect(stop(.internalError) == .other)
        #expect(stop(.failedApplicationConnectionInterrupted) == .other)
        #expect(CaptureStop(CocoaError(.fileNoSuchFile)) == .other)
        // What the phones on video are told.
        #expect(CaptureStop.noDisplay.paused == "noDisplay")
        #expect(CaptureStop.stopped.paused == "stopped")
        #expect(CaptureStop.other.paused == nil)
    }

    // MARK: Nothing to capture

    @Test func aStopWithNothingToCaptureTellsThePhonesAndStartsAgainWhenADisplayIsBack() async {
        let fake = Fake()
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        #expect(fake.told == ["1: noDisplay"])
        await fake.recovery.settled()
        // The lid stays closed: a few tries, then it waits for a sign.
        #expect(fake.tries.count == CaptureRecovery<Int>.waits.count)
        #expect(fake.recovery.held == [1: .noDisplay])

        fake.displays = [1]
        fake.recovery.retry()
        await fake.recovery.settled()
        #expect(fake.tries.count == CaptureRecovery<Int>.waits.count + 1, "the first try after the sign starts it")
        #expect(fake.told == ["1: noDisplay", "1: live"], "the phones hear it's live again")
        #expect(fake.recovery.held.isEmpty)

        // Running again: later signs do nothing.
        fake.recovery.retry()
        await fake.recovery.settled()
        #expect(fake.tries.count == CaptureRecovery<Int>.waits.count + 1)
    }

    @Test func aDisplayThatComesBackSoonIsFoundWithinAboutTwoSeconds() async {
        let fake = Fake()
        fake.displays = [1]
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        await fake.recovery.settled()
        #expect(fake.tries == [1] && fake.recovery.held.isEmpty)
        #expect(fake.waited == [CaptureRecovery<Int>.waits[0]])
        // The tries in the first two seconds after a sign are at most a second apart.
        var elapsed = Duration.zero
        for wait in CaptureRecovery<Int>.waits where elapsed < .seconds(2) {
            #expect(wait <= .seconds(1))
            elapsed += wait
        }
    }

    @Test func aPhoneAskingAgainWhileItIsDownGetsATryAtOnce() async {
        let fake = Fake()
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        await fake.recovery.settled()
        let before = fake.tries.count
        fake.displays = [1]
        // The phone's UDP came back (`ScreenService.mediaStarted`), with no sign from macOS.
        fake.recovery.retry()
        await fake.recovery.settled()
        #expect(fake.tries.count == before + 1 && fake.recovery.held.isEmpty)
    }

    @Test func onlyTheStreamsThatAreDownAreTried() async {
        let fake = Fake()
        fake.displays = [2]
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        fake.recovery.stopped(2, error: Self.noDisplay, watched: true)
        await fake.recovery.settled()
        #expect(fake.tries.filter { $0 == 2 }.count == 1, "display 2 came back at the first try")
        #expect(fake.recovery.held == [1: .noDisplay])
    }

    @Test func aStopWhileItStartsAgainIsNotForgotten() async {
        var tries = 0
        var recovery: CaptureRecovery<Int>!
        recovery = CaptureRecovery(atTheMac: StopAtTheMac(), tell: { _, _ in }, drop: { _ in }, halt: { [] },
                                   restart: { key in
                                       tries += 1
                                       recovery.started(key)
                                       // The display went away again just as the capture came back.
                                       if tries == 1 { recovery.stopped(key, error: Self.noDisplay, watched: true) }
                                   },
                                   wait: { _ in })
        recovery.stopped(1, error: Self.noDisplay, watched: true)
        await recovery.settled()
        #expect(tries == 2, "the second stop gets its own try")
        #expect(recovery.held.isEmpty)
    }

    // MARK: Nobody wants it

    @Test func nothingHappensWhileNobodyWatches() async {
        let fake = Fake()
        fake.displays = [1]
        fake.recovery.stopped(1, error: Self.noDisplay, watched: false)
        fake.recovery.retry()
        await fake.recovery.settled()
        #expect(fake.tries.isEmpty && fake.told.isEmpty && fake.dropped.isEmpty && fake.recovery.held.isEmpty)
    }

    @Test func turningTheLiveScreenOffEndsTheTries() async {
        let fake = Fake()
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        fake.recovery.reset()
        await fake.recovery.settled()
        fake.displays = [1]
        fake.recovery.retry()
        await fake.recovery.settled()
        #expect(fake.tries.isEmpty && fake.recovery.held.isEmpty)
    }

    @Test func theLastPhoneLeavingEndsTheTries() async {
        let fake = Fake()
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        fake.recovery.stopped(2, error: Self.noDisplay, watched: true)
        fake.recovery.left(1)
        fake.recovery.left(2)
        await fake.recovery.settled()
        fake.displays = [1, 2]
        fake.recovery.retry()
        await fake.recovery.settled()
        #expect(fake.tries.isEmpty && fake.recovery.held.isEmpty)
    }

    // MARK: A person at the Mac

    /// What `screen.start` and `screen.audio` get: `HubRouter` asks `StopAtTheMac` before anything wakes or starts.
    @Test func aPersonsStopRefusesThePhonesOwnRequestsUntilItsPersonStartsAgain() throws {
        let stop = StopAtTheMac()
        // Nothing stopped: every request goes ahead, and other stops leave it so.
        try stop.ask(resume: false)
        try stop.ask(resume: true)
        #expect(stop.stopped(.noDisplay) == .noDisplay && stop.stopped(.other) == .other && !stop.on)

        #expect(stop.stopped(.stopped) == .stopped && stop.on)
        // `screen.start` without `resume` (every reconnect of the phone's picture sends one) and `screen.audio` (every
        // reconnect of its sound): refused, however often, and the stop still holds.
        for _ in 0..<3 {
            #expect(throws: WireError.stopped) { try stop.ask(resume: false) }
        }
        #expect(stop.on && WireError.stopped.code == "stopped")
        // `screen.start` with `resume`: its person asked to start again. It goes ahead, and the sound after it.
        try stop.ask(resume: true)
        #expect(!stop.on)
        try stop.ask(resume: false)
    }

    @Test func aPersonsStopOutlastsThePhonesLeavingAndEverySign() async throws {
        let fake = Fake()
        fake.displays = [1]
        fake.recovery.stopped(1, error: Self.userStopped, watched: true)
        #expect(fake.told == ["1: stopped"], "the phones watching hear it at once")
        // `screen.transport`, a wake, the lid, a display change: nothing starts.
        await fake.signs()
        // The lid closes after it, and the sound, which ran on, stops for want of a display: it stays stopped too.
        fake.sound.stopped("sound", error: Self.noDisplay, watched: true)
        #expect(fake.told.last == "sound: stopped")
        await fake.signs()
        // The last phone watching leaves (`ScreenService.remove`), the last listening too (`AudioService.stopCapture`).
        fake.recovery.left(1)
        fake.sound.reset()
        await fake.signs()
        #expect(fake.tries.isEmpty && fake.soundTries == 0)
        // The phone comes back by itself, with a plain `screen.start` and `screen.audio`: still refused.
        #expect(throws: WireError.stopped) { try fake.atTheMac.ask(resume: false) }
        #expect(fake.atTheMac.on)
    }

    @Test func turningTheLiveScreenOffEndsAPersonsStop() throws {
        let stop = StopAtTheMac()
        _ = stop.stopped(.stopped)
        // `Hub.setScreenSharing(false)`. While it's off every request gets `screen_off`; turned on, they go ahead.
        stop.liveScreenOff()
        try stop.ask(resume: false)
    }

    @Test func aStopReportedByTheSoundHoldsThePictureToo() async throws {
        let fake = Fake()
        // Display 1 had nothing to capture (unplugged) while the sound ran on; then a person stopped the sound at the Mac.
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        await fake.recovery.settled()
        let tried = fake.tries.count
        fake.sound.stopped("sound", error: Self.userStopped, watched: true)
        // The display is back: its stream doesn't start by itself, and its phones hear why.
        fake.displays = [1]
        await fake.signs()
        #expect(fake.tries.count == tried)
        #expect(fake.told == ["1: noDisplay", "sound: stopped", "1: stopped"])
        #expect(throws: WireError.stopped) { try fake.atTheMac.ask(resume: false) }
    }

    @Test func aResumeBringsBackTheSoundForThePhonesStillListening() async throws {
        let fake = Fake()
        fake.displays = [1]
        fake.sound.stopped("sound", error: Self.userStopped, watched: true)
        await fake.signs()
        #expect(fake.soundTries == 0)
        // `screen.start` with `resume`, then `AudioService.liveScreenAsked` as the picture has started.
        try fake.atTheMac.ask(resume: true)
        fake.sound.asked("sound")
        await fake.sound.settled()
        #expect(fake.soundTries == 1 && fake.sound.held.isEmpty)
        #expect(fake.told == ["sound: stopped", "sound: live"])
    }

    @Test func aStopReportedByThePictureStopsTheSoundAndEveryOtherStreamAtOnce() async {
        let fake = Fake()
        // Display 1's video, display 2's video, and a JPEG stream of display 1 for an older phone (3); the sound.
        fake.displays = [1, 2, 3]
        fake.streams = [1, 2, 3]
        fake.soundRuns = true
        fake.streamStopped(1, Self.userStopped)
        // Before anything else happens, nothing captures any more, and each is held as if it had reported the stop.
        #expect(fake.streams.isEmpty && !fake.soundRuns)
        #expect(fake.recovery.held == [1: .stopped, 2: .stopped, 3: .stopped] && fake.sound.held == ["sound": .stopped])
        #expect(fake.told.first == "1: stopped")
        #expect(fake.told.sorted() == ["1: stopped", "2: stopped", "3: stopped", "sound: stopped"])
        #expect(fake.dropped.isEmpty, "the phones keep their connections")
        // `screen.transport`, a wake, the lid, a display change: none starts again.
        await fake.signs()
        #expect(fake.tries.isEmpty && fake.soundTries == 0 && fake.streams.isEmpty && !fake.soundRuns)
        #expect(fake.told.count == 4)
        #expect(throws: WireError.stopped) { try fake.atTheMac.ask(resume: false) }
    }

    @Test func aStopReportedByTheSoundStopsEveryDisplaysPictureAtOnce() async {
        let fake = Fake()
        fake.displays = [1, 2, 3]
        fake.streams = [1, 2, 3]
        fake.soundRuns = true
        fake.soundStopped(Self.userStopped)
        #expect(fake.streams.isEmpty)
        #expect(fake.recovery.held == [1: .stopped, 2: .stopped, 3: .stopped])
        #expect(fake.told.first == "sound: stopped", "the stream that reported it first, then the others")
        #expect(fake.told.sorted() == ["1: stopped", "2: stopped", "3: stopped", "sound: stopped"])
        #expect(fake.dropped.isEmpty)
        await fake.signs()
        #expect(fake.tries.isEmpty && fake.soundTries == 0 && fake.streams.isEmpty)
        #expect(fake.told.count == 4)
    }

    @Test func aResumeBringsBackTheSoundAStopOfThePictureStopped() async throws {
        let fake = Fake()
        fake.displays = [1]
        fake.streams = [1]
        fake.soundRuns = true
        fake.streamStopped(1, Self.userStopped)
        await fake.signs()
        #expect(!fake.soundRuns && fake.soundTries == 0)
        // `screen.start` with `resume` starts the picture itself (`ScreenService.watch`), then `AudioService.liveScreenAsked`.
        try fake.atTheMac.ask(resume: true)
        fake.streams = [1]
        fake.sound.asked("sound")
        await fake.sound.settled()
        #expect(fake.soundRuns && fake.soundTries == 1 && fake.sound.held.isEmpty)
        #expect(fake.told.last == "sound: live")
        // Only a person's stop stops the others: the lid closing later stops only the stream that reports it.
        fake.streamStopped(1, Self.noDisplay)
        #expect(fake.soundRuns && fake.sound.held.isEmpty)
        await fake.signs()
    }

    @Test func aPhonesRequestDoesNothingToACaptureThatRuns() async {
        let fake = Fake()
        fake.recovery.asked(1)
        fake.recovery.started(1)
        await fake.recovery.settled()
        #expect(fake.tries.isEmpty && fake.told.isEmpty)
    }

    // MARK: A start the stop overtakes

    /// What every start asks before it begins (`mayStart`: `ScreenService.startVideo`, `startJPEG`, so also the fallback
    /// from video to JPEG, and `AudioService.capture`), and every start, restart and change of settings once it has
    /// awaited ScreenCaptureKit (`keeps`).
    @Test func aCaptureRunsOnAfterItsStartOnlyIfStillOnTheRecordsWantedAndNotStopped() throws {
        let fake = Fake()
        #expect(fake.recovery.mayStart && fake.recovery.keeps(current: true, watched: true))
        #expect(!fake.recovery.keeps(current: false, watched: true), "taken off the records meanwhile")
        #expect(!fake.recovery.keeps(current: true, watched: false), "nobody wants it any more")
        _ = fake.atTheMac.stopped(.stopped)
        #expect(!fake.recovery.mayStart && !fake.sound.mayStart, "nothing starts, a fallback neither")
        #expect(!fake.recovery.keeps(current: true, watched: true) && !fake.sound.keeps(current: true, watched: true),
                "a start `halt` couldn't see doesn't run on")
        try fake.atTheMac.ask(resume: true)
        #expect(fake.sound.mayStart && fake.sound.keeps(current: true, watched: true))
        _ = fake.atTheMac.stopped(.stopped)
        fake.atTheMac.liveScreenOff()
        #expect(fake.recovery.mayStart)
    }

    /// `ScreenService.startVideo`, `startJPEG`, `restart` and the JPEG update: `halt` takes the stream off the records
    /// while its start is awaited, and the capture it then gets is stopped.
    @Test func aStreamWhoseStartAPersonsStopOvertakesStopsWhenItEndsAndStaysHeld() async {
        let fake = Fake()
        fake.displays = [1]
        fake.soundRuns = true
        // Display 1's stream starts again; the sound, still running, is stopped at the Mac meanwhile.
        fake.whileStarting = { fake.soundStopped(Self.userStopped) }
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        await fake.recovery.settled()
        #expect(fake.tries == [1])
        #expect(fake.streams.isEmpty && !fake.soundRuns)
        #expect(fake.recovery.held == [1: .stopped])
        #expect(fake.told == ["1: noDisplay", "sound: stopped", "1: stopped"], "its phones never hear it's live")
        await fake.signs()
        #expect(fake.tries == [1] && fake.streams.isEmpty)
    }

    @Test func aStreamWhoseStartAPersonsStopOvertookStaysStoppedThoughAnotherPhoneResumes() async {
        let fake = Fake()
        fake.displays = [1, 2]
        // While display 1's stream starts again: a stop at the Mac, then the person watching display 2 starts again
        // (that phone's own stream starts in `ScreenService.watch`, not here).
        fake.whileStarting = {
            fake.soundStopped(Self.userStopped)
            _ = try? fake.atTheMac.ask(resume: true)
        }
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        await fake.recovery.settled()
        #expect(!fake.atTheMac.on)
        #expect(fake.streams.isEmpty, "off the records since the stop, so stopped, though the stop is over")
        #expect(fake.recovery.held == [1: .stopped], "it waits for its own phones")
        #expect(!fake.told.contains("1: live"))
    }

    /// `AudioService.capture`: the sound isn't on the records until it runs, so `halt` can't stop it; its start's end does.
    @Test func theSoundStartingAsAPersonsStopLandsIsStoppedWhenItsStartEnds() async {
        let fake = Fake()
        fake.displays = [1]
        fake.streams = [1]
        // The sound starts again; display 1's picture is stopped at the Mac before ScreenCaptureKit answers.
        fake.whileStarting = { fake.streamStopped(1, Self.userStopped) }
        fake.sound.stopped("sound", error: Self.noDisplay, watched: true)
        await fake.sound.settled()
        #expect(fake.soundTries == 1 && !fake.soundRuns)
        #expect(fake.sound.held == ["sound": .stopped])
        #expect(fake.told == ["sound: noDisplay", "1: stopped", "sound: stopped"])
        await fake.signs()
        #expect(fake.soundTries == 1 && !fake.soundRuns)
    }

    // MARK: A restart that fails

    /// `ScreenStreamer.update` and `restart` return why a running stream didn't start again, and `ScreenService` hands
    /// that on: only a missing display is tried again by itself, and the phones hear what happened.
    @Test func aRestartThatFailsIsDecidedByItsOwnError() async {
        let declined = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        #expect(CaptureStop(WireError.notFound("That display is no longer connected.")) == .noDisplay)
        #expect(CaptureStop(WireError.notFound("The Mac has no display to capture its sound with.")) == .noDisplay)
        #expect(CaptureStop(declined) == .stopped)
        #expect(CaptureStop(NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.failedToStart.rawValue)) == .other)
        #expect(CaptureStop(WireError.failed("The Mac's sound couldn't be captured.")) == .other)

        // Declined at the Mac as it restarted: the phones hear "stopped", not "noDisplay", and no sign tries it again.
        let fake = Fake()
        fake.displays = [1]
        fake.recovery.stopped(1, error: declined, watched: true)
        await fake.signs()
        #expect(fake.told == ["1: stopped"] && fake.tries.isEmpty)
    }

    // MARK: Anything else

    @Test func anotherStopClosesThePhonesConnectionsSoTheyAskAgain() async {
        let fake = Fake()
        fake.displays = [1]
        fake.recovery.stopped(1, error: NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.internalError.rawValue),
                              watched: true)
        await fake.recovery.settled()
        #expect(fake.dropped == [1])
        #expect(fake.told.isEmpty && fake.tries.isEmpty && fake.recovery.held.isEmpty)
    }

    @Test func anotherStopAfterNothingToCaptureEndsTheTries() async {
        let fake = Fake()
        fake.recovery.stopped(1, error: Self.noDisplay, watched: true)
        fake.recovery.stopped(1, error: CocoaError(.fileNoSuchFile), watched: true)
        await fake.recovery.settled()
        fake.displays = [1]
        fake.recovery.retry()
        await fake.recovery.settled()
        #expect(fake.dropped == [1] && fake.recovery.held.isEmpty)
    }

    // MARK: The wire

    /// What `ScreenService.tell` sends a stream's phones, on video and on JPEG.
    @Test func phonesOnVideoAndOnJPEGHearThatTheirPictureIsPausedAndLiveAgain() {
        /// The frame-rate limit a phone shows, as `ScreenClient` reads it.
        func limit(_ info: ScreenStreamInfo) -> Int? {
            info.framesPerSecond < info.maxFramesPerSecond ? info.framesPerSecond : nil
        }
        for stop in [CaptureStop.noDisplay, .stopped] {
            let video = CaptureStop.streamInfo(paused: stop.paused, video: true, maxFramesPerSecond: 60)
            #expect(video == ScreenStreamInfo(framesPerSecond: 0, maxFramesPerSecond: 60, paused: stop.paused))
            let jpeg = CaptureStop.streamInfo(paused: stop.paused, video: false, maxFramesPerSecond: 60)
            #expect(jpeg?.paused == stop.paused, "a phone on JPEG is told too")
            #expect(jpeg.map(limit) == .some(nil), "and shows no frame-rate limit")
        }
        // Live again: video gets its frame rate from `steer`; JPEG hears it without `paused`, still with no limit.
        #expect(CaptureStop.streamInfo(paused: nil, video: true, maxFramesPerSecond: 60) == nil)
        let back = CaptureStop.streamInfo(paused: nil, video: false, maxFramesPerSecond: 60)
        #expect(back != nil && back?.paused == nil && back.map(limit) == .some(nil))
    }

    @Test func pausedIsOptionalOnTheWire() throws {
        let live = ScreenStreamInfo(framesPerSecond: 30, maxFramesPerSecond: 60)
        #expect(live.paused == nil)
        let liveJSON = String(decoding: try JSONEncoder().encode(live), as: UTF8.self)
        #expect(!liveJSON.contains("paused"), "a live stream's event is what older phones already know")

        for reason in [CaptureStop.noDisplay, .stopped] {
            let paused = ScreenStreamInfo(framesPerSecond: 0, maxFramesPerSecond: 60, paused: reason.paused)
            let decoded = try JSONDecoder().decode(ScreenStreamInfo.self, from: try JSONEncoder().encode(paused))
            #expect(decoded.paused == reason.paused)
            #expect(decoded != live, "a phone told paused hears again when it's live")
        }

        let fromOlderHub = try JSONDecoder().decode(ScreenStreamInfo.self,
                                                    from: Data(#"{"framesPerSecond":30,"maxFramesPerSecond":60}"#.utf8))
        #expect(fromOlderHub == live)
    }
}
