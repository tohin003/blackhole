import Foundation
import Security

/// Where a Mac is and how to prove it's you: its tailnet names and its pairing token. The build carries the first
/// Mac's (Config/Local.xcconfig), which `Fleet` puts in the list once; a pairing link carries another's.
struct HubSettings: Equatable {
    var hosts: [String]
    var port: Int
    var token: String
    var macName: String

    /// The Mac that seeds the list, once: the one a build from before the list saved (`hub.*`, its token in the
    /// Keychain), else the one the build carries. `Fleet` then deletes the saved values (`forgetSaved`).
    static func load() -> HubSettings {
        let bundle = Bundle.main
        let defaults = UserDefaults.standard
        let builtHosts = (bundle.object(forInfoDictionaryKey: "BlackholeHosts") as? String ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.contains("$(") }
        let builtPort = Int(bundle.object(forInfoDictionaryKey: "BlackholePort") as? String ?? "") ?? WireProtocol.defaultPort
        let builtToken = (bundle.object(forInfoDictionaryKey: "BlackholeToken") as? String ?? "").trimmingCharacters(in: .whitespaces)
        let builtName = bundle.object(forInfoDictionaryKey: "BlackholeMacName") as? String ?? "Mac"

        let savedHosts = defaults.stringArray(forKey: "hub.hosts")
        let savedPort = defaults.integer(forKey: "hub.port")
        let savedName = defaults.string(forKey: "hub.macName")
        let savedToken = Keychain.read("hub.token")
        var hosts = savedHosts ?? builtHosts
        #if targetEnvironment(simulator)
        // The simulator shares the Mac's network, and a Mac can't reach its own tailnet address: use loopback.
        hosts.insert("127.0.0.1", at: 0)
        #endif
        return HubSettings(hosts: hosts,
                           port: savedPort > 0 ? savedPort : builtPort,
                           token: savedToken ?? (builtToken.contains("$(") ? "" : builtToken),
                           macName: savedName ?? (builtName.contains("$(") ? "Mac" : builtName))
    }

    /// Deletes what builds from before the list saved for their one Mac, so removing that Mac leaves no token behind.
    static func forgetSaved() {
        Keychain.delete("hub.token")
        for key in ["hub.hosts", "hub.port", "hub.macName"] { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// Reads blackhole://pair?hosts=a,b&port=7870&token=…&name=…
    static func fromPairingLink(_ url: URL) -> HubSettings? {
        guard url.scheme == "blackhole", url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        let hosts = (value("hosts") ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty }
        guard !hosts.isEmpty, let token = value("token"), token.count >= 32 else { return nil }
        return HubSettings(hosts: hosts, port: Int(value("port") ?? "") ?? WireProtocol.defaultPort, token: token,
                           macName: value("name") ?? "Mac")
    }
}

/// The token lives in the Keychain, never in UserDefaults.
enum Keychain {
    private static let service = Bundle.main.bundleIdentifier ?? "Blackhole"

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func write(_ account: String, _ value: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// When this build's signing ends (free provisioning lasts 7 days), read from the app's own profile.
enum SigningInfo {
    static let expiration: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        // The profile is a signed plist; the plist itself sits in the middle as plain XML.
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "<?xml"), let end = text.range(of: "</plist>") else { return nil }
        let plistData = Data(text[start.lowerBound..<end.upperBound].utf8)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else { return nil }
        return plist["ExpirationDate"] as? Date
    }()
}
