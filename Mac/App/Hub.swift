import AppKit
import Observation
import UserNotifications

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
    /// The lid and the power source.
    @ObservationIgnored let power = MacPower()
    /// The newest stay-awake decision.
    var stayAwake = StayAwakePolicy(disableSleep: false, active: false, muteOutput: false, batteryPaused: false,
                                    note: nil)
    /// Whether `sudo -n pmset` worked the last time the hub tried (nil: not tried yet).
    var sleepArmed: Bool?
    /// What the hub last asked pmset for, and what it last set.
    @ObservationIgnored var sleepAsked: Bool?
    @ObservationIgnored var sleepApplied: Bool?
    /// pmset runs one after another.
    @ObservationIgnored var sleepChain: Task<Void, Never>?
    /// The phone asked the Mac to sleep: stay-awake lets go until it wakes.
    @ObservationIgnored var sleepRequested = false
    @ObservationIgnored var quitSources: [DispatchSourceSignal] = []
    /// A phone set the mute while the closed lid had it muted: theirs stands until the lid opens, and after.
    @ObservationIgnored var lidMuteHandedOver = false
    /// The Mac's own output volume and mute.
    @ObservationIgnored private let output = OutputWatch()
    @ObservationIgnored private var outputPending = false
    /// What the phones were last told of the lid, the power source, staying awake and the output.
    @ObservationIgnored private var pushed: PushedState?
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
        watchForQuit()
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
        tailnet.allowLAN = config.listenOnLAN

        power.onChange = { [weak self] in self?.updateStayAwake() }
        power.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sleepRequested = false
                self.power.refresh()
                self.updateStayAwake()
            }
        }
        output.onChange = { [weak self] in self?.outputChanged() }
        output.start()
        // Reasserted on every start: a hub that crashed may have left sleep switched off, or the mute on.
        updateStayAwake(retry: true)
        // A Mac locked from the phone stays locked through a restart or a crash of the hub.
        if config.locked {
            Task {
                do {
                    try await setPrivacyScreen(true)
                    Log.info("privacy screen: back on, as it was when the hub stopped")
                } catch {
                    Log.warn("privacy screen: couldn't put the lock back: \((error as? WireError)?.message ?? error.localizedDescription)")
                    setLocked(false)
                }
            }
        }

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshRenewal()
                try? await Task.sleep(for: .seconds(60))
            }
        }

        let server = HubServer(port: config.port, tailnet: tailnet)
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
        // Each connection that hasn't said hello yet costs a little: only a few at once from one address (a phone
        // opens three), so one device knocking can't keep the others out.
        guard clients.values.filter({ $0.channel == .unknown && $0.remote == client.remote }).count < 8 else {
            Log.warn("hub: refused \(client.remote): too many connections waiting to say hello")
            client.close()
            return
        }
        clients[client.id] = client
        client.onFrame = { [weak self] client, frame in
            guard let self else { return }
            Task { await self.handle(frame, from: client) }
        }
        client.onClose = { [weak self] client in
            guard let self else { return }
            self.screen.stopWatching(client: client)
            self.curtain.watched = self.screen.isWatched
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
                privacyScreen: curtain.isOn, id: config.id, kind: power.lidClosed == nil ? "desktop" : "laptop",
                model: MacPower.model, osVersion: MacPower.osVersion, power: power.power, lidClosed: power.lidClosed,
                stayAwake: stayAwakeInfo, load: MacPower.load(), autoLink: config.autoLink,
                volume: OutputVolume.volume, muted: OutputVolume.muted)
    }

    /// Nil on a Mac without a lid.
    var stayAwakeInfo: StayAwakeInfo? {
        guard power.lidClosed != nil else { return nil }
        return StayAwakeInfo(enabled: config.stayAwake, armed: sleepArmed ?? false,
                             active: sleepApplied ?? MacPower.sleepDisabled ?? false, note: stayAwake.note)
    }

    private struct PushedState: Equatable {
        var lidClosed: Bool?
        var onAC: Bool
        var stayAwake: StayAwakeInfo?
        var volume: Double?
        var muted: Bool?
    }

    private var pushedState: PushedState {
        PushedState(lidClosed: power.lidClosed, onAC: power.power.onAC, stayAwake: stayAwakeInfo,
                    volume: OutputVolume.volume, muted: OutputVolume.muted)
    }

    /// The `hub` event to every phone. Battery level and load aren't pushed: the phone asks `mac.status`.
    func broadcastHub() {
        pushed = pushedState
        guard clients.values.contains(where: { $0.channel == .control }) else { return }
        broadcast(Event.hub, hubInfo)
    }

    func broadcastHubIfMoved() {
        guard pushedState != pushed else { return }
        broadcastHub()
    }

    /// The output's mute or volume moved: the phones hear of it, a slider's run of changes as one event.
    private func outputChanged() {
        guard !outputPending else { return }
        outputPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            MainActor.assumeIsolated {
                self?.outputPending = false
                self?.broadcastHubIfMoved()
            }
        }
    }

    // MARK: Settings

    func refreshRenewal() {
        let latest = RenewalState.read()
        guard latest != renewal else { return }
        renewal = latest
        broadcastHub()
    }

    /// Turns the live screen on or off for every phone.
    func setScreenSharing(_ enabled: Bool) {
        config.screenSharing = enabled
        config.save()
        screen.enabled = enabled
        audio.enabled = enabled
        curtain.watched = screen.isWatched
        Log.info("screen: sharing turned \(enabled ? "on" : "off")")
        broadcastHub()
    }

    /// Links iPhones and iPads on this Mac's Tailscale account without the pairing token, or only those linked before.
    func setAutoLink(_ on: Bool) {
        config.autoLink = on
        config.save()
        Log.info("hub: linking devices automatically turned \(on ? "on" : "off")")
        broadcastHub()
    }

    /// "Stay awake with the lid closed", from the phone or the menu.
    func setStayAwake(_ enabled: Bool) {
        config.stayAwake = enabled
        config.save()
        Log.info("stay awake: turned \(enabled ? "on" : "off")")
        updateStayAwake(retry: true)
        broadcastHub()
    }

    /// Keeps the record of linked devices: a new one is written down (and announced once), a known one's last time
    /// is updated once per phone connection (its control channel).
    func remember(_ device: TailnetIdentity, control: Bool) {
        guard control || !config.linkedDevices.contains(where: { $0.id == device.stableID }) else { return }
        if config.link(device, at: .now) {
            Log.info("hub: linked a new device, \(device.name)")
            Self.announce(device.name)
        }
        config.save()
    }

    private static func announce(_ name: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else {
                Log.info("hub: notifications are off for Blackhole, so the new device wasn't announced")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "New device linked"
            content.body = "\(name) can now see and control this Mac with Blackhole."
            center.add(UNNotificationRequest(identifier: "linked-\(name)", content: content, trigger: nil))
        }
    }

    /// The lock: covers the Mac's displays, or uncovers them. Works whether or not anyone watches, and stays on
    /// through a restart of the hub.
    func setPrivacyScreen(_ on: Bool) async throws {
        curtain.watched = screen.isWatched
        if on { try curtain.show() } else { curtain.hide() }
        setLocked(curtain.isOn)
        // While it's up, the streams leave it out: the phone keeps seeing what's under it.
        await screen.hide(windows: curtain.windowIDs)
        broadcastHub()
    }

    private func setLocked(_ on: Bool) {
        guard config.locked != on else { return }
        config.locked = on
        config.save()
    }

    /// A display came or went, so the privacy screen has new windows: the streams leave those out instead.
    private func privacyScreenMoved() {
        Task { await screen.hide(windows: curtain.windowIDs) }
    }

    private func privacyScreenUnlocked() {
        setLocked(false)
        broadcastHub()
        broadcast(Event.toast, ToastEvent(message: "Someone unlocked the Mac at its keyboard.", level: "warning"))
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
