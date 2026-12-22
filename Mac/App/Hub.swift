import AppKit
import LocalAuthentication
import Network
import notify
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
    /// A person's Stop at the Mac, for the picture and the sound.
    let stopAtTheMac: StopAtTheMac
    let screen: ScreenService
    let audio: AudioService
    /// The picture and sound over UDP, for phones that set it up.
    @ObservationIgnored let media = MediaTransport()
    @ObservationIgnored let curtain = PrivacyCurtain()
    /// The text field a phone clicked in, in its text box.
    @ObservationIgnored private(set) lazy var liveField = FieldFollower(fields: SystemFields(), input: .mac) { [weak self] phone, event in
        // The main queue keeps the events and the answers to edits in their order.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self?.clients[phone]?.emit(Event.field, event) }
        }
    }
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
    /// No older copy runs any more and this one has started: it owns the settings, sleep, the mute, the lock and the
    /// keys, and lets go of them as it quits. Until then the menu and the settings change nothing; one that quits before
    /// holds none of them, but may give sleep back (`HubTakeover.letGoGivesSleepBack`).
    var tookOver = false
    /// It quits because a newer copy asked: that one sets sleep as it decides.
    @ObservationIgnored var madeWay = false
    /// It told the running copies it started: those that heard left sleep to it, also if it quits before taking over.
    @ObservationIgnored var announced = false
    /// The mute while the lid is closed, which gives back exactly what it took.
    @ObservationIgnored var lidMute = LidMute(marker: HubPaths.lidMuted)
    /// The lid as the log last told it (nil: not yet, at start).
    @ObservationIgnored var loggedLid: Bool?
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
    /// Where the one-time setup puts its sudo rule (`scripts/enable-lid-awake.sh`); world-readable, so it can be watched.
    static let sudoersFolder = "/private/etc/sudoers.d"
    @ObservationIgnored private var sudoersWatch: FolderWatch?
    private(set) var connectedDevices: [String] = []
    private(set) var listening: [String] = []
    /// Why the hub can't listen (another program holds its port), for the menu.
    private(set) var serverProblem: String?
    /// The iPhone app's signing (renew.sh's state), read again whenever its folder changes.
    private(set) var renewal: RenewalInfo?

    init() {
        HubPaths.prepare()
        token = PairingToken.loadOrCreate()
        let stopAtTheMac = StopAtTheMac()
        self.stopAtTheMac = stopAtTheMac
        screen = ScreenService(atTheMac: stopAtTheMac)
        audio = AudioService(atTheMac: stopAtTheMac)
    }

    /// Makes way for a newer hub from now on, asks an older one to make way for this one (`HubTakeover`), and once it
    /// has gone, starts.
    func start() {
        watchForQuit()
        let me = getpid()
        guard let bundleID = Bundle.main.bundleIdentifier else { return begin() }
        let name = HubTakeover.notification(bundleID: bundleID)
        var token: Int32 = 0
        let status = notify_register_dispatch(name, &token, .main) { [weak self] token in
            var announced: UInt64 = 0
            notify_get_state(token, &announced)
            guard HubTakeover.makesWay(me: me, announced: announced, isHub: { Self.isRunningCopy($0, bundleID: bundleID) })
            else { return }
            Log.info("hub: a newer Blackhole started (process \(announced)): this one quits")
            MainActor.assumeIsolated {
                self?.madeWay = true
                NSApp.terminate(nil)
            }
        }
        if status == NOTIFY_STATUS_OK {
            notify_set_state(token, UInt64(me))
            notify_post(name)
            announced = true
        } else {
            Log.warn("hub: couldn't register for \(name) (\(status)): a newer copy will end this one with a signal")
        }
        Task { [weak self] in
            await self?.makeWay(bundleID: bundleID, me: me)
            self?.begin()
        }
    }

    /// Whether `pid` is a running copy of this app, started by this user.
    nonisolated private static func isRunningCopy(_ pid: Int32, bundleID: String) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid() else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID
    }

    /// Waits for the copies that ran when it asked to quit, ending those that don't (`HubTakeover.next`).
    private func makeWay(bundleID: String, me: pid_t) async {
        func running() -> [Int32] {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier).filter { $0 != me }
        }
        func named(_ pids: [Int32]) -> String { "process " + pids.map(String.init).joined(separator: ", ") }
        let asked = ContinuousClock.now
        var signalled: [Int32: Int32] = [:]
        let first = running()
        if !first.isEmpty { Log.info("hub: another Blackhole is running (\(named(first))): asking it to quit") }
        while true {
            let others = running()
            switch HubTakeover.next(older: first, running: others, waited: .now - asked, signalled: signalled) {
            case .takeOver:
                let left = first.filter(others.contains)
                if !left.isEmpty { Log.warn("hub: \(named(left)) still runs: starting anyway") }
                return
            case .wait:
                // Only while an older copy is quitting, for at most `HubTakeover`'s few seconds.
                try? await Task.sleep(for: .milliseconds(100))
            case .terminate(let pids):
                pids.forEach { Darwin.kill($0, SIGTERM); signalled[$0] = SIGTERM }
                Log.warn("hub: \(named(pids)) didn't quit when asked: sent it SIGTERM")
            case .kill(let pids):
                pids.forEach { Darwin.kill($0, SIGKILL); signalled[$0] = SIGKILL }
                Log.warn("hub: \(named(pids)) still runs: ended it")
            }
        }
    }

    /// Starts serving: after any older copy has let go.
    private func begin() {
        tookOver = true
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

        power.onChange = { [weak self] in
            guard let self else { return }
            self.updateStayAwake()
            self.curtain.onAC = self.power.power.onAC
            self.displaysMayBeBack()
        }
        power.start()
        curtain.onAC = power.power.onAC
        // A capture that stopped on its own (the lid closed, the display slept) starts again once a display is back.
        let signs = [(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
                     (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification),
                     (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification)]
        for (center, name) in signs {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.displaysMayBeBack() }
            }
        }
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
        // The one-time setup's rule coming or going (scripts/enable-lid-awake.sh, or by hand): tried again at once.
        sudoersWatch = FolderWatch(Self.sudoersFolder) { [weak self] in self?.updateStayAwake(retry: true) }
        if sudoersWatch == nil {
            Log.warn("stay awake: can't watch \(Self.sudoersFolder): the one-time setup is seen when the menu opens")
        }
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
        MacInput.mac.watchClicks { [liveField] phone, point in liveField.clicked(phone, at: point) }

        watchRenewal()
        refreshRenewal()

        let server = HubServer(port: config.port, tailnet: tailnet)
        server.onConnection = { [weak self] client in self?.register(client) }
        server.onChange = { [weak self, weak server] in
            self?.serverProblem = server?.problem
            self?.listening = server?.boundHosts ?? []
        }
        self.server = server
        tailnetSeen = LANAddresses.tailnet()
        followTailnet()
        followNetwork()
        Log.info("hub: started, version \(Self.version)")
    }

    private func displaysMayBeBack() {
        screen.displaysMayBeBack()
        audio.displaysMayBeBack()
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
        if let index = ClientConnection.toClose(forNewcomerFrom: client.remote, waiting: waiting.map {
            (remote: $0.remote, opened: $0.opened,
             lan: ![.tailnet, .loopback].contains(ConnectPolicy.origin(of: $0.remote, via: $0.local, allowLAN: config.listenOnLAN)))
        }) {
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
            // Edits keep their place among the clicks and keys too.
            if Method.fields.contains(frame.method), client.channel != .unknown {
                self.field(frame, from: client)
                return
            }
            Task { await self.handle(frame, from: client) }
        }
        client.onClose = { [weak self] client in
            guard let self else { return }
            self.screen.stopWatching(client: client)
            self.curtain.watched = self.screen.isWatched
            MacInput.mac.phoneLeft(client.id)
            self.liveField.phoneLeft(client.id)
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
        guard tookOver else { return }
        config.screenSharing = enabled
        config.save()
        if !enabled { stopAtTheMac.liveScreenOff() }
        screen.enabled = enabled
        audio.enabled = enabled
        curtain.watched = screen.isWatched
        Log.info("screen: sharing turned \(enabled ? "on" : "off")")
        broadcastHub()
    }

    /// Links iPhones and iPads on this Mac's Tailscale account without the pairing token, or only those linked before.
    func setAutoLink(_ on: Bool) {
        guard tookOver else { return }
        config.autoLink = on
        config.save()
        Log.info("hub: linking devices automatically turned \(on ? "on" : "off")")
        broadcastHub()
    }

    /// "Stay awake with the lid closed", from the phone or the menu.
    func setStayAwake(_ enabled: Bool) {
        guard tookOver else { return }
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
        guard tookOver else { return }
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

    /// "Unlock…" in the menu, for a lock that is stored but not up yet (`Retry.lock`): with the curtain up it does
    /// nothing (`LockMenu`), and a key or click at the Mac unlocks. There is no curtain to unlock on: the system's
    /// Touch ID or password panel, after which the stored lock goes, so the retry stops, and a curtain that came up
    /// meanwhile goes down.
    func unlockAtTheMac() {
        guard tookOver, LockMenu.endsLock(curtainUp: curtain.isOn) else { return }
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
