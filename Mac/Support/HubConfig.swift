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
    var port: Int = WireProtocol.defaultPort
    /// Also listen on the Mac's LAN addresses (the tailnet and this Mac are always on).
    var listenOnLAN: Bool = false
    /// Accept connections only from tailnet devices signed in as the same person as this Mac.
    var requireSameTailnetUser: Bool = true
    /// The Blackhole repository, so the hub can run its renewal script.
    var repoPath: String?
    /// The live screen in the app: when off, the hub doesn't capture the screen at all.
    var screenSharing: Bool = true

    static func load() -> HubConfig {
        guard let data = FileManager.default.contents(atPath: HubPaths.config),
              let decoded = try? JSONDecoder().decode(HubConfig.self, from: data) else { return HubConfig() }
        return decoded
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return }
        let url = URL(fileURLWithPath: HubPaths.config)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? WireProtocol.defaultPort
        listenOnLAN = try c.decodeIfPresent(Bool.self, forKey: .listenOnLAN) ?? false
        requireSameTailnetUser = try c.decodeIfPresent(Bool.self, forKey: .requireSameTailnetUser) ?? true
        repoPath = try c.decodeIfPresent(String.self, forKey: .repoPath)
        screenSharing = try c.decodeIfPresent(Bool.self, forKey: .screenSharing) ?? true
    }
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
