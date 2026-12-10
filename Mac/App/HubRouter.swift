import AppKit

/// Answers the phone's requests.
extension Hub {
    func handle(_ frame: ClientFrame, from client: ClientConnection) async {
        // Until its hello succeeds, a connection gets one hello and nothing else; one that doesn't get in is closed.
        if client.channel == .unknown, frame.method != Method.hello || !client.beginHello() {
            client.refuse(frame.id, .unauthorized)
            return
        }
        do {
            try await route(frame, client: client)
        } catch {
            if client.channel == .unknown {
                client.refuse(frame.id, (error as? WireError) ?? .unauthorized)
            } else {
                client.fail(frame.id, error)
            }
        }
    }

    private func params<T: Decodable>(_ frame: ClientFrame, _ type: T.Type) throws -> T {
        guard let params = frame.params else { throw WireError.badRequest("\(frame.method) needs parameters.") }
        do {
            return try params.decode(type)
        } catch {
            throw WireError.badRequest("\(frame.method): \(error.localizedDescription)")
        }
    }

    private func route(_ frame: ClientFrame, client: ClientConnection) async throws {
        let id = frame.id
        switch frame.method {
        case Method.hello:
            let hello = try params(frame, HelloParams.self)
            guard hello.protocolVersion == WireProtocol.version else {
                throw WireError(code: "version", message: "Update Blackhole on the iPhone or the Mac: they speak different versions.")
            }
            try await admit(hello, from: client)
            let channel: ClientConnection.Channel = switch hello.channel {
            case "screen": .screen
            case "audio": .audio
            default: .control
            }
            client.identify(channel: channel, device: hello.device)
            updateDevices()
            Log.info("hub: \(hello.device) connected (\(hello.channel)) from \(client.remote)")
            // Another Mac may have renewed the iPhone app: its own date wins when it's later.
            if channel == .control, let expires = hello.appExpires, RenewalState.recordAppExpiry(expires) {
                refreshRenewal()
            }
            client.respond(id, HelloResult(hub: hubInfo))

        case Method.ping:
            client.respond(id, OKResult())

        case Method.macClock:
            // The host clock the picture's and the sound's capture times are on (step 2).
            client.respond(id, MacClockResult(hostTime: TransportClock.now()))

        case Method.screenSharing:
            let change = try params(frame, ScreenSharingParams.self)
            setScreenSharing(change.enabled)
            client.respond(id, hubInfo)

        case Method.screenPrivacy:
            let change = try params(frame, ScreenSharingParams.self)
            try await setPrivacyScreen(change.enabled)
            client.respond(id, hubInfo)

        case Method.screenDisplays:
            client.respond(id, Spaces.displays())

        case Method.screenInput:
            let input = try params(frame, ScreenInputParams.self)
            switch input.action {
            case .keyDown, .keyUp, .systemKey:
                throw WireError.badRequest("This Mac's Blackhole doesn't handle \(input.action.rawValue) yet: update it on the Mac.")
            case .dragStart, .dragMove, .dragEnd:
                guard InputInjector.trusted else {
                    throw WireError(code: "accessibility", message: "Allow Blackhole in System Settings › Privacy & Security › Accessibility to control the Mac.")
                }
                let point = InputInjector.point(display: CGDirectDisplayID(input.displayId), x: input.x ?? 0.5, y: input.y ?? 0.5)
                switch input.action {
                case .dragStart:
                    // A pick-up's press waits for the finger to move, so Finder sees a press and a drag together.
                    mouseDrag.start(at: point, by: client.id,
                                    how: input.pickedUp.map { $0 ? "picked up by a hold" : "moving" } ?? "an older phone",
                                    pressOnMove: input.pickedUp == true)
                case .dragMove: mouseDrag.move(to: point, by: client.id)
                default: mouseDrag.end(at: point, by: client.id)
                }
            default:
                // A drag still under way (its end got lost) ends before anything else happens.
                mouseDrag.interrupt()
                // Right-clicks and double clicks are logged: they're rare, and a double-tap and hold the phone didn't
                // take for one (a right-click instead of a pick-up) shows in the log beside the drags.
                switch input.action {
                case .rightClick:
                    Log.info("input: a right-click on display \(input.displayId)")
                case .doubleClick:
                    Log.info("input: a double click on display \(input.displayId)")
                case .click where (input.clickCount ?? 1) >= 2:
                    Log.info("input: a \((input.clickCount ?? 1) == 2 ? "double" : "triple") click on display \(input.displayId)")
                default:
                    break
                }
                try InputInjector.perform(input)
            }
            client.respond(id, OKResult())

        case Method.screenSpace:
            let space = try params(frame, ScreenSpaceParams.self)
            guard InputInjector.trusted else {
                ScreenService.requestAccessibility()
                throw WireError(code: "accessibility", message: "Allow Blackhole in Accessibility to switch Spaces.")
            }
            if space.missionControl == true {
                Spaces.missionControl()
                try? await Task.sleep(for: .milliseconds(250))
                client.respond(id, Spaces.displays())
            } else {
                // The answer goes once the Mac is there, so the phone's page doesn't go back meanwhile. With the
                // privacy screen up, the displays also fade to black through the switch (`PrivacyShade`).
                let (outcome, _) = await curtain.shade.shadedSwitch(
                    SpaceSwitcher(backend: SystemSpaces()), display: space.displayId, index: space.targetIndex,
                    steps: space.step, curtainShown: { [weak self] in self?.curtain.isOnScreen ?? true })
                if let from = outcome.from, let to = outcome.to, from != to {
                    let ms = Int(outcome.took / .milliseconds(1))
                    Log.info("spaces: display \(space.displayId) from Space \(from + 1) to \(to + 1): "
                        + (outcome.reached ? "there in \(ms) ms" : "not there after \(ms) ms"))
                }
                screen.spacesChanged(outcome.displays)
                client.respond(id, outcome.displays)
            }

        case Method.screenStart:
            let start = try params(frame, ScreenStartParams.self)
            // A display asleep gives no picture: it wakes for the phone.
            if screen.enabled { MacPower.wakeDisplay() }
            try await screen.watch(client: client, params: start)
            curtain.watched = screen.isWatched
            client.respond(id, OKResult())

        case Method.screenStop:
            screen.stopWatching(client: client)
            curtain.watched = screen.isWatched
            client.respond(id, OKResult())

        case Method.screenFeedback:
            // Many a second, never answered.
            screen.feedback(try params(frame, ScreenFeedback.self), from: client)

        case Method.screenViewport:
            // After a zoom or a pan settles; not answered.
            screen.viewport(try params(frame, ScreenViewportParams.self), from: client)
            client.respond(id, OKResult())

        case Method.screenTransport:
            // The picture (screen connection) or the sound (sound connection) over UDP; no versions turns it off.
            guard client.channel == .screen || client.channel == .audio else {
                throw WireError.badRequest("Ask for UDP on a screen or sound connection.")
            }
            let ask = try params(frame, ScreenTransportParams.self)
            if ask.versions.isEmpty {
                media.end(client)
                client.respond(id, OKResult())
            } else {
                client.respond(id, try await media.negotiate(ask, for: client))
            }

        case Method.screenAudio:
            guard client.channel == .audio else {
                throw WireError.badRequest("Ask for the Mac's sound on a sound connection.")
            }
            // Older phones send no parameters: AAC-LC, untimed, as before.
            let ask = frame.params.flatMap { try? $0.decode(ScreenAudioParams.self) }
            client.respond(id, try await audio.listen(client: client, ask: ask))

        case Method.macStatus:
            client.respond(id, hubInfo)

        case Method.macLevels:
            // No parameters, or nothing to set: the levels as they are.
            let change = frame.params == nil ? MacLevelsParams(displayId: nil) : try params(frame, MacLevelsParams.self)
            if change.muted != nil { muteSetByPhone() }
            client.respond(id, try MacLevelsControl.apply(change))

        case Method.macRenew:
            try RenewalState.start(repoPath: config.repoPath)
            client.respond(id, OKResult(message: "Renewing: the Mac is building Blackhole and installing it on your iPhone."))

        case Method.macRenewAuto:
            let change = try params(frame, ScreenSharingParams.self)
            RenewalState.setAutomatic(change.enabled)
            broadcastHub()
            client.respond(id, hubInfo)

        case Method.macStayAwake:
            let change = try params(frame, ScreenSharingParams.self)
            setStayAwake(change.enabled)
            client.respond(id, hubInfo)

        case Method.macPower:
            let ask = try params(frame, MacPowerParams.self)
            Log.info("mac: \(client.device) asks for \(ask.action.rawValue)")
            switch ask.action {
            case .displayWake:
                MacPower.wakeDisplay()
            case .displaySleep:
                try await MacPower.sleepDisplay()
            case .sleep:
                // The answer goes first: the Mac may be asleep before pmset returns.
                client.respond(id, OKResult())
                await sleepNow()
                return
            case .restart:
                try await MacPower.askLoginWindow(AEEventID(kAERestart))
            case .shutDown:
                try await MacPower.askLoginWindow(AEEventID(kAEShutDown))
            }
            client.respond(id, OKResult())

        case Method.macClipboardGet:
            client.respond(id, ClipboardText(text: try await MacClipboard.read()))

        case Method.macClipboardSet:
            guard let text = try params(frame, ClipboardText.self).text else {
                throw WireError.badRequest("mac.clipboard.set needs text.")
            }
            MacClipboard.write(text)
            client.respond(id, OKResult())

        case Method.tailnetPeers:
            client.respond(id, await tailnet.macPeers())

        case Method.macPermission:
            let permission = try params(frame, PermissionParams.self)
            switch permission.kind {
            case "screen": ScreenService.requestScreenRecording()
            case "accessibility": ScreenService.requestAccessibility()
            default: throw WireError.badRequest("Unknown permission \(permission.kind).")
            }
            client.respond(id, OKResult(message: "macOS is asking on the Mac. Use the Screen tab to answer it."))

        default:
            throw WireError.badRequest("Unknown request \(frame.method).")
        }
    }
}
