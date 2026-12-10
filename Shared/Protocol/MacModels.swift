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
    /// Whether the privacy screen covers the Mac's displays (nil from an older hub, which has none).
    public var privacyScreen: Bool?

    public init(macName: String, user: String, version: String, tailscaleName: String?, tailscaleIP: String?, port: Int,
                screenRecording: Bool, accessibility: Bool, renewal: RenewalInfo?, clients: Int, screenSharing: Bool? = nil, privacyScreen: Bool? = nil) {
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
