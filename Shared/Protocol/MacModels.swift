import Foundation

/// A display attached to the Mac, with its Spaces.
nonisolated public struct DisplayInfo: Codable, Sendable, Identifiable, Hashable {
    public var id: UInt32
    public var name: String
    /// Size in points.
    public var width: Double
    public var height: Double
    public var isMain: Bool
    public var spaces: [SpaceInfo]

    public init(id: UInt32, name: String, width: Double, height: Double, isMain: Bool, spaces: [SpaceInfo]) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.isMain = isMain
        self.spaces = spaces
    }

    public var currentSpaceIndex: Int? { spaces.firstIndex { $0.isCurrent } }
}

/// One Space (desktop or full-screen app) on a display.
nonisolated public struct SpaceInfo: Codable, Sendable, Identifiable, Hashable {
    public var id: UInt64
    public var index: Int
    public var isFullscreen: Bool
    public var isCurrent: Bool
    /// For a full-screen Space: the app and window shown in it.
    public var title: String?

    public init(id: UInt64, index: Int, isFullscreen: Bool, isCurrent: Bool, title: String?) {
        self.id = id
        self.index = index
        self.isFullscreen = isFullscreen
        self.isCurrent = isCurrent
        self.title = title
    }
}

/// What the Mac side can and can't do right now.
nonisolated public struct HubInfo: Codable, Sendable, Hashable {
    public var macName: String
    public var user: String
    public var version: String
    public var tailscaleName: String?
    public var tailscaleIP: String?
    public var port: Int
    public var screenRecording: Bool
    public var accessibility: Bool
    public var renewal: RenewalInfo?
    public var clients: Int
    /// Whether the live screen is switched on in Blackhole (nil from an older hub: on).
    public var screenSharing: Bool?
    /// Whether the lock (the privacy screen) covers the Mac's displays (nil from an older hub, which has none).
    public var privacyScreen: Bool?
    /// This Mac's stable id, made once and kept in its config: the phone keys a Mac by it.
    public var id: String?
    /// "laptop" or "desktop".
    public var kind: String?
    /// The hardware model a person would recognise, e.g. "MacBook Air".
    public var model: String?
    /// e.g. "27.0".
    public var osVersion: String?
    public var power: PowerInfo?
    /// Nil on a Mac without a lid.
    public var lidClosed: Bool?
    public var stayAwake: StayAwakeInfo?
    /// Not pushed with the `hub` event when it changes: ask `mac.status` for a fresh one.
    public var load: LoadInfo?
    /// Whether this Mac links devices on the same Tailscale account by itself.
    public var autoLink: Bool?
    /// The Mac's own output (its speakers, or whatever plays its sound), as in `mac.levels`; nil where it has none.
    /// The `hub` event is pushed when either changes. Neither touches the sound the phone plays.
    public var volume: Double?
    public var muted: Bool?

    public init(macName: String, user: String, version: String, tailscaleName: String?, tailscaleIP: String?, port: Int,
                screenRecording: Bool, accessibility: Bool, renewal: RenewalInfo?, clients: Int, screenSharing: Bool? = nil, privacyScreen: Bool? = nil,
                id: String? = nil, kind: String? = nil, model: String? = nil, osVersion: String? = nil, power: PowerInfo? = nil,
                lidClosed: Bool? = nil, stayAwake: StayAwakeInfo? = nil, load: LoadInfo? = nil, autoLink: Bool? = nil,
                volume: Double? = nil, muted: Bool? = nil) {
        self.macName = macName
        self.user = user
        self.version = version
        self.tailscaleName = tailscaleName
        self.tailscaleIP = tailscaleIP
        self.port = port
        self.screenRecording = screenRecording
        self.accessibility = accessibility
        self.renewal = renewal
        self.clients = clients
        self.screenSharing = screenSharing
        self.privacyScreen = privacyScreen
        self.id = id
        self.kind = kind
        self.model = model
        self.osVersion = osVersion
        self.power = power
        self.lidClosed = lidClosed
        self.stayAwake = stayAwake
        self.load = load
        self.autoLink = autoLink
        self.volume = volume
        self.muted = muted
    }
}

/// The Mac's power source. Battery level isn't pushed when it changes: ask `mac.status`.
nonisolated public struct PowerInfo: Codable, Sendable, Hashable {
    /// Nil on a Mac without a battery.
    public var batteryPercent: Int?
    public var charging: Bool?
    public var onAC: Bool

    public init(batteryPercent: Int?, charging: Bool?, onAC: Bool) {
        self.batteryPercent = batteryPercent
        self.charging = charging
        self.onAC = onAC
    }
}

/// "Stay awake with the lid closed".
nonisolated public struct StayAwakeInfo: Codable, Sendable, Hashable {
    /// The setting (default on).
    public var enabled: Bool
    /// This Mac has had its one-time admin setup, so the setting can take effect.
    public var armed: Bool
    /// Lid-close sleep is switched off right now.
    public var active: Bool
    /// Why it is on but not active, in words for a person.
    public var note: String?

    public init(enabled: Bool, armed: Bool, active: Bool, note: String?) {
        self.enabled = enabled
        self.armed = armed
        self.active = active
        self.note = note
    }
}

/// How busy the Mac is. Not pushed when it changes: ask `mac.status`.
nonisolated public struct LoadInfo: Codable, Sendable, Hashable {
    /// Over the last minute.
    public var loadAverage: Double
    public var cpuCount: Int
    /// "normal", "warning" or "critical".
    public var memoryPressure: String

    public init(loadAverage: Double, cpuCount: Int, memoryPressure: String) {
        self.loadAverage = loadAverage
        self.cpuCount = cpuCount
        self.memoryPressure = memoryPressure
    }
}

/// Another Mac on the tailnet signed in as the same person (`tailnet.peers`).
nonisolated public struct TailnetPeer: Codable, Sendable, Hashable {
    /// The computer's name as Tailscale shows it.
    public var name: String
    /// MagicDNS name, no trailing dot.
    public var dnsName: String?
    /// Its tailnet IPv4.
    public var ip: String
    public var online: Bool

    public init(name: String, dnsName: String?, ip: String, online: Bool) {
        self.name = name
        self.dnsName = dnsName
        self.ip = ip
        self.online = online
    }
}

/// The iPhone app's signing, as the renewal script last recorded it.
nonisolated public struct RenewalInfo: Codable, Sendable, Hashable {
    public var installedAt: Date?
    public var expiresAt: Date?
    public var lastAttempt: Date?
    public var lastResult: String?
    public var lastSucceeded: Bool?
    public var running: Bool
    /// Renews by itself before the 7 days run out (nil from an older hub: on).
    public var autoRenew: Bool?
    /// Who started the last try: "auto", "menu", "phone", "manual".
    public var lastReason: String?

    public init(installedAt: Date?, expiresAt: Date?, lastAttempt: Date?, lastResult: String?, lastSucceeded: Bool?,
                running: Bool, autoRenew: Bool? = nil, lastReason: String? = nil) {
        self.installedAt = installedAt
        self.expiresAt = expiresAt
        self.lastAttempt = lastAttempt
        self.lastResult = lastResult
        self.lastSucceeded = lastSucceeded
        self.running = running
        self.autoRenew = autoRenew
        self.lastReason = lastReason
    }
}
