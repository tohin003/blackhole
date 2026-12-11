import Foundation

// Request parameters and results, one struct per method. Both sides compile this file.

nonisolated public struct HelloParams: Codable, Sendable {
    public var protocolVersion: Int
    /// "control" for the main connection, "screen" for the screen stream, "audio" for the Mac's sound.
    public var channel: String
    public var device: String
    /// The pairing token, when the phone holds one for this Mac. Without one, the Mac may still accept the device
    /// by its Tailscale identity; otherwise `hello` fails with `unauthorized`.
    public var token: String?
    /// When the iPhone app's signing ends (control channel only).
    public var appExpires: Date?
    /// "iOS".
    public var platform: String?

    public init(protocolVersion: Int = WireProtocol.version, channel: String, device: String, token: String? = nil,
                appExpires: Date? = nil, platform: String? = nil) {
        self.protocolVersion = protocolVersion
        self.channel = channel
        self.device = device
        self.token = token
        self.appExpires = appExpires
        self.platform = platform
    }
}

nonisolated public struct HelloResult: Codable, Sendable {
    public var hub: HubInfo

    public init(hub: HubInfo) {
        self.hub = hub
    }
}

nonisolated public struct ScreenInputParams: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case click, doubleClick, rightClick, move, drag, scroll, type, key
        /// A live drag (double-tap and drag on the phone): the button down at `x`, `y`; the pointer to each move's;
        /// the button up at the end's. An older hub rejects them, and the phone then sends one `drag` at the end.
        case dragStart, dragMove, dragEnd
        /// One key (`keyCode`) going down or coming up. Modifier keys are keys too: a phone's held modifiers apply to
        /// everything it sends until they come up, and the Mac lets go of every key a phone holds when it leaves.
        case keyDown, keyUp
        /// One press and release of a media or system key (`systemKey`).
        case systemKey
    }

    public var displayId: UInt32
    public var action: Action
    /// Position in the display, 0...1 from the top-left corner.
    public var x: Double?
    public var y: Double?
    /// Drag end point (0...1).
    public var toX: Double?
    public var toY: Double?
    /// Scroll amounts in points.
    public var dx: Double?
    public var dy: Double?
    public var text: String?
    /// A key name: "return", "escape", "tab", "delete", "space", "up", "down", "left", "right", letters and digits.
    public var key: String?
    /// "cmd", "shift", "option", "control" (and, from the keyboard slice on, "fn" and "capslock").
    public var modifiers: [String]?
    /// For a click: which click of a run this is. 2 is the second click of a double click, sent as a mouse sends it.
    public var clickCount: Int?
    /// A live drag's start: whether a still hold picked it up (false: the finger moved first). Only for the hub's log;
    /// nil from an older phone.
    public var pickedUp: Bool?
    /// For `keyDown` and `keyUp`: the macOS virtual key code (`kVK_*`, a position on an ANSI keyboard whatever the
    /// Mac's layout). Command 55 and 54, shift 56 and 60, option 58 and 61, control 59 and 62, fn 63, caps lock 57.
    public var keyCode: UInt16?
    /// A `keyDown` sent again while the key is still held.
    public var isRepeat: Bool?
    /// For `systemKey`: "brightnessUp", "brightnessDown", "keyboardBrightnessUp", "keyboardBrightnessDown",
    /// "missionControl", "launchpad", "playPause", "next", "previous", "mute", "volumeUp", "volumeDown", "eject".
    public var systemKey: String?

    public init(displayId: UInt32, action: Action, x: Double? = nil, y: Double? = nil, toX: Double? = nil,
                toY: Double? = nil, dx: Double? = nil, dy: Double? = nil, text: String? = nil, key: String? = nil,
                modifiers: [String]? = nil, clickCount: Int? = nil, pickedUp: Bool? = nil, keyCode: UInt16? = nil,
                isRepeat: Bool? = nil, systemKey: String? = nil) {
        self.clickCount = clickCount
        self.pickedUp = pickedUp
        self.keyCode = keyCode
        self.isRepeat = isRepeat
        self.systemKey = systemKey
        self.displayId = displayId
        self.action = action
        self.x = x
        self.y = y
        self.toX = toX
        self.toY = toY
        self.dx = dx
        self.dy = dy
        self.text = text
        self.key = key
        self.modifiers = modifiers
    }
}

nonisolated public struct ScreenSpaceParams: Codable, Sendable {
    public var displayId: UInt32
    /// Move to this Space index on the display, or by `step` (-1 left, +1 right), or "missionControl".
    public var targetIndex: Int?
    public var step: Int?
    public var missionControl: Bool?

    public init(displayId: UInt32, targetIndex: Int? = nil, step: Int? = nil, missionControl: Bool? = nil) {
        self.displayId = displayId
        self.targetIndex = targetIndex
        self.step = step
        self.missionControl = missionControl
    }
}

nonisolated public struct ScreenStartParams: Codable, Sendable {
    public var displayId: UInt32?
    /// Longest side in pixels of the frames sent.
    public var maxPixels: Int
    public var fps: Int
    /// JPEG quality 0...1.
    public var quality: Double
    /// "hevc", "h264" or "jpeg". Nil means JPEG (phones from before the video codecs). The hub falls back from HEVC
    /// to H.264 to JPEG if an encoder can't start, and the frames' kind and codec byte say what was chosen.
    public var codec: String?
    /// Target bits per second for HEVC and H.264; the hub may go lower when the link backs up.
    public var bitrate: Int?
    /// The phone passed its 4:4:4 decode test: HEVC may use 4:4:4 chroma.
    public var chroma444: Bool?
    /// The phone draws the pointer itself: the hub leaves it out of the picture and sends `CursorPositionMessage`s
    /// and `CursorShapeMessage`s.
    public var cursor: Bool?
    /// The person tapped "start again" on the stopped notice: undoes a stop made at the Mac (`WireError.stopped`).
    /// Only then; a phone's own reconnects leave it out.
    public var resume: Bool?

    public init(displayId: UInt32?, maxPixels: Int = 1600, fps: Int = 8, quality: Double = 0.6, codec: String? = nil,
                bitrate: Int? = nil, chroma444: Bool? = nil, cursor: Bool? = nil, resume: Bool? = nil) {
        self.displayId = displayId
        self.maxPixels = maxPixels
        self.fps = fps
        self.quality = quality
        self.codec = codec
        self.bitrate = bitrate
        self.chroma444 = chroma444
        self.cursor = cursor
        self.resume = resume
    }
}

/// `screen.feedback`, from the phone on its screen connection, no reply: sent with every decoded video frame and at
/// least every 20 ms while streaming (which keeps the Wi-Fi awake in that direction too).
nonisolated public struct ScreenFeedback: Codable, Sendable, Equatable {
    /// The sequence number of the newest frame decoded and shown, if any yet.
    public var sequence: UInt32?
    /// Long-term reference tokens of the frames decoded since the last feedback.
    public var ltrTokens: [UInt32]
    /// The phone lost its place (a sequence gap or a decode error): it needs a frame marked `refresh`. With no
    /// `sequence` (nothing decoded yet, say a new decoder), or when a refresh sent half a second ago hasn't moved
    /// `sequence` past it, the hub sends a keyframe instead.
    public var refresh: Bool
    /// Picture bytes received since the last feedback, and over how many milliseconds, for the hub's bitrate.
    public var receivedBytes: Int?
    public var intervalMs: Double?
    /// How long the newest frame took to decode, in milliseconds.
    public var decodeMs: Double?
    /// Over UDP: how many frames the phone's transport has given up so far (a running count). A loss reported after a
    /// refresh went out may be that refresh: the hub asks for another refresh at once rather than a keyframe later.
    public var lost: Int?

    public init(sequence: UInt32?, ltrTokens: [UInt32] = [], refresh: Bool = false, receivedBytes: Int? = nil,
                intervalMs: Double? = nil, decodeMs: Double? = nil, lost: Int? = nil) {
        self.sequence = sequence
        self.ltrTokens = ltrTokens
        self.refresh = refresh
        self.receivedBytes = receivedBytes
        self.intervalMs = intervalMs
        self.decodeMs = decodeMs
        self.lost = lost
    }
}

/// How the Mac's sound arrives: the answer to `screen.audio`.
nonisolated public struct MacAudioFormat: Codable, Sendable, Equatable {
    /// "aac" (AAC-LC), "aac-eld" (AAC-ELD, for phones that ask for it) or "opus" (over UDP).
    public var codec: String
    public var sampleRate: Double
    public var channels: Int
    public var framesPerPacket: Int
    /// The encoder's magic cookie, which the decoder needs.
    public var magicCookie: Data
    /// The sound comes as `TimedAudioMessage`s, each with its capture time (hubs from step 2 on, to phones that ask).
    public var timed: Bool?

    public init(codec: String, sampleRate: Double, channels: Int, framesPerPacket: Int, magicCookie: Data,
                timed: Bool? = nil) {
        self.codec = codec
        self.sampleRate = sampleRate
        self.channels = channels
        self.framesPerPacket = framesPerPacket
        self.magicCookie = magicCookie
        self.timed = timed
    }
}

/// The Mac's output volume and a display's brightness, 0...1; nil where the Mac can't change one.
nonisolated public struct MacLevels: Codable, Sendable, Equatable {
    public var volume: Double?
    public var muted: Bool?
    public var brightness: Double?

    public init(volume: Double?, muted: Bool?, brightness: Double?) {
        self.volume = volume
        self.muted = muted
        self.brightness = brightness
    }
}

/// `mac.levels`: what to change (nothing, to read them); brightness is the given display's, else the main one's.
nonisolated public struct MacLevelsParams: Codable, Sendable {
    public var displayId: UInt32?
    public var volume: Double?
    public var muted: Bool?
    public var brightness: Double?

    public init(displayId: UInt32?, volume: Double? = nil, muted: Bool? = nil, brightness: Double? = nil) {
        self.displayId = displayId
        self.volume = volume
        self.muted = muted
        self.brightness = brightness
    }
}

/// `{enabled}`: turns the Mac's screen sharing (the live feed), the lock (`screen.privacy`), automatic renewal
/// (`mac.renewAuto`) or staying awake with the lid closed (`mac.stayAwake`) on or off.
nonisolated public struct ScreenSharingParams: Codable, Sendable {
    public var enabled: Bool

    public init(enabled: Bool) {
        self.enabled = enabled
    }
}

/// `mac.power`.
nonisolated public struct MacPowerParams: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        /// `displayWake` also gives a watching phone a picture again.
        case displaySleep, displayWake, sleep, restart, shutDown
    }

    public var action: Action

    public init(action: Action) {
        self.action = action
    }
}

/// `mac.clipboard.get`'s answer (nil: the clipboard holds no text) and `mac.clipboard.set`'s parameters.
nonisolated public struct ClipboardText: Codable, Sendable, Equatable {
    public var text: String?

    public init(text: String?) {
        self.text = text
    }
}

nonisolated public struct PermissionParams: Codable, Sendable {
    /// "screen" or "accessibility": shows macOS's own request, or opens the right Settings pane.
    public var kind: String

    public init(kind: String) {
        self.kind = kind
    }
}

nonisolated public struct ToastEvent: Codable, Sendable {
    public var message: String
    public var level: String

    public init(message: String, level: String) {
        self.message = message
        self.level = level
    }
}

nonisolated public struct Empty: Codable, Sendable {
    public init() {}
}

nonisolated public struct OKResult: Codable, Sendable {
    public var ok: Bool
    public var message: String?

    public init(ok: Bool = true, message: String? = nil) {
        self.ok = ok
        self.message = message
    }
}
