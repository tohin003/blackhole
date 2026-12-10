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
    let client = HubClient()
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
        client.onDisconnect = { [weak self] in self?.handle(.dropped) }
    }

    var id: String { record.id }
    var name: String { record.displayName }
    var isOnline: Bool { link.isOnline }
    var isConnecting: Bool { link.phase == .connecting }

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
                hub = hello.hub
                handle(.connected(host: host))
                onHello?(self, hello.hub, host)
            } catch {
                guard mine == attempt else { return }
                handle(.failed(reason: HubClient.describe(error)))
            }
        }
    }

    private func handle(event: String, data: JSONValue) {
        switch event {
        case Event.hub:
            if let info = try? data.decode(HubInfo.self) { hub = info }
        case Event.toast:
            if let toast = try? data.decode(ToastEvent.self) { onToast?(toast) }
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
