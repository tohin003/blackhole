import AppKit

/// Answers the phone's requests.
extension Hub {
    func handle(_ frame: ClientFrame, from client: ClientConnection) async {
        do {
            if client.channel == .unknown, frame.method != Method.hello {
                throw WireError.badRequest("Say hello first.")
            }
            try await route(frame, client: client)
        } catch {
            client.fail(frame.id, error)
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
            let channel: ClientConnection.Channel = switch hello.channel {
            case "screen": .screen
            case "audio": .audio
            default: .control
            }
            client.identify(channel: channel, device: hello.device)
            updateDevices()
            Log.info("hub: \(hello.device) connected (\(hello.channel)) from \(client.remote)")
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
            try await screen.watch(client: client, params: start)
            client.respond(id, OKResult())

        case Method.screenStop:
            screen.stopWatching(client: client)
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
            let change = try params(frame, MacLevelsParams.self)
            client.respond(id, try MacLevelsControl.apply(change))

        case Method.macRenew:
            try RenewalState.start(repoPath: config.repoPath)
            client.respond(id, OKResult(message: "Renewing: the Mac is building Blackhole and installing it on your iPhone."))

        case Method.macRenewAuto:
            let change = try params(frame, ScreenSharingParams.self)
            RenewalState.setAutomatic(change.enabled)
            broadcast(Event.hub, hubInfo)
            client.respond(id, hubInfo)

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
