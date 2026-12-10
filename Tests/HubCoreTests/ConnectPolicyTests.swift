import Foundation
import Testing

/// Who may connect: the pairing token, or Tailscale's own word that the device is an iPhone or iPad signed in as the
/// same person as this Mac. Without Tailscale's answer, nobody gets in without the token.
@Suite("Who may connect")
struct ConnectPolicyTests {
    static let owner: Int64 = 4_994_643_255_203_805
    static let phone = TailnetIdentity(stableID: "nPhone1CNTRL", name: "my-iphone", userID: owner, os: "iOS", tagged: false)

    func decide(_ origin: ConnectPolicy.Origin = .tailnet, token: Bool = false, autoLink: Bool = true,
                owner: Int64? = owner, peer: TailnetIdentity? = phone, linked: Set<String> = []) -> ConnectPolicy.Decision {
        ConnectPolicy.decide(origin: origin, tokenMatches: token, autoLink: autoLink, owner: owner, peer: peer, linked: linked)
    }

    @Test func theTokenLetsAnyAllowedAddressIn() {
        #expect(decide(token: true) == .token)
        #expect(decide(token: true, peer: nil) == .token)
        #expect(decide(.loopback, token: true, peer: nil) == .token)
        #expect(decide(.lan, token: true, peer: nil) == .token)
        // A tailnet device signed in as someone else, but holding the token.
        var stranger = Self.phone
        stranger.userID = 1
        #expect(decide(token: true, peer: stranger) == .token)
    }

    @Test func theSamePersonsIPhoneGetsInWithoutTheToken() {
        #expect(decide() == .linked)
        var tablet = Self.phone
        tablet.os = "ios"
        #expect(decide(peer: tablet) == .linked)
    }

    @Test func someoneElsesDeviceStaysOut() {
        var stranger = Self.phone
        stranger.userID = 42
        #expect(!decide(peer: stranger).accepted)
    }

    @Test func aMacOrATaggedDeviceStaysOut() {
        var mac = Self.phone
        mac.os = "macOS"
        #expect(!decide(peer: mac).accepted)
        var android = Self.phone
        android.os = "android"
        #expect(!decide(peer: android).accepted)
        var tagged = Self.phone
        tagged.tagged = true
        #expect(!decide(peer: tagged).accepted)
    }

    @Test func whenTailscaleIsSilentNobodyGetsInWithoutTheToken() {
        #expect(!decide(peer: nil).accepted)
        #expect(!decide(owner: nil).accepted)
    }

    @Test func withAutomaticLinkingOffOnlyKnownDevicesGetIn() {
        #expect(decide(autoLink: false, linked: [Self.phone.stableID]) == .linked)
        #expect(!decide(autoLink: false, linked: ["someOtherNode"]).accepted)
        #expect(!decide(autoLink: false).accepted)
        // Known, but now signed in as someone else: still out.
        var moved = Self.phone
        moved.userID = 7
        #expect(!decide(autoLink: false, peer: moved, linked: [Self.phone.stableID]).accepted)
    }

    @Test func loopbackAndTheLANAlwaysNeedTheToken() {
        #expect(!decide(.loopback).accepted)
        #expect(!decide(.lan).accepted)
        #expect(!decide(.elsewhere, token: true).accepted)
    }

    @Test func whereAConnectionComesFrom() {
        #expect(ConnectPolicy.origin(of: "127.0.0.1", allowLAN: false) == .loopback)
        #expect(ConnectPolicy.origin(of: "::1", allowLAN: false) == .loopback)
        #expect(ConnectPolicy.origin(of: "100.101.102.103", allowLAN: false) == .tailnet)
        #expect(ConnectPolicy.origin(of: "fd7a:115c:a1e0::1", allowLAN: false) == .tailnet)
        #expect(ConnectPolicy.origin(of: "100.128.0.1", allowLAN: false) == .elsewhere)
        #expect(ConnectPolicy.origin(of: "192.168.1.20", allowLAN: false) == .elsewhere)
        #expect(ConnectPolicy.origin(of: "192.168.1.20", allowLAN: true) == .lan)
        #expect(ConnectPolicy.origin(of: "8.8.8.8", allowLAN: true) == .elsewhere)
    }

    /// Shaped like `tailscale whois --json` for an iPhone (values made up).
    static let whois = Data("""
    {"Node": {"ID": 5739234958888269, "StableID": "nPhone1CNTRL", "Name": "my-iphone.tail1234.ts.net.",
              "User": 4994643255203805, "Hostinfo": {"OS": "iOS", "Hostname": "localhost"},
              "ComputedName": "my-iphone", "Online": true},
     "UserProfile": {"ID": 4994643255203805, "LoginName": "someone@example.com", "DisplayName": "Someone"},
     "CapMap": null}
    """.utf8)

    @Test func readsTailscalesAnswer() throws {
        let identity = try #require(TailnetIdentity.parse(whois: Self.whois))
        #expect(identity == Self.phone)
        let tagged = Data(String(decoding: Self.whois, as: UTF8.self)
            .replacingOccurrences(of: "\"Online\": true", with: "\"Tags\": [\"tag:server\"]").utf8)
        #expect(TailnetIdentity.parse(whois: tagged)?.tagged == true)
        // An answer without the system or the node's id says nothing.
        let noOS = Data(String(decoding: Self.whois, as: UTF8.self).replacingOccurrences(of: "\"OS\": \"iOS\", ", with: "").utf8)
        #expect(TailnetIdentity.parse(whois: noOS) == nil)
        #expect(TailnetIdentity.parse(whois: Data("not json".utf8)) == nil)
        #expect(TailnetIdentity.parse(whois: Data("{}".utf8)) == nil)
    }

    @Test func listsTheOwnersOtherMacs() {
        let status = Data("""
        {"Self": {"UserID": 10, "OS": "macOS"},
         "Peer": {
           "k1": {"UserID": 10, "OS": "macOS", "DNSName": "studio.tail1234.ts.net.", "HostName": "Studio",
                  "TailscaleIPs": ["100.64.0.2", "fd7a:115c:a1e0::2"], "Online": true},
           "k2": {"UserID": 10, "OS": "iOS", "DNSName": "phone.tail1234.ts.net.", "TailscaleIPs": ["100.64.0.3"], "Online": true},
           "k3": {"UserID": 11, "OS": "macOS", "DNSName": "theirs.tail1234.ts.net.", "TailscaleIPs": ["100.64.0.4"], "Online": true},
           "k4": {"UserID": 10, "OS": "macOS", "DNSName": "", "HostName": "Air", "TailscaleIPs": ["100.64.0.5"], "Online": false},
           "k5": {"UserID": 10, "OS": "macOS", "Tags": ["tag:ci"], "DNSName": "ci.tail1234.ts.net.", "TailscaleIPs": ["100.64.0.6"]}
         }}
        """.utf8)
        #expect(TailnetGuard.macPeers(status: status) == [
            TailnetPeer(name: "Air", dnsName: nil, ip: "100.64.0.5", online: false),
            TailnetPeer(name: "studio", dnsName: "studio.tail1234.ts.net", ip: "100.64.0.2", online: true),
        ])
    }

    @Test func remembersLinkedDevices() throws {
        var config = HubConfig()
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let new = config.link(Self.phone, at: first)
        #expect(new)
        var renamed = Self.phone
        renamed.name = "new-name"
        let later = first.addingTimeInterval(3600)
        let again = config.link(renamed, at: later)
        #expect(!again)
        #expect(config.linkedDevices == [LinkedDevice(id: Self.phone.stableID, name: "new-name", firstSeen: first, lastSeen: later)])

        // Kept in the config file.
        let folder = FileManager.default.temporaryDirectory.appending(path: "blackhole-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "config.json").path
        config.save(to: path)
        #expect(HubConfig.load(from: path).linkedDevices == config.linkedDevices)
        #expect(HubConfig.load(from: path).id == config.id)
    }
}
