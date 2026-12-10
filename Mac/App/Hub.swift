import AppKit
import Observation

/// The Mac side of Blackhole: the server the phone talks to and the screen it shares.
@MainActor
@Observable
final class Hub {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

    private(set) var config = HubConfig()
    let token: String
    let tailnet = TailnetGuard()
    let screen = ScreenService()
    /// A phone's live drag (double-tap and drag): the Mac's button never stays down after it.
    let mouseDrag = MouseDragSession(poster: SystemMousePoster())
    let audio = AudioService()
    /// The picture and sound over UDP, for phones that set it up.
    @ObservationIgnored let media = MediaTransport()
    @ObservationIgnored let curtain = PrivacyCurtain()
    @ObservationIgnored private var server: HubServer?
    @ObservationIgnored private var clients: [UUID: ClientConnection] = [:]
    private(set) var connectedDevices: [String] = []
    private(set) var listening: [String] = []
    /// The iPhone app's signing (renew.sh's state), read again every minute and after any renewal action.
    private(set) var renewal: RenewalInfo?

    init() {
        HubPaths.prepare()
        token = PairingToken.loadOrCreate()
    }

    func start() {
        // A hub that crashed or was killed with the privacy screen up may have left the displays black.
        if let given = DisplayBlackout.recover(output: SystemDisplayOutput(), markerPath: DisplayBlackout.markerPath), given > 0 {
            Log.warn("privacy screen: gave back \(given) display(s) that an earlier hub left black")
        }
        config = HubConfig.load()
        screen.enabled = config.screenSharing
        audio.enabled = config.screenSharing
        media.onStarted = { [weak self] client in
            if client.channel == .screen { self?.screen.mediaStarted(client) }
        }
        media.onEvent = { [weak self] event, client in
            switch client.channel {
            case .screen: self?.screen.mediaEvent(event, from: client)
            case .audio: self?.audio.mediaEvent(event, from: client)
            case .control, .unknown: break
            }
        }
        media.onEnded = { [weak self] client in
            switch client.channel {
            case .screen: self?.screen.mediaEnded(client)
            case .audio: self?.audio.mediaEnded(client)
            case .control, .unknown: break
            }
        }
        curtain.onUnlocked = { [weak self] in self?.privacyScreenUnlocked() }
        curtain.onCovered = { [weak self] in self?.privacyScreenMoved() }
        if config.repoPath == nil, let repo = Bundle.main.object(forInfoDictionaryKey: "BlackholeRepository") as? String,
           !repo.isEmpty, !repo.contains("$(") {
            config.repoPath = repo
        }
        config.save()
        tailnet.requireSameUser = config.requireSameTailnetUser
        tailnet.allowLAN = config.listenOnLAN

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshRenewal()
                try? await Task.sleep(for: .seconds(60))
            }
        }

        let server = HubServer(port: config.port, token: token, tailnet: tailnet)
        server.onConnection = { [weak self] client in self?.register(client) }
        self.server = server
        Task {
            await tailnet.refresh()
            bind()
            // Follow Tailscale coming up, going down or changing address.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if await tailnet.refresh() { bind() }
            }
        }
        Log.info("hub: started, version \(Self.version)")
    }

    private func bind() {
        server?.bind(hosts: tailnet.listenHosts)
        listening = server?.boundHosts ?? []
        media.listen(on: tailnet.ipv4)
    }

    // MARK: Clients

    private func register(_ client: ClientConnection) {
        clients[client.id] = client
        client.onFrame = { [weak self] client, frame in
            guard let self else { return }
            Task { await self.handle(frame, from: client) }
        }
        client.onClose = { [weak self] client in
            guard let self else { return }
            self.screen.stopWatching(client: client)
            self.mouseDrag.clientLeft(client.id)
            self.audio.stopListening(client: client)
            self.media.end(client)
            self.clients[client.id] = nil
            self.updateDevices()
            Log.info("hub: \(client.device) (\(client.remote)) disconnected")
        }
        Log.info("hub: connection from \(client.remote)")
    }

    func updateDevices() {
        connectedDevices = Array(Set(clients.values.filter { $0.channel == .control }.map(\.device))).sorted()
    }

    func broadcast<T: Encodable>(_ event: String, _ value: T) {
        for client in clients.values where client.channel == .control {
            client.emit(event, value)
        }
    }

    var hubInfo: HubInfo {
        HubInfo(macName: Host.current().localizedName ?? "Mac", user: NSUserName(), version: Self.version,
                tailscaleName: tailnet.dnsName, tailscaleIP: tailnet.ipv4, port: config.port,
                screenRecording: ScreenService.screenRecordingAllowed, accessibility: InputInjector.trusted,
                renewal: RenewalState.read(), clients: connectedDevices.count, screenSharing: config.screenSharing,
                privacyScreen: curtain.isOn)
    }

    // MARK: Settings

    func refreshRenewal() {
        let latest = RenewalState.read()
        guard latest != renewal else { return }
        renewal = latest
        broadcast(Event.hub, hubInfo)
    }

    /// Turns the live screen on or off for every phone.
    func setScreenSharing(_ enabled: Bool) {
        config.screenSharing = enabled
        config.save()
        screen.enabled = enabled
        audio.enabled = enabled
        Log.info("screen: sharing turned \(enabled ? "on" : "off")")
        broadcast(Event.hub, hubInfo)
    }

    /// Covers the Mac's displays while the phone drives it, or uncovers them.
    func setPrivacyScreen(_ on: Bool) async throws {
        if on { try curtain.show() } else { curtain.hide() }
        // While it's up, the streams leave it out: the phone keeps seeing what's under it.
        await screen.hide(windows: curtain.windowIDs)
        broadcast(Event.hub, hubInfo)
    }

    /// A display came or went, so the privacy screen has new windows: the streams leave those out instead.
    private func privacyScreenMoved() {
        Task { await screen.hide(windows: curtain.windowIDs) }
    }

    private func privacyScreenUnlocked() {
        broadcast(Event.hub, hubInfo)
        broadcast(Event.toast, ToastEvent(message: "The privacy screen was unlocked at the Mac.", level: "warning"))
        Task { await screen.hide(windows: []) }
    }

    /// A pairing link the phone can open (blackhole://pair?...), for re-pairing without rebuilding the app.
    var pairingLink: String {
        var components = URLComponents()
        components.scheme = "blackhole"
        components.host = "pair"
        var hosts: [String] = []
        if let name = tailnet.dnsName { hosts.append(name) }
        if let ip = tailnet.ipv4 { hosts.append(ip) }
        components.queryItems = [
            URLQueryItem(name: "hosts", value: hosts.joined(separator: ",")),
            URLQueryItem(name: "port", value: "\(config.port)"),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "name", value: Host.current().localizedName ?? "Mac"),
        ]
        return components.string ?? ""
    }
}
