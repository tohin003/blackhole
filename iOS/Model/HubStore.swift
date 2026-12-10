import Foundation
import Observation
import UIKit

/// Everything the app shows about your Mac: the connection and what the Mac reports about itself. Views read it from
/// the environment and call its actions.
@Observable
final class HubStore {
    let client = HubClient()
    private(set) var settings = HubSettings.load()
    private(set) var hub: HubInfo?
    private(set) var connectionError: String?
    private(set) var isConnecting = false
    var toast: ToastEvent?

    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var wantsConnection = false

    init() {
        client.onEvent = { [weak self] event, data in self?.handle(event: event, data: data) }
        client.onDisconnect = { [weak self] in self?.scheduleReconnect() }
    }

    var isConnected: Bool { client.isConnected }

    var connectedHost: String? {
        if case .connected(let host) = client.state { host } else { nil }
    }

    var macName: String { hub?.macName ?? settings.macName }

    // MARK: Connection

    func connect() async {
        wantsConnection = true
        if await attemptConnection() {
            reconnectTask?.cancel()
        } else if reconnectTask == nil {
            scheduleReconnect()
        }
    }

    /// One try at every address. True when connected.
    private func attemptConnection() async -> Bool {
        guard settings.isConfigured else {
            connectionError = "This build doesn't know your Mac yet. Copy the pairing link from Blackhole's menu on your Mac and open it here."
            return false
        }
        guard !isConnecting else { return isConnected }
        isConnecting = true
        defer { isConnecting = false }
        do {
            let hello = try await client.connect(settings, device: UIDevice.current.name)
            hub = hello.hub
            connectionError = nil
            return true
        } catch is CancellationError {
            return false
        } catch {
            connectionError = HubClient.describe(error)
            return false
        }
    }

    func disconnect() {
        wantsConnection = false
        reconnectTask?.cancel()
        client.disconnect()
    }

    func scheduleReconnect() {
        guard wantsConnection else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            var delay = 1.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled else { return }
                if self.isConnected { break }
                if await self.attemptConnection() { break }
                delay = min(delay * 2, 30)
            }
            if !Task.isCancelled { self?.reconnectTask = nil }
        }
    }

    func applyPairing(_ url: URL) async -> Bool {
        guard let paired = HubSettings.fromPairingLink(url) else { return false }
        paired.save()
        settings = paired
        await connect()
        return true
    }

    func updateSettings(_ new: HubSettings) async {
        new.save()
        settings = new
        await connect()
    }

    // MARK: Events

    private func handle(event: String, data: JSONValue) {
        switch event {
        case Event.hub:
            hub = try? data.decode(HubInfo.self)
        case Event.toast:
            toast = try? data.decode(ToastEvent.self)
        default:
            break
        }
    }

    // MARK: Screen

    /// Turns the Mac's live screen on or off in Blackhole.
    func setScreenSharing(_ enabled: Bool) async -> Bool {
        do {
            let info: HubInfo = try await client.request(Method.screenSharing, ScreenSharingParams(enabled: enabled))
            hub = info
            return true
        } catch {
            toast = ToastEvent(message: HubClient.describe(error), level: "error")
            return false
        }
    }

    /// Whether the live screen is on (an older hub has no switch: on).
    var screenSharing: Bool { hub?.screenSharing ?? true }

    /// Covers the Mac's displays while you drive it from here (people near it see a message), or uncovers them.
    func setPrivacyScreen(_ on: Bool) async {
        do {
            let info: HubInfo = try await client.request(Method.screenPrivacy, ScreenSharingParams(enabled: on))
            hub = info
        } catch {
            toast = ToastEvent(message: HubClient.describe(error), level: "error")
        }
    }

    /// Whether the Mac's privacy screen is up (nil: this hub doesn't have one).
    var privacyScreen: Bool? { hub?.privacyScreen }

    func refreshHub() async {
        if let info: HubInfo = try? await client.request(Method.macStatus, Empty()) { hub = info }
    }

    /// Runs a request and turns a failure into a toast.
    func perform(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch {
            toast = ToastEvent(message: HubClient.describe(error), level: "error")
        }
    }
}
