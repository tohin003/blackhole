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
        mute.update(mute: true, outputs: outputs, log: { _ in })
        #expect(outputs.mutes["BuiltInSpeakers"] == true && mute.taken == "BuiltInSpeakers")
        // Headphones plugged in to listen while the lid is closed become the default: left alone.
        outputs.current = "Headphones"
        mute.update(mute: true, outputs: outputs, log: { _ in })
        #expect(outputs.mutes["Headphones"] == false)
        // The person mutes the headphones themselves; the lid opens: only the speakers it muted come back.
        outputs.mutes["Headphones"] = true
        mute.update(mute: false, outputs: outputs, log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Headphones": true])
        #expect(mute.taken == nil)
    }

    @Test func anOutputAlreadyMutedWhenTheLidClosesIsLeftAndNothingElseIsMuted() {
        var mute = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (mute.marker as NSString).deletingLastPathComponent) }
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": true, "Headphones": false])
        mute.update(mute: true, outputs: outputs, log: { _ in })
        #expect(mute.taken == nil)
        // A later decision while the lid stays closed (the power source changed) with headphones now the default.
        outputs.current = "Headphones"
        mute.update(mute: true, outputs: outputs, log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": true, "Headphones": false])
        mute.update(mute: false, outputs: outputs, log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": true, "Headphones": false], "nothing was taken, nothing given")
        // The next closing decides afresh.
        mute.update(mute: true, outputs: outputs, log: { _ in })
        #expect(outputs.mutes["Headphones"] == true)
    }

    @Test func aHubThatCrashedGivesBackWhatTheLastOneTook() {
        var first = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (first.marker as NSString).deletingLastPathComponent) }
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": false, "Display": false])
        first.update(mute: true, outputs: outputs, log: { _ in })
        // The next hub starts with the lid open and a display's speakers as the default.
        outputs.current = "Display"
        var next = LidMute(marker: first.marker)
        next.update(mute: false, outputs: outputs, log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Display": false])
        // A hub mutes the display's speakers and crashes; the next starts with the lid still closed: it doesn't mute
        // again on top, and gives back what the crashed one took when the lid opens.
        var crashed = LidMute(marker: first.marker)
        crashed.update(mute: true, outputs: outputs, log: { _ in })
        next = LidMute(marker: first.marker)
        next.update(mute: true, outputs: outputs, log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Display": true])
        next.update(mute: false, outputs: outputs, log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Display": false])
    }

    @Test func aMuteAPhoneSetIsTheirs() {
        var mute = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (mute.marker as NSString).deletingLastPathComponent) }
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": false])
        mute.update(mute: true, outputs: outputs, log: { _ in })
        // A phone unmutes while the lid is closed: the hub doesn't mute again, and doesn't touch it when the lid opens.
        mute.handOver("BuiltInSpeakers")
        outputs.mutes["BuiltInSpeakers"] = false
        mute.update(mute: true, outputs: outputs, log: { _ in })
        #expect(outputs.mutes["BuiltInSpeakers"] == false)
        outputs.mutes["BuiltInSpeakers"] = true
        mute.update(mute: false, outputs: outputs, log: { _ in })
        #expect(outputs.mutes["BuiltInSpeakers"] == true)
    }

    @Test func aPhoneSettingAnotherOutputsMuteLeavesTheLidsToGiveBack() {
        var mute = lidMute()
        defer { try? FileManager.default.removeItem(atPath: (mute.marker as NSString).deletingLastPathComponent) }
        let outputs = Outputs(current: "BuiltInSpeakers", ["BuiltInSpeakers": false, "Headphones": false])
        mute.update(mute: true, outputs: outputs, log: { _ in })
        // Headphones become the default and a phone mutes them: the speakers' mute is still the lid's.
        outputs.current = "Headphones"
        outputs.mutes["Headphones"] = true
        mute.handOver("Headphones")
        #expect(mute.taken == "BuiltInSpeakers")
        mute.update(mute: false, outputs: outputs, log: { _ in })
        #expect(outputs.mutes == ["BuiltInSpeakers": false, "Headphones": true])
    }
}
