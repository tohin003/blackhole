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

    /// The Mac's listeners: loopback, its tailnet address, its LAN address.
    static let loopback = "127.0.0.1", tailnet = "100.64.0.1", lan = "192.168.1.5"

    @Test func whereAConnectionComesFrom() {
        let origin = ConnectPolicy.origin
        // Loopback, on the loopback listener.
        #expect(origin("127.0.0.1", Self.loopback, false) == .loopback)
        #expect(origin("::1", Self.loopback, false) == .loopback)
        // The tailnet, on the tailnet listener.
        #expect(origin("100.101.102.103", Self.tailnet, false) == .tailnet)
        #expect(origin("fd7a:115c:a1e0::1", "fd7a:115c:a1e0::5", false) == .tailnet)
        #expect(origin("100.128.0.1", Self.tailnet, false) == .elsewhere, "just outside 100.64.0.0/10")
        // The LAN, on a LAN listener, only when the config opens it.
        #expect(origin("192.168.1.20", Self.lan, true) == .lan)
        #expect(origin("192.168.1.20", Self.lan, false) == .elsewhere)
        #expect(origin("8.8.8.8", Self.lan, true) == .elsewhere)
    }

    @Test func anAddressCountsOnlyOnTheListenerItBelongsTo() {
        let origin = ConnectPolicy.origin
        // A device on the LAN claiming a tailnet address (Tailscale stopped, LAN listening on): not the tailnet, so
        // Tailscale's answers about that address never let it in.
        #expect(origin("100.101.102.103", Self.lan, true) == .elsewhere)
        #expect(origin("100.101.102.103", Self.loopback, true) == .elsewhere)
        // Loopback claimed on another listener.
        #expect(origin("127.0.0.1", Self.tailnet, true) == .elsewhere)
        #expect(origin("127.0.0.1", Self.lan, true) == .elsewhere)
        // A LAN address on the tailnet or loopback listener.
        #expect(origin("192.168.1.20", Self.tailnet, true) == .elsewhere)
        #expect(origin("192.168.1.20", Self.loopback, true) == .elsewhere)
    }

    // MARK: What Tailscale said

    /// Tailscale's CLI, answered by hand.
    final class FakeTailscale: @unchecked Sendable {
        private let lock = NSLock()
        private var status: Data?
        private var whoisAnswer: Data?
        private var whoisGate: CheckedContinuation<Void, Never>?
        private var holdWhois = false
        private(set) var whoisCalls = 0

        /// This Mac as `tailscale status --json` says it; nil: Tailscale doesn't answer.
        func say(owner: Int64?, ip: String = "100.64.0.1") {
            lock.withLock {
                status = owner.map { Data(#"{"Self": {"UserID": \#($0), "TailscaleIPs": ["\#(ip)"], "DNSName": "mac.ts.net."}}"#.utf8) }
            }
        }

        func whois(_ answer: Data?, hold: Bool = false) {
            lock.withLock {
                whoisAnswer = answer
                holdWhois = hold
            }
        }

        /// Lets a held `whois` answer.
        func release() {
            lock.withLock {
                whoisGate?.resume()
                whoisGate = nil
                holdWhois = false
            }
        }

        var waiting: Bool { lock.withLock { whoisGate != nil } }

        func run(_ arguments: [String], timeout: TimeInterval) async -> ProcessResult? {
            if arguments.first == "whois" {
                let hold = lock.withLock {
                    whoisCalls += 1
                    return holdWhois
                }
                if hold { await withCheckedContinuation { gate in lock.withLock { whoisGate = gate } } }
            }
            let out = lock.withLock { arguments.first == "whois" ? whoisAnswer : status }
            return ProcessResult(status: out == nil ? 1 : 0, stdout: out ?? Data(), stderr: Data())
        }
    }

    @MainActor
    @Test func anAnswerAboutADeviceGoesWhenTailscaleStops() async {
        let tailscale = FakeTailscale()
        let guardian = TailnetGuard(tailscale: tailscale.run)
        tailscale.say(owner: Self.owner)
        tailscale.whois(Self.whois)
        await guardian.refresh()
        #expect(guardian.ownerID == Self.owner && guardian.ipv4 == "100.64.0.1")
        #expect(await guardian.identity(of: "100.101.102.103") == Self.phone)
        #expect(await guardian.identity(of: "100.101.102.103") == Self.phone)
        #expect(tailscale.whoisCalls == 1, "kept a while")
        // Tailscale says the same again: still kept.
        await guardian.refresh()
        #expect(await guardian.identity(of: "100.101.102.103") == Self.phone)
        #expect(tailscale.whoisCalls == 1)

        // Tailscale stops: this Mac's owner and every answer go, and the next question goes to Tailscale.
        tailscale.say(owner: nil)
        tailscale.whois(nil)
        await guardian.refresh()
        #expect(guardian.ownerID == nil && guardian.ipv4 == nil)
        #expect(await guardian.identity(of: "100.101.102.103") == nil)
        #expect(tailscale.whoisCalls == 2)
        #expect(!ConnectPolicy.decide(origin: .tailnet, tokenMatches: false, autoLink: true, owner: guardian.ownerID,
                                      peer: Self.phone, linked: [Self.phone.stableID]).accepted)
    }

    @MainActor
    @Test func anAnswerGoesWhenTheMacsAccountOrAddressChanges() async {
        let tailscale = FakeTailscale()
        let guardian = TailnetGuard(tailscale: tailscale.run)
        tailscale.whois(Self.whois)
        tailscale.say(owner: Self.owner)
        await guardian.refresh()
        _ = await guardian.identity(of: "100.101.102.103")
        tailscale.say(owner: 42)
        await guardian.refresh()
        #expect(guardian.ownerID == 42)
        _ = await guardian.identity(of: "100.101.102.103")
        #expect(tailscale.whoisCalls == 2, "another account: asked again")
        tailscale.say(owner: 42, ip: "100.64.0.9")
        #expect(await guardian.refresh())
        _ = await guardian.identity(of: "100.101.102.103")
        #expect(tailscale.whoisCalls == 3, "another address: asked again")
    }

    @MainActor
    @Test func aQuestionUnderWayWhenTailscaleStopsKeepsNothing() async throws {
        let tailscale = FakeTailscale()
        let guardian = TailnetGuard(tailscale: tailscale.run)
        tailscale.say(owner: Self.owner)
        await guardian.refresh()
        tailscale.whois(Self.whois, hold: true)
        let asking = Task { await guardian.identity(of: "100.101.102.103") }
        for _ in 0..<500 where !tailscale.waiting { try await Task.sleep(for: .milliseconds(2)) }
        #expect(tailscale.waiting)
        tailscale.say(owner: nil)
        await guardian.refresh()
        tailscale.release()
        #expect(await asking.value == nil, "Tailscale's late answer no longer holds")
        tailscale.whois(nil)
        #expect(await guardian.identity(of: "100.101.102.103") == nil)
        #expect(tailscale.whoisCalls == 2, "nothing was kept")
    }

    // MARK: Listening on the tailnet

    @Test func theHubAsksTailscaleAgainWhileItsAddressIsntListenedOn() {
        let address = ["100.64.0.1"]
        // At login: the interface has the address, the hub listens on loopback only.
        #expect(Retry.tailnet(interfaces: address, listening: ["127.0.0.1"], attempt: 0) == .seconds(2))
        #expect((0..<8).compactMap { Retry.tailnet(interfaces: address, listening: ["127.0.0.1"], attempt: $0) }
            == [2, 4, 8, 16, 32, 60, 60, 60].map { Duration.seconds($0) }, "less often, at most a minute apart")
        // Listening there: nothing more to do.
        #expect(Retry.tailnet(interfaces: address, listening: ["100.64.0.1", "127.0.0.1"], attempt: 3) == nil)
        // No tailnet address on any interface (Tailscale off): nothing runs.
        #expect(Retry.tailnet(interfaces: [], listening: ["127.0.0.1"], attempt: 0) == nil)
        // The address changed and the hub still listens on the old one: ask again.
        #expect(Retry.tailnet(interfaces: ["100.64.0.2"], listening: ["100.64.0.1", "127.0.0.1"], attempt: 0) != nil)
    }

    @Test func askingTailscaleAgainEndsWithinTenMinutes() {
        // An address in Tailscale's range that Tailscale never answers with (another overlay, a carrier's NAT).
        let waits = (0..<1_000).compactMap { Retry.tailnet(interfaces: ["100.64.0.1"], listening: ["127.0.0.1"], attempt: $0) }
        let total = waits.reduce(Duration.zero, +)
        #expect(total <= .seconds(600) && total > .seconds(480), "about ten minutes of waiting in all")
        #expect(waits.count == 13)
        #expect(Retry.tailnet(interfaces: ["100.64.0.1"], listening: ["127.0.0.1"], attempt: waits.count) == nil)
        // The next change of the network starts afresh.
        #expect(Retry.tailnet(interfaces: ["100.64.0.1"], listening: ["127.0.0.1"], attempt: 0) == .seconds(2))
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
