import Foundation
import Observation
import UIKit

/// Every Mac the person has, each with its own connection, and the finding of new ones on their tailnet. Connects to
/// all of them while the app is in front and lets go in the background. Views read it from the environment.
@Observable
final class Fleet {
    private(set) var macs: [MacConnection] = []
    /// Ids of Macs the person removed: discovery leaves them out until they're added back.
    private(set) var hidden: Set<String>
    /// What the last look round the tailnet found, for Add a Mac.
    private(set) var findings: [PeerFinding] = []
    private(set) var discovering = false
    private(set) var lastDiscovery: Date?
    var toast: ToastEvent?
    let isDemo: Bool

    /// A Mac whose sound plays on the phone: its connection stays up in the background.
    @ObservationIgnored var keepAliveID: String?
    @ObservationIgnored private var active = false
    /// Peers that answered as a Mac the person removed, this session: not asked again each minute.
    @ObservationIgnored private var removedPeers: [String: HubInfo] = [:]

    private static let macsKey = "fleet.macs"
    private static let hiddenKey = "fleet.hidden"
    private static let seededKey = "fleet.seeded"

    init(demo: Bool = false) {
        isDemo = demo
        let defaults = UserDefaults.standard
        hidden = demo ? [] : Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
        if demo {
            #if DEBUG
            macs = DemoHub.fleet(empty: defaults.bool(forKey: "demoEmpty"))
            findings = DemoHub.findings(macs)
            macs.forEach(wire)
            #endif
            return
        }
        var records = (defaults.data(forKey: Self.macsKey)).flatMap { try? JSONDecoder().decode([MacRecord].self, from: $0) } ?? []
        if !defaults.bool(forKey: Self.seededKey) {
            // The Mac an older build saved, or the one baked into the build, seeds the list, once.
            let built = HubSettings.load()
            if !built.hosts.isEmpty {
                var seed = MacRecord.provisional(name: built.macName, hosts: built.hosts, port: built.port)
                if !built.token.isEmpty {
                    Keychain.write(seed.tokenAccount, built.token)
                    seed.hasToken = true
                }
                records.append(seed)
            }
            defaults.set(true, forKey: Self.seededKey)
        }
        // Only after the seed has read them.
        HubSettings.forgetSaved()
        macs = records.map { MacConnection(record: $0) }
        macs.forEach(wire)
        save()
    }

    func mac(_ id: String) -> MacConnection? { macs.first { $0.id == id } }

    var online: [MacConnection] { macs.filter(\.isOnline) }

    /// When the app's signing ends, to show (made up in the demo, which has no profile). The reminder is scheduled from
    /// the profile's date alone (`SigningInfo`).
    var signingExpiry: Date? {
        #if DEBUG
        if isDemo { return DemoHub.signingExpiry }
        #endif
        return SigningInfo.expiration
    }

    /// The Mac that renews the app: the one whose renewal record is newest.
    var renewingMac: MacConnection? {
        macs.filter { $0.hub?.renewal != nil }
            .max { ($0.hub?.renewal?.lastAttempt ?? .distantPast) < ($1.hub?.renewal?.lastAttempt ?? .distantPast) }
    }

    // MARK: Foreground and background

    /// In front: every Mac connects and the tailnet is looked over. Behind: every connection closes, except one whose
    /// sound is playing here.
    func setActive(_ active: Bool) {
        self.active = active
        for mac in macs {
            if active { mac.start() } else if mac.id != keepAliveID { mac.stop() }
        }
        if active { Task { await discover() } }
    }

    /// Pull to refresh: every Mac that isn't online tries again now, the online ones report afresh, all at once so a
    /// slow one holds up no other, and the tailnet is looked over.
    func refresh() async {
        await withTaskGroup(of: Void.self) { group in
            for mac in macs {
                if mac.isOnline { group.addTask { await mac.refresh() } } else { mac.start() }
            }
        }
        await discover()
    }

    // MARK: Finding Macs

    /// Asks a connected Mac for the other Macs on the tailnet, says hello without a token to each one the list
    /// doesn't have, and adds those that answer.
    func discover() async {
        guard !isDemo, !discovering, let source = online.first else { return }
        discovering = true
        defer {
            discovering = false
            lastDiscovery = .now
        }
        guard let peers: [TailnetPeer] = try? await source.request(Method.tailnetPeers, Empty(), timeout: .seconds(10)) else { return }
        let known = FleetMerge.knownAddresses(macs.map(\.record), hubs: macs.compactMap(\.hub))
        let unknown = FleetMerge.unknownPeers(peers, known: known)
        let probes = unknown.filter { removedPeers[$0.ip] == nil }.map { peer in
            Task { (peer, await Self.probe(hosts: FleetMerge.hosts(for: peer), port: WireProtocol.defaultPort, token: nil)) }
        }
        var answers: [String: ProbeResult] = [:]
        for probe in probes {
            let (peer, result) = await probe.value
            answers[peer.ip] = result
        }
        var next: [PeerFinding] = []
        for peer in peers.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            if FleetMerge.isKnown(peer, known: known) {
                next.append(PeerFinding(peer: peer, status: .linked))
            } else if let removed = removedPeers[peer.ip] {
                next.append(PeerFinding(peer: peer, status: .removed(removed)))
            } else if !peer.online {
                next.append(PeerFinding(peer: peer, status: .offline))
            } else {
                switch answers[peer.ip] {
                case .answered(let hub, let host):
                    switch fold(hub: hub, host: host, port: WireProtocol.defaultPort, hidden: hidden) {
                    case .hidden:
                        removedPeers[peer.ip] = hub
                        next.append(PeerFinding(peer: peer, status: .removed(hub)))
                    case .added:
                        next.append(PeerFinding(peer: peer, status: .linked))
                        toast = ToastEvent(message: "Found \(hub.macName). It's in your Macs now.", level: "info")
                    case .known:
                        // Not the address that Mac is known at: it stays as it is, and the person sees the clash.
                        next.append(PeerFinding(peer: peer, status: .answersAs(knownName(hub, host: host))))
                    default:
                        next.append(PeerFinding(peer: peer, status: .linked))
                    }
                case .refused:
                    next.append(PeerFinding(peer: peer, status: .needsPairing))
                case .noAnswer, nil:
                    next.append(PeerFinding(peer: peer, status: .notInstalled))
                }
            }
        }
        findings = next
    }

    enum ProbeResult {
        case answered(HubInfo, host: String)
        /// A Blackhole answered and turned the phone away (it doesn't link devices by itself).
        case refused
        case noAnswer
    }

    /// One `hello` on a throwaway connection.
    static func probe(hosts: [String], port: Int, token: String?) async -> ProbeResult {
        let client = HubClient()
        defer { client.disconnect() }
        do {
            let hello = try await client.connect(HubSettings(hosts: hosts, port: port, token: token ?? "", macName: ""),
                                                 device: UIDevice.current.name)
            return .answered(hello.hub, host: client.connectedHost ?? hosts[0])
        } catch let error as WireError where error.code == WireError.unauthorized.code {
            return .refused
        } catch {
            return .noAnswer
        }
    }

    // MARK: Adding and removing

    /// The typed-name fallback: a Tailscale name or address. What came of it, and whether a Mac was added.
    func add(host: String) async -> (message: String, added: Bool) {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return ("Type the Mac's Tailscale name.", false) }
        switch await Self.probe(hosts: [host], port: WireProtocol.defaultPort, token: nil) {
        case .answered(let hub, let answered):
            if adopt(hub: hub, host: answered, port: WireProtocol.defaultPort, token: nil) == .known {
                return ("\(host) answers as \(knownName(hub, host: answered)), already in your Macs. Nothing changed.", false)
            }
            return ("Added \(hub.macName).", true)
        case .refused:
            return ("\(host) runs Blackhole but doesn't link devices by itself. Open the pairing link from Blackhole's menu on that Mac.", false)
        case .noAnswer:
            return ("No Blackhole answered at \(host). Check the name, that the Mac is awake, and that Blackhole is installed on it.", false)
        }
    }

    /// The name in the list of the Mac this answer is from, for one that's in it.
    private func knownName(_ hub: HubInfo, host: String) -> String {
        mac(hub.id ?? "host:" + host.lowercased())?.name ?? hub.macName
    }

    /// A Mac the person removed, back in the list.
    func restore(_ finding: PeerFinding) {
        guard case .removed(let hub) = finding.status else { return }
        removedPeers[finding.peer.ip] = nil
        adopt(hub: hub, host: FleetMerge.hosts(for: finding.peer).first ?? finding.peer.ip, port: WireProtocol.defaultPort,
              token: nil)
        findings = findings.map { $0.id == finding.id ? PeerFinding(peer: $0.peer, status: .linked) : $0 }
    }

    /// What a pairing link (`blackhole://pair?hosts=…&token=…`) would do, worked out by asking its Mac, before anything
    /// changes. Any app or web page can open such a link, so a Mac already in the list changes only when the person
    /// confirms it (`PairingPlan.replace`).
    enum PairingPlan {
        /// A Mac the list doesn't have answered: it joins with the link's token.
        case add(HubInfo, host: String)
        /// Nothing answered: the Mac joins by the link's name and addresses, and connects once it's in reach.
        case addUnreached
        /// A Mac already in the list answered: the link's token and addresses go to it only if the person says so.
        case replace(id: String, name: String, hub: HubInfo, host: String)
        /// A Blackhole answered and refused the link's token.
        case refused
    }

    func review(_ link: HubSettings) async -> PairingPlan {
        plan(for: await Self.probe(hosts: link.hosts, port: link.port, token: link.token))
    }

    /// What a link whose Mac answered so would do. Changes nothing.
    func plan(for answer: ProbeResult) -> PairingPlan {
        switch answer {
        case .answered(let hub, let host):
            if let known = mac(hub.id ?? "host:" + host.lowercased()) {
                return .replace(id: known.id, name: known.name, hub: hub, host: host)
            }
            return .add(hub, host: host)
        case .refused:
            return .refused
        case .noAnswer:
            return .addUnreached
        }
    }

    /// Carries out a reviewed link (for `.replace`, once the person has confirmed it), and says what happened.
    func accept(_ link: HubSettings, _ plan: PairingPlan) -> ToastEvent {
        switch plan {
        case .add(let hub, let host):
            if adopt(hub: hub, host: host, port: link.port, token: link.token) == .known {
                return ToastEvent(message: "\(knownName(hub, host: host)) is already in your Macs. Nothing changed.",
                                  level: "info")
            }
            return ToastEvent(message: "Linked \(hub.macName).", level: "info")
        case .replace(let id, let name, let hub, let host):
            guard mac(id) != nil else { return ToastEvent(message: "\(name) is no longer in your Macs.", level: "error") }
            fold(hub: hub, host: host, port: link.port, hidden: [], own: id, token: link.token)
            return ToastEvent(message: "\(name) now uses this link's token.", level: "info")
        case .addUnreached:
            var record = MacRecord.provisional(name: link.macName, hosts: link.hosts, port: link.port)
            Keychain.write(record.tokenAccount, link.token)
            record.hasToken = true
            let mac = MacConnection(record: record)
            wire(mac)
            macs.append(mac)
            if active { mac.start() }
            save()
            return ToastEvent(message: "Added \(link.macName). It isn't answering yet; it connects once it's in reach.",
                              level: "info")
        case .refused:
            return ToastEvent(message: "That Mac refused this link's token. Copy a fresh pairing link from Blackhole's menu on it.",
                              level: "error")
        }
    }

    /// The person added this Mac themselves: it comes back even if they removed it before.
    @discardableResult
    private func adopt(hub: HubInfo, host: String, port: Int, token: String?) -> FleetMerge.Outcome {
        if let id = hub.id { hidden.remove(id) }
        return fold(hub: hub, host: host, port: port, hidden: [], token: token)
    }

    func remove(_ id: String) {
        guard let mac = mac(id) else { return }
        mac.stop()
        macs.removeAll { $0.id == id }
        if !mac.record.isProvisional { hidden.insert(id) }
        if mac.record.hasToken { Keychain.delete(mac.record.tokenAccount) }
        save()
    }

    func rename(_ id: String, to name: String) {
        guard let mac = mac(id) else { return }
        var record = mac.record
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        record.customName = trimmed.isEmpty || trimmed == record.name ? nil : trimmed
        mac.update(record)
        save()
    }

    // MARK: The list

    /// Folds a Mac's answer into the list (`FleetMerge.merge`; `own` is the entry whose own connection it came
    /// through, or that the person confirmed it is); the connections follow the records. A token goes only to a Mac
    /// this answer added or changed, never to one it left as it was.
    @discardableResult
    private func fold(hub: HubInfo, host: String, port: Int, hidden: Set<String>, own: String? = nil,
                      token: String? = nil) -> FleetMerge.Outcome {
        var records = macs.map(\.record)
        let before = records
        let (outcome, id) = FleetMerge.merge(&records, hub: hub, host: host, port: port, hidden: hidden, own: own)
        guard outcome != .hidden else { return outcome }
        if let token, outcome != .known, let index = records.firstIndex(where: { $0.id == id }) {
            Keychain.write(records[index].tokenAccount, token)
            records[index].hasToken = true
        }
        var next: [MacConnection] = []
        for record in records {
            let existing = macs.first { $0.id == record.id }
                ?? (record.id == id ? own.flatMap { own in macs.first { $0.id == own } } : nil)
            if let existing {
                existing.update(record)
                next.append(existing)
            } else {
                let mac = MacConnection(record: record)
                wire(mac)
                next.append(mac)
                if active { mac.start() }
            }
        }
        for gone in macs where !next.contains(where: { $0 === gone }) { gone.stop() }
        // A token account no record uses any more.
        let accounts = Set(records.filter(\.hasToken).map(\.tokenAccount))
        for old in before where old.hasToken && !accounts.contains(old.tokenAccount) { Keychain.delete(old.tokenAccount) }
        macs = next
        if records != before { save() }
        return outcome
    }

    private func wire(_ mac: MacConnection) {
        mac.onToast = { [weak self] toast in self?.toast = toast }
        mac.onHello = { [weak self] mac, hub, host in
            guard let self else { return }
            if fold(hub: hub, host: host, port: mac.record.port, hidden: [], own: mac.id) == .known {
                // An entry known by address alone turned out to be a Mac the list has: that one stays as it was.
                toast = ToastEvent(message: "\(knownName(hub, host: host)) was already in your Macs, so the entry added for it was removed.",
                                   level: "info")
                return
            }
            Task { await SigningReminder.askIfUndecided(expiration: SigningInfo.expiration) }
            // The first Mac to answer since the app came to the front is the one to ask about the others.
            if lastDiscovery.map({ Date.now.timeIntervalSince($0) > 60 }) ?? true { Task { await discover() } }
        }
    }

    private func save() {
        guard !isDemo else { return }
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(macs.map(\.record)) { defaults.set(data, forKey: Self.macsKey) }
        defaults.set(Array(hidden), forKey: Self.hiddenKey)
    }
}

/// A Mac on the tailnet and what came of asking it.
struct PeerFinding: Identifiable {
    enum Status {
        /// In the list.
        case linked
        /// Runs Blackhole; the person removed it.
        case removed(HubInfo)
        /// Runs Blackhole, but links devices only with its pairing link.
        case needsPairing
        /// Answered as this Mac in the list, at an address the list doesn't have for it: left as it is.
        case answersAs(String)
        case notInstalled
        case offline
    }

    var peer: TailnetPeer
    var status: Status
    var id: String { peer.ip }
}
