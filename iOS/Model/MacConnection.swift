import Foundation
import Observation
import UIKit

/// One Mac in the list: its stored record, its own control connection (run by `MacLink`), and what it last said about
/// itself. Views read it and call its actions; `Fleet` owns the list.
@Observable
final class MacConnection: Identifiable {
    private(set) var record: MacRecord
    private(set) var link: MacLink
    private(set) var hub: HubInfo?
    /// Why the Mac last turned this phone away, while it's offline for that reason.
    private(set) var refusal: Refusal?
    /// Counts the control connections that said hello: a reconnect is a new one even when no update saw it offline.
    private(set) var connections = 0
    let client = HubClient()
    let textBox = TextBox()
    let liveField = LiveField()
    /// A made-up Mac (`-demo YES`): nothing connects, and requests get made-up answers (`DemoHub`).
    let isDemo: Bool

    /// The Mac said hello at a host: `Fleet` folds what it said into the list.
    @ObservationIgnored var onHello: ((MacConnection, HubInfo, String) -> Void)?
    @ObservationIgnored var onToast: ((ToastEvent) -> Void)?
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var retryTask: Task<Void, Never>?

    init(record: MacRecord, demo: (phase: MacLink.Phase, hub: HubInfo?)? = nil) {
        self.record = record
        isDemo = demo != nil
        link = MacLink(phase: demo?.phase ?? .idle)
        hub = demo?.hub
        client.onEvent = { [weak self] event, data in self?.handle(event: event, data: data) }
        client.onDisconnect = { [weak self] in
            self?.liveField.dropped()
            self?.handle(.dropped)
        }
        liveField.hub = LiveField.Hub(
            follow: { [weak self] in try await self?.send(Method.fieldFollow, $0) },
            edit: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.request(Method.fieldEdit, $0)
            },
            close: { [weak self] in try await self?.send(Method.fieldClose, $0) })
    }

    var id: String { record.id }
    var name: String { record.displayName }
    var isOnline: Bool { link.isOnline }
    var isConnecting: Bool { link.phase == .connecting }
    var isAvailable: Bool { link.isAvailable }
    var isFirstTry: Bool { link.isFirstTry }

    /// This connection while it's online, for what must happen again on each new one (`connections`).
    var onlineConnection: Int? { isOnline ? connections : nil }

    var host: String? {
        if case .online(let host) = link.phase { host } else { nil }
    }

    var offlineReason: String? {
        if case .offline(let reason) = link.phase { reason } else { nil }
    }

    /// The control connection's round trip, in milliseconds.
    var roundTripMs: Int? {
        if isDemo { return isOnline ? (record.isLaptop ? 12 : 31) : nil }
        return client.latency.map { Int(($0 / .milliseconds(1)).rounded()) }
    }

    /// Whether the lock covers the Mac's displays (nil: this hub has no lock).
    var locked: Bool? { hub?.privacyScreen }
    /// Whether the live screen is on (an older hub has no switch: on).
    var screenSharing: Bool { hub?.screenSharing ?? true }

    /// Where and how to reach it, for the stream and the sound.
    var settings: HubSettings {
        HubSettings(hosts: record.hosts, port: record.port,
                    token: record.hasToken ? (Keychain.read(record.tokenAccount) ?? "") : "", macName: name)
    }

    func update(_ record: MacRecord) {
        if record != self.record { self.record = record }
    }

    // MARK: Connection

    func start() { handle(.start) }
    func stop() { handle(.stop) }

    private func handle(_ event: MacLink.Event) {
        guard !isDemo else { return }
        switch link.handle(event) {
        case .none:
            break
        case .connect:
            connect()
        case .disconnect:
            attempt += 1
            retryTask?.cancel()
            liveField.dropped()
            client.disconnect()
        case .retry(let delay):
            retryTask?.cancel()
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.handle(.retryDue)
            }
        }
    }

    private func connect() {
        attempt += 1
        let mine = attempt
        retryTask?.cancel()
        let settings = settings
        Task {
            do {
                let hello = try await client.connect(settings, device: UIDevice.current.name)
                guard mine == attempt, let host = client.connectedHost else { return }
                // Another Mac at a stored address is never shown, or driven, as this one.
                guard FleetMerge.isSameMac(record, hello.hub) else {
                    client.disconnect()
                    refusal = .differentMac
                    handle(.rejected(reason: Refusal.differentMac.message))
                    return
                }
                refusal = nil
                hub = hello.hub
                connections += 1
                handle(.connected(host: host))
                onHello?(self, hello.hub, host)
            } catch {
                guard mine == attempt else { return }
                refusal = Refusal(error, sentToken: !settings.token.isEmpty)
                handle(.failed(reason: refusal?.message ?? HubClient.describe(error)))
            }
        }
    }

    private func handle(event: String, data: JSONValue) {
        switch event {
        case Event.hub:
            if let info = try? data.decode(HubInfo.self) { hub = info }
        case Event.toast:
            if let toast = try? data.decode(ToastEvent.self) { onToast?(toast) }
        case Event.field:
            if let field = try? data.decode(FieldEvent.self) { liveField.received(field) }
        default:
            break
        }
    }

    // MARK: Requests

    func request<P: Encodable, R: Decodable>(_ method: String, _ params: P, timeout: Duration = .seconds(25)) async throws -> R {
        if isDemo {
            try await Task.sleep(for: .milliseconds(250))
            let answer = DemoHub.answer(method, params: try JSONValue(encoding: params), mac: self)
            return try answer.decode(R.self)
        }
        return try await client.request(method, params, timeout: timeout)
    }

    func send<P: Encodable>(_ method: String, _ params: P) async throws {
        let _: OKResult = try await request(method, params)
    }

    /// Runs a request and turns a failure into a toast.
    func perform(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch {
            onToast?(ToastEvent(message: HubClient.describe(error), level: "error"))
        }
    }

    /// Fresh battery and load (they aren't pushed).
    func refresh() async {
        guard isOnline, let info: HubInfo = try? await request(Method.macStatus, Empty()) else { return }
        hub = info
    }

    /// The lock: blacks out the Mac's displays (people near it see a message), or lifts it.
    func setLocked(_ on: Bool) async {
        await perform {
            let info: HubInfo = try await request(Method.screenPrivacy, ScreenSharingParams(enabled: on))
            hub = info
        }
    }

    /// Turns the Mac's live screen on or off in Blackhole. True when it worked.
    func setScreenSharing(_ on: Bool) async -> Bool {
        do {
            let info: HubInfo = try await request(Method.screenSharing, ScreenSharingParams(enabled: on))
            hub = info
            return true
        } catch {
            onToast?(ToastEvent(message: HubClient.describe(error), level: "error"))
            return false
        }
    }

    /// Asks a `HubInfo`-returning setting of the Mac (`mac.stayAwake`, `mac.renewAuto`).
    func setFlag(_ method: String, _ on: Bool) async {
        await perform {
            let info: HubInfo = try await request(method, ScreenSharingParams(enabled: on))
            hub = info
        }
    }

    func setHubForDemo(_ info: HubInfo) {
        if isDemo { hub = info }
    }
}

/// Why a Mac turned this phone away. Unlike a Mac out of reach, each has its own words and its own next step.
enum Refusal: Equatable {
    /// It refused the token this phone holds for it.
    case token
    /// No token, and it doesn't let this phone in by its Tailscale account.
    case notLinked
    /// Its Blackhole speaks another version of the protocol.
    case version
    /// Another Mac answers at its address.
    case differentMac

    /// The Mac says only `unauthorized`: whether a token went with the hello tells the two apart.
    init?(_ error: Error, sentToken: Bool) {
        guard let wire = error as? WireError else { return nil }
        switch wire.code {
        case WireError.unauthorized.code: self = sentToken ? .token : .notLinked
        case "version": self = .version
        default: return nil
        }
    }

    /// The card's line.
    var summary: String {
        switch self {
        case .token: "Refused this iPhone's pairing token"
        case .notLinked: "Doesn't let this iPhone in by itself"
        case .version: "Runs another version of Blackhole"
        case .differentMac: "A different Mac answers at this address"
        }
    }

    /// What happened, and what to do.
    var message: String {
        switch self {
        case .token:
            "This Mac refused the pairing token this iPhone holds for it. Open a fresh pairing link from Blackhole's menu on the Mac."
        case .notLinked:
            "This Mac doesn't let this iPhone in without its pairing link. Open the pairing link from Blackhole's menu on the Mac."
        case .version:
            "This Mac's Blackhole speaks another version. Update Blackhole on the Mac or on this iPhone."
        case .differentMac:
            "A different Mac answers at this Mac's address, so Blackhole didn't connect. If this Mac has a new address, remove it here and add it back from Add a Mac."
        }
    }
}
