import Foundation

/// A Mac in the person's list, as stored on the phone. Its token, when the phone holds one, is in the Keychain under
/// `tokenAccount`, never here.
nonisolated struct MacRecord: Codable, Hashable, Identifiable, Sendable {
    /// The Mac's own stable id (`HubInfo.id`), or a provisional "new-…" one until the Mac first answers.
    var id: String
    /// The Mac's name for itself.
    var name: String
    /// The person's own name for it, if they gave one.
    var customName: String?
    /// Tried in order; the address that answered last goes first.
    var hosts: [String]
    var port: Int
    /// "laptop" or "desktop".
    var kind: String?
    var model: String?
    var tokenAccount: String
    var hasToken = false

    static let provisionalPrefix = "new-"

    var isProvisional: Bool { id.hasPrefix(Self.provisionalPrefix) }

    var displayName: String {
        let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? name : custom
    }

    var isLaptop: Bool { kind == "laptop" || (kind == nil && (model ?? name).localizedCaseInsensitiveContains("book")) }

    static func provisional(name: String, hosts: [String], port: Int) -> MacRecord {
        MacRecord(id: provisionalPrefix + UUID().uuidString, name: name, hosts: hosts, port: port,
                  tokenAccount: "mac.token." + UUID().uuidString)
    }
}

/// How what a Mac says about itself folds into the list, and which tailnet peers are worth asking. Pure, so the rules
/// can be checked on their own.
nonisolated enum FleetMerge {
    enum Outcome: Equatable, Sendable {
        /// A Mac the list didn't have.
        case added
        /// A Mac it had, now with a new address, name or token.
        case updated
        case unchanged
        /// A Mac the person removed: left out until they add it back.
        case hidden
        /// A Mac already in the list answered other than through its own connection: nothing changed.
        case known
    }

    /// A Mac answered at `host`. A Mac's record changes only through its own connection (`own`, the stored entry the
    /// answer came through, or one the person confirmed it is); an answer from anywhere else (a look round the tailnet,
    /// a typed name, a pairing link) adds a Mac the list doesn't have and leaves one it has as it is (`.known`), so
    /// another Mac claiming its id never gets its addresses or its token. Through its own connection an entry known by
    /// address alone (provisional) takes the Mac's real id; if another entry has that id already, that one stays as it
    /// is and the provisional one goes, its token with it. `hidden` holds the ids of Macs the person removed; pass none
    /// when the person is adding this one themselves.
    static func merge(_ macs: inout [MacRecord], hub: HubInfo, host: String, port: Int, hidden: Set<String>,
                      own: String? = nil) -> (outcome: Outcome, id: String) {
        guard let own, let ownIndex = macs.firstIndex(where: { $0.id == own }) else {
            let id = hub.id ?? "host:" + host.lowercased()
            if hidden.contains(id) { return (.hidden, id) }
            if macs.contains(where: { $0.id == id }) { return (.known, id) }
            var mac = MacRecord(id: id, name: hub.macName, hosts: [], port: port,
                                tokenAccount: "mac.token." + UUID().uuidString)
            update(&mac, hub: hub, host: host, port: port)
            macs.append(mac)
            return (.added, id)
        }
        let id = hub.id ?? own
        var mac = macs[ownIndex]
        if id != own {
            // Another Mac at a stored address changes nothing; `MacConnection` turns it away first.
            guard mac.isProvisional else { return (.unchanged, own) }
            if macs.contains(where: { $0.id == id }) {
                macs.remove(at: ownIndex)
                return (.known, id)
            }
            mac.id = id
        }
        let before = macs[ownIndex]
        update(&mac, hub: hub, host: host, port: port)
        macs[ownIndex] = mac
        return (mac != before ? .updated : .unchanged, id)
    }

    /// Whether `hub`, answering on `record`'s own connection, is the Mac the record is: an entry known by address alone
    /// takes whichever Mac answers, and a Mac from before ids is known by its address.
    static func isSameMac(_ record: MacRecord, _ hub: HubInfo) -> Bool {
        record.isProvisional || hub.id == record.id || (hub.id == nil && record.id.hasPrefix("host:"))
    }

    private static func update(_ mac: inout MacRecord, hub: HubInfo, host: String, port: Int) {
        mac.name = hub.macName
        mac.kind = hub.kind ?? mac.kind
        mac.model = hub.model ?? mac.model
        mac.port = port
        // The address that answered goes first, so it's tried first next time; the Mac's own tailnet names follow.
        var hosts = [host]
        for other in mac.hosts + [hub.tailscaleName, hub.tailscaleIP].compactMap({ $0 })
        where !other.isEmpty && !hosts.contains(where: { $0.caseInsensitiveCompare(other) == .orderedSame }) {
            hosts.append(other)
        }
        mac.hosts = hosts
    }

    /// Every way the phone already knows its Macs: stored addresses and what each Mac said its tailnet name and address
    /// are, lowercased, with the first label of each name ("studio" for "studio.tail1234.ts.net").
    static func knownAddresses(_ macs: [MacRecord], hubs: [HubInfo]) -> Set<String> {
        var known = Set<String>()
        for address in macs.flatMap(\.hosts) + hubs.flatMap({ [$0.tailscaleName, $0.tailscaleIP].compactMap { $0 } }) {
            let lowered = address.lowercased()
            known.insert(lowered)
            if !isIP(lowered), let label = lowered.split(separator: ".").first { known.insert(String(label)) }
        }
        return known
    }

    /// The peers worth a `hello`: online, and not one of the Macs already in the list.
    static func unknownPeers(_ peers: [TailnetPeer], known: Set<String>) -> [TailnetPeer] {
        peers.filter { peer in peer.online && !isKnown(peer, known: known) }
    }

    static func isKnown(_ peer: TailnetPeer, known: Set<String>) -> Bool {
        if known.contains(peer.ip.lowercased()) { return true }
        guard let dns = peer.dnsName?.lowercased(), !dns.isEmpty else { return false }
        return known.contains(dns) || dns.split(separator: ".").first.map { known.contains(String($0)) } == true
    }

    /// Where to reach a peer: its MagicDNS name, then its tailnet address.
    static func hosts(for peer: TailnetPeer) -> [String] {
        [peer.dnsName, peer.ip].compactMap { $0 }.filter { !$0.isEmpty }
    }

    private static func isIP(_ address: String) -> Bool {
        address.contains(":") || address.allSatisfy { $0.isNumber || $0 == "." }
    }
}
