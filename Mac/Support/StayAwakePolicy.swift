import Foundation

/// "Stay awake with the lid closed": whether lid-close sleep should be switched off now, whether the speakers should
/// be muted, and what to tell the phone. macOS only keeps a closed laptop awake with sleep switched off altogether
/// (`pmset disablesleep`), and that has to be set before the lid closes, so it is on whenever the setting is on and
/// nothing below holds it back. The speakers are muted while the lid is closed, unless a display is in use at the Mac
/// (someone working on an external display with the lid closed). A Mac that can't sleep in a bag gets hot and flat:
/// on battery at or under 10% it sleeps normally again until it charges or is back over 15%.
struct StayAwakePolicy: Equatable {
    struct Input: Equatable {
        /// The setting.
        var enabled: Bool
        /// The one-time setup is done: the hub may switch sleep off.
        var armed: Bool
        /// Nil on a Mac without a lid; the policy then leaves sleep alone.
        var lidClosed: Bool?
        var power: PowerInfo
        /// A sleep asked for from the phone is under way.
        var sleepRequested = false
        /// A display other than the built-in one is connected.
        var displayInUse = false
    }

    /// Switch lid-close sleep off (the hub asks for this even before it knows it is armed: the answer tells it).
    var disableSleep: Bool
    /// Sleep is off now (asked for and armed).
    var active: Bool
    /// Mute the output: the lid is closed while sleep is off, and no display is in use.
    var muteOutput: Bool
    /// The battery floor holds it back; carry it into the next decision.
    var batteryPaused: Bool
    /// Why it is on but not active, for a person.
    var note: String?

    static let floor = 10
    static let recovered = 15

    static func decide(_ input: Input, wasPaused: Bool) -> StayAwakePolicy {
        let power = input.power
        var paused = false
        if let percent = power.batteryPercent, !power.onAC, power.charging != true {
            paused = wasPaused ? percent <= recovered : percent <= floor
        }
        let disable = input.enabled && input.lidClosed != nil && !paused && !input.sleepRequested
        let active = disable && input.armed
        var note: String?
        if input.enabled, input.lidClosed != nil {
            if paused {
                note = "Paused: battery under \(floor)%"
            } else if input.sleepRequested {
                note = "Paused: the Mac is going to sleep"
            } else if !input.armed {
                note = "Needs one-time setup on the Mac"
            }
        }
        return StayAwakePolicy(disableSleep: disable, active: active,
                               muteOutput: active && input.lidClosed == true && !input.displayInUse,
                               batteryPaused: paused, note: note)
    }

    /// The log's line when the lid closes or opens: whether sleep is switched off, and why not when it isn't.
    func lidLine(closed: Bool, enabled: Bool) -> String {
        let lid = closed ? "lid closed" : "lid opened"
        if active { return "stay awake: \(lid); lid-close sleep is switched off" }
        return "stay awake: \(lid); sleep is normal: \(whyNormal(enabled: enabled))"
    }

    /// What ends the lid's mute when it isn't wanted any more, for the log (`LidMute`): the lid opened, or, with the
    /// lid still closed, what holds the mute back.
    func muteEnds(lidClosed: Bool?, displayInUse: Bool, enabled: Bool) -> String {
        guard lidClosed == true else { return "the lid is open" }
        if active, displayInUse { return "the lid is still closed, but a display is in use" }
        return "the lid is still closed, but sleep is normal: \(whyNormal(enabled: enabled))"
    }

    private func whyNormal(enabled: Bool) -> String {
        enabled ? note ?? "nothing holds it back" : "the setting is off"
    }

    /// Whether the hub runs pmset now: never on a Mac without a lid; when the decision changed, unless the last try
    /// was refused; and always when asked to try again (at start, the setting changed, the menu opened while unarmed,
    /// the setup rule's folder changed), as only pmset's answer tells whether the rule is there.
    static func runsPmset(lidClosed: Bool?, retry: Bool, wanted: Bool, asked: Bool?, armed: Bool?) -> Bool {
        lidClosed != nil && (retry || (wanted != asked && armed != false))
    }
}
