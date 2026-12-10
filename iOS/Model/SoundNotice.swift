import Foundation

/// Play Mac Sound on iPhone is on for every Mac until the person turns it off for one; this is where that's kept.
nonisolated enum SoundPreference {
    static func key(_ macID: String) -> String { "sound.play.\(macID)" }
}

/// Tells real sound starting from the stream merely running: true for the first audible buffer after a pause (or ever).
/// A gap with no buffers at all counts as quiet too, since the Mac may send nothing while it's silent.
nonisolated struct SoundStartDetector {
    /// Peak sample (0...1) above which a buffer is heard: about −50 dBFS.
    var threshold: Float = 0.003
    /// How long the quiet must last before sound counts as starting again.
    var pause: Double = 4

    private var lastAudible: Double?

    /// One buffer's peak, at `time` seconds. True when it starts the sound.
    mutating func feed(peak: Float, at time: Double) -> Bool {
        guard peak >= threshold else { return false }
        defer { lastAudible = time }
        guard let lastAudible else { return true }
        return time - lastAudible >= pause
    }
}

/// When the small "also playing on the Mac" pill shows: as the Mac's sound starts being heard here while the Mac's own
/// speakers play it too, and when someone unmutes the Mac while it's heard. Never again during the same stretch of
/// sound, once it has gone (by itself or dismissed).
nonisolated struct SoundNoticeRule {
    private(set) var showing = false

    /// The Mac's sound started being heard here. `macMuted`: as last read; nil when unknown (treated as not muted).
    mutating func soundStarted(macMuted: Bool?) {
        if macMuted != true { showing = true }
    }

    /// The Mac's mute changed (read from the Mac, or set from this phone). Muting leaves a showing pill be: it may be
    /// the pill's own switch, under the finger.
    mutating func macMuteChanged(muted: Bool, wasMuted: Bool?, soundHeard: Bool) {
        if !muted, wasMuted == true, soundHeard { showing = true }
    }

    /// It went by itself, or the person put it away.
    mutating func dismiss() { showing = false }
}
