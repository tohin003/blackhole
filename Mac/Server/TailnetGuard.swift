import Foundation

/// Knows this Mac's tailnet address, name and owner, and asks Tailscale who a tailnet device is (`tailscale whois`),
/// for `ConnectPolicy`. What Tailscale said about a device holds only while Tailscale still says the same about this
/// Mac: when it stops answering, or this Mac's account or tailnet address changes, every answer kept is forgotten.
@MainActor
final class TailnetGuard {
    private(set) var ipv4: String?
    private(set) var ipv6: String?
    private(set) var dnsName: String?
    /// The Tailscale user this Mac is signed in as.
    private(set) var ownerID: Int64?
    private var identities: [String: (identity: TailnetIdentity?, checked: Date)] = [:]
    private var lookups: [String: Task<TailnetIdentity?, Never>] = [:]
    /// Moves on whenever the kept answers are forgotten, so a lookup that started before can't keep its answer.
    private var generation = 0
    var allowLAN = false
    /// Runs Tailscale's CLI with these arguments and a timeout; nil when this Mac has none. The tests pass a fake.
    private let tailscale: (_ arguments: [String], _ timeout: TimeInterval) async -> ProcessResult?

    init(tailscale: @escaping (_ arguments: [String], _ timeout: TimeInterval) async -> ProcessResult? = TailnetGuard.run) {
        self.tailscale = tailscale
    }

    nonisolated static func run(_ arguments: [String], timeout: TimeInterval) async -> ProcessResult? {
        let app = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        guard let cli = Shell.which("tailscale") ?? (FileManager.default.isExecutableFile(atPath: app) ? app : nil)
        else { return nil }
        return await Shell.run(cli, arguments, timeout: timeout)
    }

    /// Reads `tailscale status --json`. Returns true when the tailnet address changed.
    @discardableResult
    func refresh() async -> Bool {
        guard let result = await tailscale(["status", "--json"], 8), result.ok,
              let object = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any],
              let me = object["Self"] as? [String: Any] else {
            // Tailscale can't say who this Mac is now (stopped, or not signed in): nothing it said before holds.
            let changed = ipv4 != nil
            ipv4 = nil
            ipv6 = nil
            ownerID = nil
            forgetIdentities()
            return changed
        }
        let ips = (me["TailscaleIPs"] as? [String]) ?? []
        let newV4 = ips.first { $0.contains(".") }
        let newV6 = ips.first { $0.contains(":") }
        var name = me["DNSName"] as? String
        if name?.hasSuffix(".") == true { name?.removeLast() }
        dnsName = name
        let owner = (me["UserID"] as? NSNumber)?.int64Value
        let changed = newV4 != ipv4 || newV6 != ipv6
        if changed || owner != ownerID { forgetIdentities() }
        ownerID = owner
        ipv4 = newV4
        ipv6 = newV6
        return changed
    }

    private func forgetIdentities() {
        identities = [:]
        lookups = [:]
        generation += 1
    }

    /// The addresses the server should listen on.
    var listenHosts: [String] {
        var hosts = ["127.0.0.1"]
        if let ipv4 { hosts.append(ipv4) }
        if allowLAN { hosts.append(contentsOf: LANAddresses.current()) }
        return hosts
    }

    /// `local`: the address of the listener the connection came in on.
    func isAllowedAddress(_ address: String, via local: String) -> Bool {
        ConnectPolicy.origin(of: address, via: local, allowLAN: allowLAN) != .elsewhere
    }

    /// Who Tailscale says the device at a tailnet address is; nil when it can't say. One lookup at a time per address,
    /// and its answer is kept a while, so a device that keeps knocking costs one `tailscale whois` now and then.
    func identity(of address: String) async -> TailnetIdentity? {
        if let known = identities[address],
           Date.now.timeIntervalSince(known.checked) < (known.identity == nil ? 30 : 300) {
            return known.identity
        }
        let generation = generation
        let tailscale = tailscale
        let lookup = lookups[address] ?? Task<TailnetIdentity?, Never> {
            guard let result = await tailscale(["whois", "--json", address], 3), result.ok else { return nil }
            return TailnetIdentity.parse(whois: result.stdout)
        }
        lookups[address] = lookup
        let identity = await lookup.value
        // Tailscale stopped, or this Mac's account or address changed, while it asked: the answer no longer holds.
        guard generation == self.generation else { return nil }
        lookups[address] = nil
        identities[address] = (identity, .now)
        return identity
    }

    /// The other Macs on the tailnet signed in as the same person.
    func macPeers() async -> [TailnetPeer] {
        guard let result = await tailscale(["status", "--json"], 8), result.ok else { return [] }
        return Self.macPeers(status: result.stdout)
    }

    /// From `tailscale status --json`: the peers that run macOS, belong to this Mac's user and carry no tags.
    nonisolated static func macPeers(status: Data) -> [TailnetPeer] {
        guard let object = try? JSONSerialization.jsonObject(with: status) as? [String: Any],
              let owner = ((object["Self"] as? [String: Any])?["UserID"] as? NSNumber)?.int64Value,
              let peers = object["Peer"] as? [String: [String: Any]] else { return [] }
        return peers.values.compactMap { peer -> TailnetPeer? in
            guard (peer["OS"] as? String) == "macOS", (peer["UserID"] as? NSNumber)?.int64Value == owner,
                  (peer["Tags"] as? [String] ?? []).isEmpty,
                  let ip = (peer["TailscaleIPs"] as? [String])?.first(where: { $0.contains(".") }) else { return nil }
            var dns = peer["DNSName"] as? String
            if dns?.hasSuffix(".") == true { dns?.removeLast() }
            if dns?.isEmpty == true { dns = nil }
            let name = dns.flatMap { $0.split(separator: ".").first.map(String.init) } ?? (peer["HostName"] as? String) ?? ip
            return TailnetPeer(name: name, dnsName: dns, ip: ip, online: peer["Online"] as? Bool ?? false)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// What Tailscale says about the device at a tailnet address (`tailscale whois --json`).
struct TailnetIdentity: Equatable {
    /// Tailscale's stable node id.
    var stableID: String
    /// The device's name as Tailscale shows it.
    var name: String
    var userID: Int64
    /// Tailscale's name for its system: "iOS" on an iPhone or iPad, "macOS", "android", …
    var os: String
    /// Tagged devices belong to the tailnet, not to a person.
    var tagged: Bool

    private struct Whois: Decodable {
        struct Node: Decodable {
            struct System: Decodable {
                var os: String?
                enum CodingKeys: String, CodingKey { case os = "OS" }
            }

            var stableID: String
            var name: String?
            var computedName: String?
            var user: Int64
            var hostinfo: System?
            var tags: [String]?

            enum CodingKeys: String, CodingKey {
                case stableID = "StableID", name = "Name", computedName = "ComputedName", user = "User",
                     hostinfo = "Hostinfo", tags = "Tags"
            }
        }

        var node: Node
        enum CodingKeys: String, CodingKey { case node = "Node" }
    }

    /// Nil unless the answer names the node, its user and its system.
    static func parse(whois: Data) -> TailnetIdentity? {
        guard let node = (try? JSONDecoder().decode(Whois.self, from: whois))?.node, !node.stableID.isEmpty,
              let os = node.hostinfo?.os, !os.isEmpty else { return nil }
        let fullName = node.name.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        let name = [node.computedName, fullName?.split(separator: ".").first.map(String.init)]
            .compactMap { $0 }.first { !$0.isEmpty } ?? node.stableID
        return TailnetIdentity(stableID: node.stableID, name: name, userID: node.user, os: os,
                               tagged: !(node.tags ?? []).isEmpty)
    }
}

/// Who may connect, decided at `hello` for every channel. A connection from loopback, the tailnet (or the LAN, when
/// the config opens it) gets in with this Mac's pairing token. Without the token, only a tailnet device gets in, and
/// only when Tailscale itself answers that it is an iPhone or iPad signed in as the same person as this Mac, and this
/// Mac links such devices by itself (or has linked this one before). When Tailscale can't answer, it stays out.
enum ConnectPolicy {
    enum Origin: Equatable {
        case loopback, tailnet, lan, elsewhere
    }

    enum Decision: Equatable {
        /// The pairing token matched.
        case token
        /// Linked by its Tailscale identity.
        case linked
        /// Why, for the log.
        case refused(String)

        var accepted: Bool {
            if case .refused = self { return false }
            return true
        }
    }

    /// `local`: the address of the listener the connection came in on. The address a connection claims to come from
    /// proves nothing on its own (a device on the LAN can claim a tailnet address), so a connection counts as from the
    /// tailnet only when it also reached the Mac's tailnet address, and as from the LAN only when it reached a LAN one.
    static func origin(of address: String, via local: String, allowLAN: Bool) -> Origin {
        let loopback = ["127.0.0.1", "::1"]
        if loopback.contains(address), loopback.contains(local) { return .loopback }
        if isTailnet(address), isTailnet(local) { return .tailnet }
        if allowLAN, LANAddresses.isPrivate(address), LANAddresses.isPrivate(local) { return .lan }
        return .elsewhere
    }

    /// `owner`: the Tailscale user this Mac is signed in as; `peer`: Tailscale's answer about the device (nil: none);
    /// `linked`: the stable ids of the devices this Mac has linked before.
    static func decide(origin: Origin, tokenMatches: Bool, autoLink: Bool, owner: Int64?,
                       peer: TailnetIdentity?, linked: Set<String>) -> Decision {
        guard origin != .elsewhere else { return .refused("not from this Mac or its tailnet") }
        if tokenMatches { return .token }
        guard origin == .tailnet else { return .refused("no pairing token") }
        guard let peer, let owner else { return .refused("no pairing token, and Tailscale didn't say who it is") }
        guard !peer.tagged else { return .refused("no pairing token, and it is a tagged device") }
        guard peer.userID == owner else { return .refused("no pairing token, and it is signed in as someone else") }
        guard peer.os.caseInsensitiveCompare("iOS") == .orderedSame else {
            return .refused("no pairing token, and it isn't an iPhone or iPad (\(peer.os))")
        }
        guard autoLink || linked.contains(peer.stableID) else {
            return .refused("no pairing token, and linking new devices automatically is off")
        }
        return .linked
    }

    /// 100.64.0.0/10 and Tailscale's IPv6 range fd7a:115c:a1e0::/48.
    static func isTailnet(_ address: String) -> Bool {
        if address.lowercased().hasPrefix("fd7a:115c:a1e0:") { return true }
        let parts = address.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 100 && (64...127).contains(parts[1])
    }
}

/// The Mac's private LAN addresses (only used when the config turns LAN listening on), and its tailnet ones.
enum LANAddresses {
    static func current() -> [String] {
        ipv4().filter { $0.interface.hasPrefix("en") && isPrivate($0.address) }.map(\.address)
    }

    /// The tailnet addresses on this Mac's interfaces (Tailscale's own): a cheap look, without its CLI.
    static func tailnet() -> [String] {
        ipv4().map(\.address).filter(ConnectPolicy.isTailnet).sorted()
    }

    private static func ipv4() -> [(interface: String, address: String)] {
        var addresses: [(interface: String, address: String)] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                           NI_NUMERICHOST) == 0 {
                let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                addresses.append((String(cString: entry.pointee.ifa_name), text))
            }
        }
        return addresses
    }

    static func isPrivate(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168)
    }
}
