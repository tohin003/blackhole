import Foundation

/// The Mac's sound outputs, as the lid-closed mute needs them: `SystemSoundOutputs` on the Mac, a fake in the tests.
/// A device is named by its CoreAudio UID, which stays the same across restarts of the hub and of the Mac.
protocol SoundOutputs {
    /// The default output's UID; nil when there is none.
    var current: String? { get }
    /// Nil when the device is gone or can't be muted.
    func muted(_ device: String) -> Bool?
    func setMuted(_ muted: Bool, device: String) throws
}

/// The mute while the lid is closed and the Mac stays awake, which gives back exactly what it took. When the lid
/// closes it mutes the default output, if that is playing, and writes its UID to a marker file (so a hub that crashed
/// gives it back when it starts again). It decides once per closing: an output that becomes the default later
/// (headphones plugged in to listen) is left alone. When the lid opens, only the device it muted is unmuted, wherever
/// the default output is by then.
struct LidMute {
    let marker: String
    /// This closing's mute was decided: taken, left (the output was muted already), or handed to a phone.
    private var decided = false

    init(marker: String) {
        self.marker = marker
    }

    /// The device it muted and hasn't given back.
    var taken: String? {
        FileManager.default.contents(atPath: marker).map { String(decoding: $0, as: UTF8.self) }
    }

    /// `ending`: what ends the mute when it isn't wanted (the lid opened, the hub stops, ...), for the log.
    mutating func update(mute: Bool, outputs: SoundOutputs, ending: String, log: (String) -> Void = { Log.info($0) }) {
        guard mute else {
            let wasDecided = decided
            decided = false
            giveBack(outputs, said: wasDecided, ending: ending, log: log)
            return
        }
        guard !decided else { return }
        decided = true
        // Already muted (or no output): left as it is, and as it is when the lid opens.
        guard taken == nil else { return log("stay awake: the lid is closed; the speakers are still muted from before") }
        guard let device = outputs.current else {
            return log("stay awake: the lid is closed; there is no sound output to mute")
        }
        guard outputs.muted(device) == false else {
            return log("stay awake: the lid is closed; the speakers were already muted (or can't be), so they're left as they are")
        }
        FileManager.default.createFile(atPath: marker, contents: Data(device.utf8))
        do {
            try outputs.setMuted(true, device: device)
            log("stay awake: the lid is closed, so the speakers are muted")
        } catch {
            try? FileManager.default.removeItem(atPath: marker)
            Log.warn("stay awake: couldn't mute the speakers: \((error as? WireError)?.message ?? error.localizedDescription)")
        }
    }

    /// A phone set the mute of `device` (`mac.levels`, the default output) while the lid is closed. If that is the
    /// device the lid muted, the mute is theirs from now on, and isn't undone when the lid opens; another device's
    /// leaves the lid's to give back.
    mutating func handOver(_ device: String?) {
        decided = true
        guard let device, device == taken else { return }
        try? FileManager.default.removeItem(atPath: marker)
    }

    /// `said`: this closing's mute was decided, so what was left as it was says so once.
    private func giveBack(_ outputs: SoundOutputs, said: Bool, ending: String, log: (String) -> Void) {
        guard let device = taken else {
            if said { log("stay awake: \(ending); the speakers stay as they are, with nothing of the lid's to give back") }
            return
        }
        try? FileManager.default.removeItem(atPath: marker)
        // Gone (unplugged) or from a hub that didn't write which: nothing to give back.
        guard !device.isEmpty, outputs.muted(device) != nil else {
            return log("stay awake: \(ending); the speakers it muted are gone, so there is nothing to give back")
        }
        do {
            try outputs.setMuted(false, device: device)
            log("stay awake: \(ending); the speakers are back as they were")
        } catch {
            Log.warn("stay awake: couldn't unmute the speakers: \((error as? WireError)?.message ?? error.localizedDescription)")
        }
    }
}
