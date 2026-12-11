import Foundation
import Testing

/// Staying awake with the lid closed: sleep switched off while the setting is on and the Mac is set up for it, the
/// speakers muted while the lid is closed, and normal sleep back on battery at 10% until it charges or passes 15%.
@Suite("Stay awake with the lid closed")
struct StayAwakeTests {
    static let ac = PowerInfo(batteryPercent: 80, charging: true, onAC: true)
    static func battery(_ percent: Int) -> PowerInfo { PowerInfo(batteryPercent: percent, charging: false, onAC: false) }

    func decide(enabled: Bool = true, armed: Bool = true, lid: Bool? = false, power: PowerInfo = ac,
                sleeping: Bool = false, display: Bool = false, wasPaused: Bool = false) -> StayAwakePolicy {
        StayAwakePolicy.decide(.init(enabled: enabled, armed: armed, lidClosed: lid, power: power, sleepRequested: sleeping,
                                     displayInUse: display),
                               wasPaused: wasPaused)
    }

    @Test func aDisplayInUseAtTheMacKeepsItsSound() {
        let closed = decide(lid: true, display: true)
        #expect(closed.disableSleep && closed.active && !closed.muteOutput,
                "the lid is closed but someone works at an external display")
        #expect(decide(lid: true, display: false).muteOutput)
        #expect(!decide(lid: false, display: true).muteOutput)
    }

    @Test func onAndSetUpItKeepsTheMacAwake() {
        let open = decide()
        #expect(open.disableSleep && open.active && !open.muteOutput && open.note == nil)
        let closed = decide(lid: true)
        #expect(closed.disableSleep && closed.active && closed.muteOutput && closed.note == nil)
        #expect(decide(lid: true, power: Self.battery(50)).muteOutput)
    }

    @Test func offItLeavesSleepAlone() {
        let off = decide(enabled: false, lid: true)
        #expect(!off.disableSleep && !off.active && !off.muteOutput && off.note == nil)
    }

    @Test func withoutTheSetupItSaysSo() {
        let unarmed = decide(armed: false, lid: true)
        // It still asks (the answer is how the hub learns it is set up), but nothing is muted.
        #expect(unarmed.disableSleep && !unarmed.active && !unarmed.muteOutput)
        #expect(unarmed.note == "Needs one-time setup on the Mac")
    }

    @Test func aMacWithoutALidIsLeftAlone() {
        let desktop = decide(lid: nil, power: PowerInfo(batteryPercent: nil, charging: nil, onAC: true))
        #expect(!desktop.disableSleep && !desktop.active && !desktop.muteOutput && desktop.note == nil)
    }

    @Test func aSleepFromThePhoneLetsGo() {
        let sleeping = decide(lid: true, sleeping: true)
        #expect(!sleeping.disableSleep && !sleeping.active && !sleeping.muteOutput && sleeping.note != nil)
    }

    @Test func theBatteryFloorAndItsRecovery() {
        #expect(!decide(power: Self.battery(11)).batteryPaused)
        let low = decide(lid: true, power: Self.battery(10))
        #expect(low.batteryPaused && !low.disableSleep && !low.active && !low.muteOutput)
        #expect(low.note == "Paused: battery under 10%")
        // Paused, it stays paused on battery up to 15%...
        #expect(decide(power: Self.battery(12), wasPaused: true).batteryPaused)
        #expect(decide(power: Self.battery(15), wasPaused: true).batteryPaused)
        // ...and lets go over 15%, or as soon as it charges or is on power.
        #expect(!decide(power: Self.battery(16), wasPaused: true).batteryPaused)
        #expect(!decide(power: PowerInfo(batteryPercent: 5, charging: true, onAC: true), wasPaused: true).batteryPaused)
        #expect(!decide(power: PowerInfo(batteryPercent: 5, charging: false, onAC: true), wasPaused: true).batteryPaused)
        #expect(decide(power: PowerInfo(batteryPercent: 5, charging: false, onAC: true), wasPaused: true).disableSleep)
        // On power the floor never applies.
        #expect(!decide(power: PowerInfo(batteryPercent: 3, charging: false, onAC: true)).batteryPaused)
        // A battery that isn't reporting its level doesn't stop it.
        #expect(decide(power: PowerInfo(batteryPercent: nil, charging: nil, onAC: false)).disableSleep)
    }

    // MARK: The lid-closed mute

    /// The Mac's outputs by UID, muted or not, and which is the default; never a real one.
    final class Outputs: SoundOutputs {
        var current: String?
        var mutes: [String: Bool]

        init(current: String?, _ mutes: [String: Bool]) {
            self.current = current
            self.mutes = mutes
        }

        func muted(_ device: String) -> Bool? { mutes[device] }

        func setMuted(_ muted: Bool, device: String) throws {
            guard mutes[device] != nil else { throw WireError.failed("gone") }
            mutes[device] = muted
        }
    }

    func lidMute() -> LidMute {
        let folder = FileManager.default.temporaryDirectory.appending(path: "blackhole-lid-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return LidMute(marker: folder.appending(path: "lid-muted").path)
    }

    @Test func theLidMuteGivesBackExactlyWhatItTook() {
        var mute = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (mute.marker as NSString).deletingLastPathComponent) }
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": false, "Headphones": false])
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes["BuiltInSpeakers"] == true && mute.taken == "BuiltInSpeakers")
        // Headphones plugged in to listen while the lid is closed become the default: left alone.
        outputs.current = "Headphones"
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes["Headphones"] == false)
        // The person mutes the headphones themselves; the lid opens: only the speakers it muted come back.
        outputs.mutes["Headphones"] = true
        mute.update(mute: false, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Headphones": true])
        #expect(mute.taken == nil)
    }

    @Test func anOutputAlreadyMutedWhenTheLidClosesIsLeftAndNothingElseIsMuted() {
        var mute = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (mute.marker as NSString).deletingLastPathComponent) }
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": true, "Headphones": false])
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(mute.taken == nil)
        // A later decision while the lid stays closed (the power source changed) with headphones now the default.
        outputs.current = "Headphones"
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": true, "Headphones": false])
        mute.update(mute: false, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": true, "Headphones": false], "nothing was taken, nothing given")
        // The next closing decides afresh.
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes["Headphones"] == true)
    }

    @Test func aHubThatCrashedGivesBackWhatTheLastOneTook() {
        var first = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (first.marker as NSString).deletingLastPathComponent) }
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": false, "Display": false])
        first.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        // The next hub starts with the lid open and a display's speakers as the default.
        outputs.current = "Display"
        var next = LidMute(marker: first.marker)
        next.update(mute: false, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Display": false])
        // A hub mutes the display's speakers and crashes; the next starts with the lid still closed: it doesn't mute
        // again on top, and gives back what the crashed one took when the lid opens.
        var crashed = LidMute(marker: first.marker)
        crashed.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        next = LidMute(marker: first.marker)
        next.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Display": true])
        next.update(mute: false, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Display": false])
    }

    @Test func aMuteAPhoneSetIsTheirs() {
        var mute = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (mute.marker as NSString).deletingLastPathComponent) }
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": false])
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        // A phone unmutes while the lid is closed: the hub doesn't mute again, and doesn't touch it when the lid opens.
        mute.handOver("BuiltInSpeakers")
        outputs.mutes["BuiltInSpeakers"] = false
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes["BuiltInSpeakers"] == false)
        outputs.mutes["BuiltInSpeakers"] = true
        mute.update(mute: false, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes["BuiltInSpeakers"] == true)
    }

    @Test func everyLidMuteOutcomeIsOneLineAndNothingRepeats() {
        var mute = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (mute.marker as NSString).deletingLastPathComponent) }
        var lines: [String] = []
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": true])
        // Already muted: left, said once, however often the hub decides again while the lid stays closed.
        for _ in 0..<3 { mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { lines.append($0) }) }
        #expect(lines == ["stay awake: the lid is closed; the speakers were already muted (or can't be), so they're left as they are"])
        // The lid opens: said once, and nothing more while it stays open.
        for _ in 0..<3 { mute.update(mute: false, outputs: outputs, ending: "the lid is open", log: { lines.append($0) }) }
        #expect(lines.count == 2 && lines[1].hasPrefix("stay awake: the lid is open; the speakers stay as they are"))
        // No output at all.
        outputs.current = nil
        lines = []
        for _ in 0..<2 { mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { lines.append($0) }) }
        #expect(lines == ["stay awake: the lid is closed; there is no sound output to mute"])
        // Muted, then the device is unplugged before the lid opens: nothing to give back, said once.
        mute.update(mute: false, outputs: outputs, ending: "the lid is open", log: { _ in })
        outputs.current = "Headphones"
        outputs.mutes = ["Headphones": false]
        lines = []
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { lines.append($0) })
        outputs.mutes = [:]
        for _ in 0..<2 { mute.update(mute: false, outputs: outputs, ending: "the lid is open", log: { lines.append($0) }) }
        #expect(lines == ["stay awake: the lid is closed, so the speakers are muted",
                          "stay awake: the lid is open; the speakers it muted are gone, so there is nothing to give back"])
        // The usual open gives back, in one line.
        outputs.mutes = ["Headphones": false]
        lines = []
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { lines.append($0) })
        for _ in 0..<2 { mute.update(mute: false, outputs: outputs, ending: "the lid is open", log: { lines.append($0) }) }
        #expect(lines == ["stay awake: the lid is closed, so the speakers are muted",
                          "stay awake: the lid is open; the speakers are back as they were"])
    }

    @Test func theLidLineSaysWhatStayAwakeDecided() {
        #expect(decide(lid: true).lidLine(closed: true, enabled: true) == "stay awake: lid closed; lid-close sleep is switched off")
        #expect(decide(lid: false).lidLine(closed: false, enabled: true) == "stay awake: lid opened; lid-close sleep is switched off")
        #expect(decide(armed: false, lid: true).lidLine(closed: true, enabled: true)
            == "stay awake: lid closed; sleep is normal: Needs one-time setup on the Mac")
        #expect(decide(enabled: false, lid: true).lidLine(closed: true, enabled: false)
            == "stay awake: lid closed; sleep is normal: the setting is off")
        #expect(decide(lid: true, power: Self.battery(5)).lidLine(closed: true, enabled: true)
            == "stay awake: lid closed; sleep is normal: Paused: battery under 10%")
    }

    @Test func theMuteEndingWithTheLidStillClosedIsNotLoggedAsTheLidOpening() {
        // Each way the mute ends while the lid stays closed, as the hub words it.
        let battery = decide(lid: true, power: Self.battery(5))
        #expect(battery.muteEnds(lidClosed: true, displayInUse: false, enabled: true)
            == "the lid is still closed, but sleep is normal: Paused: battery under 10%")
        #expect(decide(lid: true, display: true).muteEnds(lidClosed: true, displayInUse: true, enabled: true)
            == "the lid is still closed, but a display is in use")
        #expect(decide(lid: true, sleeping: true).muteEnds(lidClosed: true, displayInUse: false, enabled: true)
            == "the lid is still closed, but sleep is normal: Paused: the Mac is going to sleep")
        #expect(decide(enabled: false, lid: true).muteEnds(lidClosed: true, displayInUse: false, enabled: false)
            == "the lid is still closed, but sleep is normal: the setting is off")
        #expect(decide(lid: false).muteEnds(lidClosed: false, displayInUse: false, enabled: true) == "the lid is open")

        // The battery floor ends the mute with the lid closed: the line says so, and nowhere that the lid opened.
        var mute = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (mute.marker as NSString).deletingLastPathComponent) }
        var lines: [String] = []
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": false])
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { lines.append($0) })
        let ending = battery.muteEnds(lidClosed: true, displayInUse: false, enabled: true)
        mute.update(mute: battery.muteOutput, outputs: outputs, ending: ending, log: { lines.append($0) })
        #expect(lines == ["stay awake: the lid is closed, so the speakers are muted",
                          "stay awake: the lid is still closed, but sleep is normal: Paused: battery under 10%; "
                              + "the speakers are back as they were"])
        #expect(!lines.contains { $0.contains("lid is open") })
        // The hub quitting with nothing of the lid's to give back.
        outputs.mutes["BuiltInSpeakers"] = true
        lines = []
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { lines.append($0) })
        mute.update(mute: false, outputs: outputs, ending: "the hub stops", log: { lines.append($0) })
        #expect(lines.last == "stay awake: the hub stops; the speakers stay as they are, with nothing of the lid's to give back")
    }

    @Test func theHubAsksPmsetAgainWhenToldTo() {
        // Unarmed (the last try was refused): a changed decision alone doesn't run pmset, a retry does: at start, a
        // setting changed, the menu opened, or the setup rule's folder changed.
        #expect(!StayAwakePolicy.runsPmset(lidClosed: false, retry: false, wanted: true, asked: false, armed: false))
        #expect(StayAwakePolicy.runsPmset(lidClosed: false, retry: true, wanted: true, asked: true, armed: false))
        // Armed: whenever the decision changes, and not again while it holds.
        #expect(StayAwakePolicy.runsPmset(lidClosed: true, retry: false, wanted: false, asked: true, armed: true))
        #expect(!StayAwakePolicy.runsPmset(lidClosed: true, retry: false, wanted: true, asked: true, armed: true))
        // Not tried yet: the first decision runs it.
        #expect(StayAwakePolicy.runsPmset(lidClosed: false, retry: false, wanted: true, asked: nil, armed: nil))
        // A Mac without a lid: never.
        #expect(!StayAwakePolicy.runsPmset(lidClosed: nil, retry: true, wanted: true, asked: nil, armed: true))
    }

    @Test func aPhoneSettingAnotherOutputsMuteLeavesTheLidsToGiveBack() {
        var mute = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (mute.marker as NSString).deletingLastPathComponent) }
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": false, "Headphones": false])
        mute.update(mute: true, outputs: outputs, ending: "the lid is open", log: { _ in })
        // Headphones become the default and a phone mutes them: the speakers' mute is still the lid's.
        outputs.current = "Headphones"
        outputs.mutes["Headphones"] = true
        mute.handOver("Headphones")
        #expect(mute.taken == "BuiltInSpeakers")
        mute.update(mute: false, outputs: outputs, ending: "the lid is open", log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Headphones": true])
    }
}
