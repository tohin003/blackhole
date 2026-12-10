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
}
