import Foundation
import Security

/// Where the hub keeps its files: ~/.blackhole (owner-only).
enum HubPaths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let root = "\(home)/.blackhole"
    static let token = "\(root)/token"
    static let config = "\(root)/config.json"
    static let renewState = "\(root)/renew/state.json"
    static let renewLock = "\(root)/renew/lock"
    /// Present while automatic renewal is switched off (renew-check.sh then does nothing).
    static let renewAutoOff = "\(root)/renew/auto-off"
    /// Present while the hub keeps the output muted for a closed lid, so the mute is put back even after a crash.
    static let lidMuted = "\(root)/lid-muted"

    static func prepare() {
        let fm = FileManager.default
        for dir in [root, "\(root)/renew"] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root)
    }
}

/// The hub's settings, kept in ~/.blackhole/config.json. Missing keys take their defaults.
struct HubConfig: Codable {
    /// This Mac's stable id for the phones, made once.
    var id: String = UUID().uuidString
    var port: Int = WireProtocol.defaultPort
    /// Also listen on the Mac's LAN addresses (the tailnet and this Mac are always on). LAN devices need the token.
    var listenOnLAN: Bool = false
    /// The Blackhole repository, so the hub can run its renewal script.
    var repoPath: String?
    /// The live screen in the app: when off, the hub doesn't capture the screen at all.
    var screenSharing: Bool = true
    /// Link iPhones and iPads signed in to this Mac's Tailscale account without the pairing token.
    var autoLink: Bool = true
    /// Keep running with the lid closed (once the Mac has had its one-time setup).
    var stayAwake: Bool = true
    /// The lock is on: it comes back when the hub starts again.
    var locked: Bool = false
    var linkedDevices: [LinkedDevice] = []

    static func load(from path: String = HubPaths.config) -> HubConfig {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = FileManager.default.contents(atPath: path),
              let decoded = try? decoder.decode(HubConfig.self, from: data) else { return HubConfig() }
        return decoded
    }

    func save(to path: String = HubPaths.config) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return }
        let url = URL(fileURLWithPath: path)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Records a device that got in: true the first time this Mac sees it.
    mutating func link(_ device: TailnetIdentity, at now: Date) -> Bool {
        if let index = linkedDevices.firstIndex(where: { $0.id == device.stableID }) {
            linkedDevices[index].name = device.name
            linkedDevices[index].lastSeen = now
            return false
        }
        linkedDevices.append(LinkedDevice(id: device.stableID, name: device.name, firstSeen: now, lastSeen: now))
        return true
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? WireProtocol.defaultPort
        listenOnLAN = try c.decodeIfPresent(Bool.self, forKey: .listenOnLAN) ?? false
        repoPath = try c.decodeIfPresent(String.self, forKey: .repoPath)
        screenSharing = try c.decodeIfPresent(Bool.self, forKey: .screenSharing) ?? true
        autoLink = try c.decodeIfPresent(Bool.self, forKey: .autoLink) ?? true
        stayAwake = try c.decodeIfPresent(Bool.self, forKey: .stayAwake) ?? true
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        linkedDevices = (try? c.decodeIfPresent([LinkedDevice].self, forKey: .linkedDevices)) ?? []
    }
}

/// A device that got in, by Tailscale's stable node id.
struct LinkedDevice: Codable, Equatable, Identifiable {
    var id: String
    /// Its name as Tailscale shows it.
    var name: String
    var firstSeen: Date
    var lastSeen: Date
}

/// The pairing token: 32 random bytes, hex, in ~/.blackhole/token (0600). The iPhone build carries the same token.
enum PairingToken {
    static func loadOrCreate() -> String {
        if let data = FileManager.default.contents(atPath: HubPaths.token) {
            let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count >= 32 { return value }
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        FileManager.default.createFile(atPath: HubPaths.token, contents: Data((token + "\n").utf8),
                                       attributes: [.posixPermissions: 0o600])
        return token
    }
}
