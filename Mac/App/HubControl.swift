import AppKit

/// Who may connect, staying awake with the lid closed, and letting go when the hub quits.
extension Hub {
    // MARK: Who may connect

    /// Decides a connection's `hello` (`ConnectPolicy`); throws `unauthorized` when it stays out.
    func admit(_ hello: HelloParams, from client: ClientConnection) async throws {
        let origin = ConnectPolicy.origin(of: client.remote, via: client.local, allowLAN: config.listenOnLAN)
        let tokenMatches = hello.token.map { HubServer.constantTimeEquals($0, token) } ?? false
        var peer: TailnetIdentity?
        if origin == .tailnet, !tokenMatches { peer = await tailnet.identity(of: client.remote) }
        let decision = ConnectPolicy.decide(origin: origin, tokenMatches: tokenMatches, autoLink: config.autoLink,
                                            owner: tailnet.ownerID, peer: peer,
                                            linked: Set(config.linkedDevices.map(\.id)))
        if case .refused(let why) = decision {
            Log.warn("hub: refused \(hello.device) (\(hello.channel)) from \(client.remote): \(why)")
            throw WireError.unauthorized
        }
        guard !client.isClosed else { throw WireError.unauthorized }
        guard origin == .tailnet else { return }
        if decision == .linked, let peer { Log.info("hub: \(peer.name) got in by its Tailscale identity") }
        let control = hello.channel == "control"
        Task { [weak self] in
            var device = peer
            if device == nil { device = await self?.tailnet.identity(of: client.remote) }
            if let device { self?.remember(device, control: control) }
        }
    }

    // MARK: Staying awake with the lid closed

    /// The menu opened: if the one-time setup was missing, see whether it's done now.
    func recheckStayAwake() {
        if sleepArmed == false { updateStayAwake(retry: true) }
    }

    /// Decides again (`StayAwakePolicy`) and applies it: pmset when the answer changed (or `retry`: at start, when
    /// the setting changes), the mute, and the `hub` event when what the phones see moved.
    func updateStayAwake(retry: Bool = false) {
        stayAwake = StayAwakePolicy.decide(.init(enabled: config.stayAwake, armed: sleepArmed ?? false,
                                                 lidClosed: power.lidClosed, power: power.power,
                                                 sleepRequested: sleepRequested, displayInUse: power.displayInUse),
                                           wasPaused: stayAwake.batteryPaused)
        power.watchBatteryLevel = stayAwake.active && !power.power.onAC
        if let closed = power.lidClosed, closed != loggedLid {
            if loggedLid != nil { Log.info(stayAwake.lidLine(closed: closed, enabled: config.stayAwake)) }
            loggedLid = closed
        }
        if StayAwakePolicy.runsPmset(lidClosed: power.lidClosed, retry: retry, wanted: stayAwake.disableSleep,
                                     asked: sleepAsked, armed: sleepArmed) {
            sleepAsked = stayAwake.disableSleep
            setSleepDisabled(stayAwake.disableSleep)
        }
        lidMute.update(mute: stayAwake.muteOutput, outputs: SystemSoundOutputs(),
                       ending: stayAwake.muteEnds(lidClosed: power.lidClosed, displayInUse: power.displayInUse,
                                                  enabled: config.stayAwake))
        broadcastHubIfMoved()
    }

    private func setSleepDisabled(_ disabled: Bool) {
        let previous = sleepChain
        sleepChain = Task { [weak self] in
            await previous?.value
            let ok = await MacPower.setSleepDisabled(disabled)
            guard let self else { return }
            if ok, self.sleepApplied != disabled {
                Log.info("stay awake: lid-close sleep \(disabled ? "switched off" : "back to normal")")
            }
            if !ok, self.sleepArmed != false {
                Log.warn("stay awake: sudo won't run pmset without a password: run scripts/enable-lid-awake.sh once")
            }
            // Refused (the rule was removed): what the power manager reports is what holds now.
            self.sleepApplied = ok ? disabled : nil
            self.sleepArmed = ok
            self.updateStayAwake()
        }
    }

    /// A phone set the mute (`mac.levels`) while the closed lid keeps it muted: if it is the output the lid muted, the
    /// hub leaves the mute to them, and doesn't undo it when the lid opens (`LidMute.handOver`).
    func muteSetByPhone() {
        guard stayAwake.muteOutput else { return }
        lidMute.handOver(SystemSoundOutputs().current)
    }

    /// `mac.power` sleep: stay-awake lets go first (pmset can't put a Mac to sleep while sleep is switched off),
    /// and comes back when the Mac wakes.
    func sleepNow() async {
        sleepRequested = true
        updateStayAwake()
        await sleepChain?.value
        if !(await MacPower.sleepNow()) {
            sleepRequested = false
            updateStayAwake()
        }
    }

    // MARK: Quitting

    /// Quitting, or being told to stop (launchd's SIGTERM when the hub is restarted): every key and button a phone holds
    /// comes up, and the displays, normal sleep and the speakers come back first. The lock stays on in the config, so
    /// the next hub locks again. A crash or a SIGKILL can't do this: the next hub does it when it starts.
    func watchForQuit() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.letGo() }
        }
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.letGo() }
                // Then as before: the hub ends, and launchd treats it as it did.
                signal(number, SIG_DFL)
                raise(number)
            }
            source.resume()
            quitSources.append(source)
        }
    }

    private func letGo() {
        let wasHub = tookOver
        tookOver = false
        if wasHub {
            MacInput.mac.letGo()
            liveField.letGo()
            curtain.hide()
        }
        // Read here: `power` starts with the hub, and a copy still starting may quit too.
        if HubTakeover.letGoGivesSleepBack(tookOver: wasHub, announced: announced, madeWay: madeWay,
                                           hasLid: MacPower.readLid() != nil,
                                           sleepOff: sleepApplied == true || MacPower.sleepDisabled == true) {
            let ok = MacPower.setSleepDisabledNow(false)
            Log.info(ok ? "stay awake: normal sleep is back as the hub stops" : "stay awake: couldn't give normal sleep back")
        }
        guard wasHub else { return }
        lidMute.update(mute: false, outputs: SystemSoundOutputs(), ending: "the hub stops")
    }
}
