import AppKit

/// Who may connect, staying awake with the lid closed, and letting go when the hub quits.
extension Hub {
    // MARK: Who may connect

    /// Decides a connection's `hello` (`ConnectPolicy`); throws `unauthorized` when it stays out.
    func admit(_ hello: HelloParams, from client: ClientConnection) async throws {
        let origin = ConnectPolicy.origin(of: client.remote, allowLAN: config.listenOnLAN)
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
        // Never on a Mac without a lid; while unarmed, only when asked to try again.
        if power.lidClosed != nil, retry || (stayAwake.disableSleep != sleepAsked && sleepArmed != false) {
            sleepAsked = stayAwake.disableSleep
            setSleepDisabled(stayAwake.disableSleep)
        }
        muteForLid(stayAwake.muteOutput)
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
            if ok { self.sleepApplied = disabled }
            self.sleepArmed = ok
            self.updateStayAwake()
        }
    }

    /// Mutes the output while the lid is closed and the Mac stays awake, and puts it back as it was. A marker file
    /// remembers that the hub muted it, so a hub that crashed unmutes when it starts again.
    private func muteForLid(_ mute: Bool) {
        let marked = FileManager.default.fileExists(atPath: HubPaths.lidMuted)
        if !mute { lidMuteHandedOver = false }
        if mute, !marked, !lidMuteHandedOver {
            // Already muted (or no output): left as it is, and as it is when the lid opens.
            guard OutputVolume.muted == false else { return }
            do {
                FileManager.default.createFile(atPath: HubPaths.lidMuted, contents: Data())
                try OutputVolume.setMuted(true)
                Log.info("stay awake: the lid is closed, so the speakers are muted")
            } catch {
                try? FileManager.default.removeItem(atPath: HubPaths.lidMuted)
                Log.warn("stay awake: couldn't mute the speakers: \((error as? WireError)?.message ?? error.localizedDescription)")
            }
        } else if !mute, marked {
            try? FileManager.default.removeItem(atPath: HubPaths.lidMuted)
            do {
                try OutputVolume.setMuted(false)
                Log.info("stay awake: the speakers are back as they were")
            } catch {
                Log.warn("stay awake: couldn't unmute the speakers: \((error as? WireError)?.message ?? error.localizedDescription)")
            }
        }
    }

    /// A phone set the mute (`mac.levels`) while the closed lid keeps it muted: the hub leaves the mute to them, and
    /// doesn't undo it when the lid opens.
    func muteSetByPhone() {
        guard stayAwake.muteOutput else { return }
        lidMuteHandedOver = true
        try? FileManager.default.removeItem(atPath: HubPaths.lidMuted)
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

    /// Quitting, or being told to stop (launchd's SIGTERM when the hub is restarted): the displays, normal sleep and
    /// the speakers come back first. The lock stays on in the config, so the next hub locks again. A crash or a
    /// SIGKILL can't do this: the next hub does it when it starts.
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
        curtain.hide()
        if power.lidClosed != nil, sleepApplied == true || MacPower.sleepDisabled == true {
            let ok = MacPower.setSleepDisabledNow(false)
            Log.info(ok ? "stay awake: normal sleep is back as the hub stops" : "stay awake: couldn't give normal sleep back")
        }
        muteForLid(false)
    }
}
