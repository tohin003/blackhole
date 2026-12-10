import AppKit
import LocalAuthentication
import Network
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
    /// The mute while the lid is closed, which gives back exactly what it took.
    @ObservationIgnored var lidMute = LidMute(marker: HubPaths.lidMuted)
    /// The Mac's own output volume and mute.
    @ObservationIgnored private let output = OutputWatch()
    @ObservationIgnored private var outputPending = false
    /// What the phones were last told of the lid, the power source, staying awake and the output.
    @ObservationIgnored private var pushed: PushedState?
    @ObservationIgnored private var server: HubServer?
    @ObservationIgnored private var clients: [UUID: ClientConnection] = [:]
    /// Interface changes, and the tailnet addresses they last left (Tailscale's own interface): the CLI is asked again
    /// only when those change.
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var tailnetSeen: [String] = []
    @ObservationIgnored private var tailnetCheck: Task<Void, Never>?
    /// renew.sh's folder, watched for its state, its lock and the automatic-renewal switch; and a look again in a
    /// minute while a renewal runs.
    @ObservationIgnored private var renewalWatch: DispatchSourceFileSystemObject?
    @ObservationIgnored private var renewalRecheck: Task<Void, Never>?
    private(set) var connectedDevices: [String] = []
    private(set) var listening: [String] = []
    /// The iPhone app's signing (renew.sh's state), read again whenever its folder changes.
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
        // A Mac locked from the phone stays locked through a restart or a crash of the hub, also when the lock can't
        // go up yet (a new build not yet allowed in Accessibility): it goes up as soon as macOS lets it.
        if config.locked {
            Task { [weak self] in
                let up = await Retry.lock(wanted: { self.map { $0.config.locked && !$0.curtain.isOn } ?? false },
                                          show: { try await self?.setPrivacyScreen(true) },
                                          wait: { try? await Task.sleep(for: $0) })
                if up { Log.info("privacy screen: back on, as it was when the hub stopped") }
            }
        }
        // A phone that holds keys is pinged, so one that goes quiet lets go of them within seconds.
        MacInput.mac.watchHolding { [weak self] phone, holding in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.clients[phone]?.watchForSilence(holding) }
            }
        }

        watchRenewal()
        refreshRenewal()

        let server = HubServer(port: config.port, tailnet: tailnet)
        server.onConnection = { [weak self] client in self?.register(client) }
        self.server = server
        tailnetSeen = LANAddresses.tailnet()
        followTailnet()
        followNetwork()
        Log.info("hub: started, version \(Self.version)")
    }

    /// Follows Tailscale coming up, going down or changing address, which shows as a change of the interfaces.
    private func followNetwork() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            MainActor.assumeIsolated { self?.networkChanged() }
        }
        monitor.start(queue: .main)
        network = monitor
    }

    private func networkChanged() {
        let seen = LANAddresses.tailnet()
        // Also while an address isn't listened on: the last round of asking may have given up.
        guard seen != tailnetSeen || Retry.tailnet(interfaces: seen, listening: listening, attempt: 0) != nil else { return }
        tailnetSeen = seen
        followTailnet()
    }

    /// Asks Tailscale for this Mac's tailnet address and listens on it. Tailscale may put its address on the interface
    /// well before its CLI answers with it (at login): while the interface has an address the hub doesn't listen on,
    /// it asks again, soon and then less often (`Retry.tailnet`), and stops once it listens there, the address goes,
    /// or after ten minutes; the next change of the network starts it again.
    private func followTailnet() {
        tailnetCheck?.cancel()
        tailnetCheck = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self else { return }
                await self.tailnet.refresh()
                guard !Task.isCancelled else { return }
                self.bind()
                let seen = LANAddresses.tailnet()
                guard let wait = Retry.tailnet(interfaces: seen, listening: self.listening, attempt: attempt) else {
                    if attempt > 0, !seen.isEmpty, !seen.contains(where: self.listening.contains) {
                        Log.warn("hub: Tailscale still doesn't say \(seen.joined(separator: ", ")): asking again when the network changes")
                    }
                    return
                }
                if attempt == 0 {
                    Log.info("hub: Tailscale's interface has \(seen.joined(separator: ", ")), which it doesn't say yet: asking again")
                }
                attempt += 1
                try? await Task.sleep(for: wait)
            }
        }
    }

    private func watchRenewal() {
        let folder = (HubPaths.renewState as NSString).deletingLastPathComponent
        let descriptor = open(folder, O_EVTONLY)
        guard descriptor >= 0 else {
            Log.warn("renew: can't watch \(folder): the renewal shows what it was until the menu opens")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            MainActor.assumeIsolated {
                guard let self, let source else { return }
                // The folder itself went (an uninstall, a reinstall): watch the new one.
                if !source.data.isDisjoint(with: [.delete, .rename]) {
                    source.cancel()
                    HubPaths.prepare()
                    self.watchRenewal()
                }
                self.refreshRenewal()
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        renewalWatch = source
    }

    private func bind() {
        server?.bind(hosts: tailnet.listenHosts)
        listening = server?.boundHosts ?? []
        media.listen(on: tailnet.ipv4)
    }

    // MARK: Clients

    private func register(_ client: ClientConnection) {
        // Each connection that hasn't said hello yet costs a little (up to `ClientConnection.helloLimit`).
        let waiting = clients.values.filter { $0.channel == .unknown }
        if let index = ClientConnection.toClose(forNewcomerFrom: client.remote, waiting: waiting.map { (remote: $0.remote, opened: $0.opened) }) {
            Log.warn("hub: closed \(waiting[index].remote)'s oldest connection waiting to say hello, to make room for \(client.remote)")
            waiting[index].close()
        }
        clients[client.id] = client
        client.onFrame = { [weak self] client, frame in
            guard let self else { return }
            // Input goes to the input queue as it arrives, with no task in between, so it keeps the phone's order.
            if frame.method == Method.screenInput, client.channel != .unknown {
                self.input(frame, from: client, received: DispatchTime.now().uptimeNanoseconds)
                return
            }
            Task { await self.handle(frame, from: client) }
        }
        client.onClose = { [weak self] client in
            guard let self else { return }
            self.screen.stopWatching(client: client)
            self.curtain.watched = self.screen.isWatched
            MacInput.mac.phoneLeft(client.id)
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
        // renew.sh takes its lock away when it ends, which the folder's watch sees; one killed outright leaves it.
        if latest?.running == true, renewalRecheck == nil {
            renewalRecheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                self?.renewalRecheck = nil
                self?.refreshRenewal()
            }
        }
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

    /// "Unlock…" in the menu. With the curtain up, its own unlock. With the lock stored but not up yet (`Retry.lock`)
    /// there is no curtain to unlock on: the system's Touch ID or password panel, after which the stored lock goes,
    /// so the retry stops, and a curtain that came up meanwhile goes down.
    func unlockAtTheMac() {
        if curtain.isOn {
            curtain.beginUnlocking()
            return
        }
        Task {
            let context = LAContext()
            guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                     localizedReason: "turn off the privacy screen")) == true,
                  config.locked else { return }
            Log.info("privacy screen: unlocked at the Mac from the menu")
            curtain.hide()
            privacyScreenUnlocked()
        }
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
