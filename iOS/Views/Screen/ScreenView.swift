import SwiftUI

/// One Mac's screen, live, at full width with nothing over it but two glass bars: on top the way back, the Mac's name
/// (a switcher to any other online Mac) and the live numbers; at the bottom Keys, Lock, the Spaces, Sound and More.
/// Swipe sideways to move between Spaces, tap to click, touch and hold (or tap with two fingers) to right-click,
/// double-tap and drag to drag, pinch to zoom in on a small button, and drag to scroll (Drag to Scroll, on unless
/// turned off in More; off, a sideways drag pages the Spaces). Landscape lays the phone on its side for a bigger picture, with every control beside it
/// (`ScreenStage`); the rest of the app stays upright.
struct ScreenView: View {
    var macID: String
    var switchTo: (String) -> Void
    var showMore: () -> Void
    @Environment(Fleet.self) private var fleet

    var body: some View {
        if let mac = fleet.mac(macID) {
            MacScreen(mac: mac, switchTo: switchTo, showMore: showMore)
                .id(mac.id)
        }
    }
}

private struct MacScreen: View {
    var mac: MacConnection
    var switchTo: (String) -> Void
    var showMore: () -> Void
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @State private var screen = ScreenClient()
    @State private var displays: [DisplayInfo] = []
    @State private var displayId: UInt32?
    /// Which Space's page shows, and when the Mac switches (`SpaceFollower`).
    @State private var follower = SpaceFollower()
    /// Each Space's latest still, refreshed while it's live, for its page when it isn't.
    @State private var snapshots: [UInt64: UIImage] = [:]
    /// The still before each Space's latest, and when the latest was taken: a still taken just before the Mac switched
    /// by itself may already show the next Space.
    @State private var olderSnapshots: [UInt64: (image: UIImage, taken: ContinuousClock.Instant)] = [:]
    @State private var keysUp = false
    @State private var keyboard = MacKeyboard()
    @State private var keyQueue = InputQueue()
    /// The Mac keys in the iPhone keyboard's place.
    @State private var showingMacKeys = false
    @State private var showingRecorder = false
    @State private var showingTextBox = false
    /// The text box has the iPhone's keyboard.
    @State private var typingInBox = false
    /// The hub answered a key press with "bad request": it's from before the full keyboard.
    @State private var keysUnsupported = false
    /// Drag to Scroll: a drag scrolls the Mac. On from the start; turned off, it stays off.
    @AppStorage("screen.dragToScroll") private var scrollMode = true
    @State private var zoomed = false
    /// The hub rejected a live drag (it's older than double-tap and drag): drags go as one, from `oneShotDragStart`.
    @State private var oneShotDrags = false
    @State private var oneShotDragStart: ScreenInputParams?
    @State private var clicks = 0
    @State private var askToTurnOn = false
    @State private var afterTurningOn: (() -> Void)?
    @State private var turningOn = false
    @State private var sound = MacAudioClient()
    @State private var showingSound = false
    @State private var showingGestures = false
    /// The stage has the navigation bar hidden (on its side, with the picture up).
    @State private var barsHidden = false
    /// Play Mac Sound on iPhone: on unless the person turned it off for this Mac.
    @AppStorage private var playSound: Bool
    /// The Mac's own mute and volume, as last read or set from here.
    @State private var macLevels: MacLevels?
    /// The Space whose picture froze when the stream stopped: no other page shows that frame as its own.
    @State private var frozenOn: UInt64?
    @State private var soundNotice = SoundNoticeRule()
    /// Set in the sound sheet; the sync rule follows it (`MediaSync`).
    @AppStorage("screen.lipSync") private var lipSync = false
    /// Set in More; the picture's timing follows it (`VideoFeed.smooth`).
    @AppStorage("screen.smooth") private var smooth = false
    @AppStorage("screen.hintShown") private var hintShown = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(mac: MacConnection, switchTo: @escaping (String) -> Void, showMore: @escaping () -> Void) {
        self.mac = mac
        self.switchTo = switchTo
        self.showMore = showMore
        _playSound = AppStorage(wrappedValue: true, SoundPreference.key(mac.id))
    }

    private var sharing: Bool { mac.screenSharing }
    private var online: Bool { mac.isOnline }

    /// On its side: the picture fills the height and the controls stand beside it.
    private var landscape: Bool { verticalSizeClass == .compact }

    private var display: DisplayInfo? { displays.first { $0.id == displayId } ?? displays.first }

    private var pages: [SpaceInfo] {
        guard let display else { return [] }
        return display.spaces.isEmpty ? [SpaceInfo(id: 0, index: 0, isFullscreen: false, isCurrent: true, title: display.name)] : display.spaces
    }

    var body: some View {
        let _ = RenderCount.tick("tab")
        keysAndSound
            .alert("Turn on the live screen?", isPresented: $askToTurnOn) {
                Button("Turn On") { Task { await turnOn() } }
                Button("Cancel", role: .cancel) { afterTurningOn = nil }
            } message: {
                Text("Blackhole records the Mac's screen while you watch it here, and stops when you leave or turn it off.")
            }
            .sheet(isPresented: $showingSound) {
                MacControlsSheet(displayId: display?.id, playSound: $playSound, sound: sound, sharing: sharing,
                                 onLevels: { macLevels = $0 })
                    .environment(mac)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .sheet(isPresented: $showingRecorder) { ShortcutRecorder() }
            .sheet(isPresented: $showingGestures) {
                GesturesHelp()
                    .presentationDetents([.medium, .large])
            }
            // In the background the picture pauses; the Mac's sound, if it's on, plays on.
            .task(id: online && sharing && scenePhase != .background) {
                if online && sharing && scenePhase != .background {
                    await loadDisplays()
                    await startStream()
                } else {
                    screen.stop()
                }
            }
            .onChange(of: lipSync, initial: true) { _, on in MediaSync.shared.lipSync = on }
            .onChange(of: smooth, initial: true) { _, on in VideoFeed.smooth = on }
            .onChange(of: screen.quality) { Task { try? await screen.switchDisplay(display?.id) } }
            // The hub it reconnects to may be newer: live drags again.
            .onChange(of: online) { oneShotDrags = false }
            .task(id: online && sharing && playSound && !mac.isDemo) {
                if online && sharing && playSound && !mac.isDemo, let host = mac.host {
                    sound.start(settings: mac.settings, host: host)
                } else {
                    sound.stop()
                }
            }
            // While its sound plays here, this Mac's connection stays up in the background.
            .onChange(of: sound.playing, initial: true) { _, playing in
                fleet.keepAliveID = playing ? mac.id : (fleet.keepAliveID == mac.id ? nil : fleet.keepAliveID)
            }
            // Whoever switched the Mac's Space (someone at the Mac, or another phone), the page follows.
            .onChange(of: screen.spacesUpdate) { _, update in
                if let update { apply(update.displays) }
            }
            // The live Space's still, every two seconds, for its page once it isn't live (full-screen apps' too).
            .task(id: follower.current) {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    snapshotLiveSpace()
                }
            }
            // A turn starts the picture over at its whole size, in its new shape.
            .onChange(of: landscape) { zoomed = false }
            // The rest of the app stands upright: leaving the screen, or the app, turns it back.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    keyboard.releaseAll()
                    OrientationLock.shared.standUpright()
                }
            }
            .onAppear {
                guard !hintShown else { return }
                hintShown = true
                fleet.toast = ToastEvent(message: "Tap to click, hold to right-click. More ▸ How to Control has the rest.",
                                         level: "info")
            }
            .onDisappear {
                keyboard.releaseAll()
                mac.liveField.leave()
                screen.stop()
                sound.stop()
                keysUp = false
                if fleet.keepAliveID == mac.id { fleet.keepAliveID = nil }
                OrientationLock.shared.standUpright()
            }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.5), trigger: clicks)
            #if DEBUG
            .task {
                guard mac.isDemo, let asked = UserDefaults.standard.string(forKey: "demoPicture") else { return }
                screen.showDemo(asked == "stalled" ? .stalled : .paused(asked))
            }
            #endif
            .animation(.snappy, value: keysUp)
    }

    /// The screen in its bars.
    private var chrome: some View {
        TextBoxDock(draft: mac.textBox, live: mac.liveField, showingDraft: $showingTextBox, typing: $typingInBox,
                    landscape: landscape, keysUp: keysUp, perform: perform, macClipboard: {
                        let clip: ClipboardText = try await mac.request(Method.macClipboardGet, Empty())
                        return clip.text
                    }) { content }
            .navigationTitle(mac.name)
            .navigationSubtitle(spaceTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu { switcher }
            // Out of the hidden bar while the controls stand beside the picture (`StageHidesBarsKey`).
            .toolbar {
                if !barsHidden && online { controls.toolbar }
            }
            .screenBottomBar(landscape: landscape, keysUp: keysUp)
            .onPreferenceChange(StageHidesBarsKey.self) { hidden in barsHidden = hidden }
            .background(Color.black.ignoresSafeArea())
    }

    /// The keys and the sound notice over it, and keys let go whenever they must be.
    private var keysAndSound: some View {
        chrome
            .overlay(alignment: .top) {
                if soundNotice.showing {
                    SoundNoticePill(levels: $macLevels) { soundNotice.dismiss() }
                        .environment(mac)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: soundNotice.showing)
            .background {
                // Away while the recorder has the keyboard.
                KeyCatcher(keyboard: keyboard, active: Binding(get: { keysUp && !showingRecorder },
                                                                set: { if !$0 && !showingRecorder { keysUp = false } }),
                           showingMacKeys: $showingMacKeys, record: { showingRecorder = true }, textBox: openTextBox)
                HardwareKeys(keyboard: keyboard, active: online && !keysUp && !typingInBox)
            }
            .onChange(of: display?.id, initial: true) { _, id in keyboard.displayId = id ?? 0 }
            // The Mac tells of the text fields this phone taps, while its screen is on show.
            .onChange(of: sharing ? mac.onlineConnection : nil, initial: true) { _, connection in
                if connection != nil { mac.liveField.follow() } else if online { mac.liveField.leave() }
            }
            .onAppear {
                mac.liveField.mayOpen = {
                    !keysUp && !showingRecorder && !showingSound && !showingGestures && !askToTurnOn
                        && (!showingTextBox || mac.textBox.isIdle)
                }
                keyQueue.deliver = { input in await send(input) }
                keyboard.send = { [keyQueue] input in keyQueue.push(input) }
            }
            // Keys never stay down on the Mac: put away, the screen left or the app in the background lets them all go.
            .onChange(of: keysUp) { _, up in
                if up {
                    showingTextBox = false
                    mac.liveField.close()
                } else {
                    keyboard.releaseAll()
                    showingMacKeys = false
                }
            }
            // Keyed to the connection, not to online: a drop and a reconnect within one update still let the keys go
            // here, as the Mac has, and put the locked ones down again.
            .onChange(of: mac.onlineConnection) { _, connection in
                keyQueue.drop()
                keyboard.forget()
                if connection != nil { keyboard.reconnected() }
            }
            .onChange(of: sound.soundStarts) { Task { await soundStarted() } }
            .onChange(of: macLevels?.muted) { was, muted in
                soundNotice.macMuteChanged(muted: muted == true, wasMuted: was, soundHeard: sound.playing || mac.isDemo)
            }
            .task(id: mac.isDemo && playSound && sharing) {
                // The made-up Mac's sound "starts" a moment after its screen opens, for the notice.
                guard mac.isDemo, playSound, sharing else { return }
                try? await Task.sleep(for: .seconds(1.5))
                await soundStarted()
            }
    }

    /// The other online Macs, to hop to without going back.
    @ViewBuilder private var switcher: some View {
        let others = fleet.online.filter { $0.id != mac.id }
        if others.isEmpty {
            Text("No other Mac is online")
        }
        ForEach(others) { other in
            Button(other.name, systemImage: OrbitGlyph.symbol(for: other.record)) { switchTo(other.id) }
        }
        Divider()
        Button("All Macs", systemImage: "square.grid.2x2") { dismiss() }
    }

    @ViewBuilder private var content: some View {
        if !online {
            MacUnreachableView(mac: mac)
        } else if !sharing {
            ContentUnavailableView {
                Label("Live Screen Is Off", systemImage: "video.slash")
            } description: {
                Text("Blackhole isn't recording this Mac's screen. Turn it on to see it and tap on it from here.")
            } actions: {
                Button {
                    Task { await turnOn() }
                } label: {
                    if turningOn { ProgressView() } else { Text("Turn On Live Screen") }
                }
                .buttonStyle(.glassProminent)
                .disabled(turningOn)
            }
        } else if let error = screen.error, !screen.hasPicture, !mac.isDemo {
            ContentUnavailableView {
                Label("Screen Unavailable", systemImage: "display.trianglebadge.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Ask the Mac for Permission") {
                    Task { await mac.perform { try await mac.send(Method.macPermission, PermissionParams(kind: "screen")) } }
                }
                Button("Try Again") { Task { await startStream() } }
                    .buttonStyle(.glassProminent)
            }
        } else if let display {
            ScreenStage(landscape: landscape, aspectRatio: display.aspectRatio, zoomed: zoomed, controls: controls,
                        stats: statsBadge, spaces: spacesBar) {
                pager(display)
                    .overlay {
                        if let notice = screen.picture.notice {
                            PictureNotice(text: notice, startAgain: screen.picture.waitsForPerson ? {
                                Task { await startAgain() }
                            } : nil)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: screen.picture)
            }
            .onChange(of: screen.picture) { old, new in
                if new == .live {
                    frozenOn = nil
                } else if old == .live {
                    frozenOn = follower.current
                }
            }
        } else {
            ProgressView("Looking at \(mac.name)…")
        }
    }

    /// The live numbers are read by the badge alone (`StreamStatsView.live`): read here, every change rebuilt the whole
    /// screen, the More menu with it, and an open menu then lost the tap under the finger.
    private var statsBadge: StreamStatsView? {
        guard screen.streaming || screen.picture != .live || mac.isDemo else { return nil }
        return StreamStatsView(stats: StreamStats(), live: { [screen, mac] in
            // Grey, with a dash: no frame rate for a picture that isn't moving.
            if screen.picture != .live { return (StreamStats(), nil) }
            if mac.isDemo { return (DemoScreen.stats, DemoScreen.roundTripMs ?? mac.roundTripMs.map(Double.init)) }
            return (screen.stats, screen.stats.roundTripMs ?? mac.roundTripMs.map(Double.init))
        })
    }

    private var spacesBar: SpacesBar {
        SpacesBar(spaces: pages, current: follower.page, switching: follower.switching != nil,
                  onStep: step, onMissionControl: missionControl)
    }

    private func pager(_ display: DisplayInfo) -> some View {
        SpacesPager(follower: follower, onSettle: { page in act(follower.settled(on: page)) }) { space in
            // A frozen picture is only ever the Space it froze on.
            let live = (display.spaces.isEmpty || follower.isLive(space.id))
                && (screen.picture == .live || frozenOn == nil || frozenOn == space.id)
            let invites = !display.spaces.isEmpty && follower.invitesSwitch(space.id)
            let still = snapshots[space.id] ?? (mac.isDemo ? DemoScreen.image : nil)
            SpacePage(space: space, live: live, invitesSwitch: invites, snapshot: still,
                      feed: screen.feeds[display.id]) {
                RemoteScreenView(image: live ? (mac.isDemo ? DemoScreen.image : screen.frames[display.id]) : still,
                                 live: live, displayId: display.id, scrollMode: scrollMode,
                                 zoomed: $zoomed,
                                 video: live ? screen.feeds[display.id] : nil,
                                 displayWidth: display.width,
                                 onViewport: live ? { visible in screen.setViewport(visible, display: display.id) } : nil,
                                 dimmed: invites) { input in
                    if input.action == .click { clicks += 1 }
                    Task {
                        await send(input)
                        // A modifier tapped for the next key goes with this click or drag, then comes up.
                        if Self.pointerActions.contains(input.action) { keyboard.pointerUsed() }
                    }
                }
                // A fresh view when the phone turns, so the zoom starts over in the new shape. (Not when the page comes
                // live or goes: rebuilt while the pager scrolled, the old picture stayed drawn over the new page. The
                // picture starts whole again by itself then.)
                .id(landscape)
            }
        }
    }

    /// The Space shown, under the Mac's name: a full-screen app's title, or "Desktop 2" when there are several.
    private var spaceTitle: String {
        guard let display else { return "" }
        let space = pages.first { $0.id == follower.page } ?? pages.first { $0.isCurrent }
        if let space, space.isFullscreen, let title = space.title { return title }
        if let space, pages.count > 1 { return "Desktop \(space.index + 1)" }
        return displays.count > 1 ? display.name : ""
    }

    /// The screen's controls, for the bars in portrait and the column beside the picture in landscape.
    private var controls: ScreenControls {
        ScreenControls(landscape: landscape, canRotate: OrientationLock.shared.canRotate, sharing: sharing,
                       locked: mac.locked, soundPlaying: sound.playing || (mac.isDemo && playSound),
                       macMuted: macLevels?.muted == true, keysUp: keysUp, scrollMode: $scrollMode,
                       displays: displays,
                       displayId: Binding(get: { displayId ?? displays.first?.id ?? 0 }, set: { id in
                           displayId = id
                           Task { await startStream() }
                       }),
                       // A binding SwiftUI can tell is the same from one build to the next (a new Binding(get:set:)
                       // each time made the open menu update under the finger); the stream follows in onChange.
                       quality: $screen.quality,
                       smooth: $smooth,
                       spaces: spacesBar,
                       stats: statsBadge,
                       rotate: rotate,
                       toggleSharing: toggleSharing,
                       setLocked: { on in Task { await mac.setLocked(on) } },
                       toggleKeys: { whenSharing { keysUp.toggle() } },
                       showSound: { showingSound = true },
                       showMac: showMore,
                       showGestures: { showingGestures = true },
                       showTextBox: openTextBox,
                       missionControl: { whenSharing { missionControl() } },
                       refreshSpaces: { whenSharing { Task { await loadDisplays() } } })
    }

    // MARK: Actions

    /// On its side, or upright again.
    private func rotate() {
        if landscape {
            OrientationLock.shared.standUpright()
        } else {
            OrientationLock.shared.allowLandscape()
        }
    }

    /// The keys are put away and everything held is let go first: what's typed in the box stays on the phone.
    private func openTextBox() {
        whenSharing {
            keyboard.releaseAll()
            keysUp = false
            mac.liveField.close()
            showingTextBox = true
            // From now on, so no hardware keyboard's catcher takes it back in between.
            typingInBox = true
            mac.textBox.askForKeyboard()
        }
    }

    /// One step of the text box's send.
    private func perform(_ step: TextBox.Step) async throws {
        // Every key this phone holds comes up first: a latched ⌘ or ⇧ would make the paste another shortcut.
        keyboard.releaseAll()
        await keyQueue.sent()
        let displayId = keyboard.displayId
        switch step {
        case .clipboard(let text):
            try await mac.send(Method.macClipboardSet, ClipboardText(text: text))
        case .paste:
            try await mac.send(Method.screenInput,
                               ScreenInputParams(displayId: displayId, action: .key, key: "v", modifiers: ["cmd"]))
        case .pressReturn:
            try await mac.send(Method.screenInput, ScreenInputParams(displayId: displayId, action: .key, key: "return"))
        case .type(let text):
            try await mac.send(Method.screenInput, ScreenInputParams(displayId: displayId, action: .type, text: text))
        }
    }

    private func toggleSharing() {
        if sharing {
            Task {
                screen.stop()
                // Still on at the Mac: the picture comes back.
                if !(await mac.setScreenSharing(false)) { await startStream() }
            }
        } else {
            Task { await turnOn() }
        }
    }

    /// Runs an action that needs the live screen; while it's off, asks to turn it on first, then carries on.
    private func whenSharing(_ action: @escaping () -> Void) {
        if sharing {
            action()
        } else {
            afterTurningOn = action
            askToTurnOn = true
        }
    }

    private func turnOn() async {
        turningOn = true
        defer { turningOn = false }
        guard await mac.setScreenSharing(true) else { return }
        let next = afterTurningOn
        afterTurningOn = nil
        next?()
    }

    private func loadDisplays() async {
        guard let list: [DisplayInfo] = try? await mac.request(Method.screenDisplays, Empty()) else { return }
        apply(list)
    }

    /// The Mac's displays and Spaces as they are now: the page follows its current Space (unless a switch the phone
    /// asked for is on its way).
    private func apply(_ list: [DisplayInfo]) {
        displays = list
        if displayId == nil || !list.contains(where: { $0.id == displayId }) { displayId = list.first?.id }
        // The Mac switched by itself: the still taken in the second before may be mid-slide, so the one before stands.
        if follower.switching == nil, let left = follower.current, !pages.contains(where: { $0.id == left && $0.isCurrent }),
           let older = olderSnapshots[left], ContinuousClock.now - older.taken < .seconds(1) {
            snapshots[left] = older.image
        }
        act(follower.received(pages))
    }

    /// Does what the follower says: the pager follows `follower.page` by itself; a switch goes to the Mac.
    private func act(_ action: SpaceFollower.Action) {
        guard case let .switchMac(index, _) = action, let display else { return }
        // The Space being left keeps a still of how it looked; zoomed in, the hub goes back to the whole display once,
        // now, and the new Space's page starts whole.
        snapshotLiveSpace()
        if zoomed {
            screen.setViewport(nil, display: display.id, immediately: true)
            zoomed = false
        }
        Task {
            do {
                let list: [DisplayInfo] = try await mac.request(Method.screenSpace,
                                                                ScreenSpaceParams(displayId: display.id, targetIndex: index),
                                                                timeout: .seconds(20))
                displays = list
                act(follower.switched(pages))
            } catch {
                fleet.toast = ToastEvent(message: HubClient.describe(error), level: "error")
                act(follower.switched(nil))
                await loadDisplays()
            }
        }
    }

    /// A still of the live Space, for its page once it isn't live. Not while a switch is on its way: the picture may
    /// already be the next Space's.
    private func snapshotLiveSpace() {
        guard let display, follower.switching == nil, screen.picture == .live, let current = follower.current,
              let still = screen.snapshot(display: display.id) else { return }
        if let previous = snapshots[current] { olderSnapshots[current] = (previous, .now) }
        snapshots[current] = still
    }

    private func startStream() async {
        guard !mac.isDemo, let host = mac.host else { return }
        if screen.streaming {
            try? await screen.switchDisplay(display?.id)
        } else {
            await screen.start(settings: mac.settings, host: host, display: display?.id)
        }
    }

    /// The person's Start Again on a capture stopped at the Mac: the only request that undoes that stop, picture and
    /// sound. The sound asked again only now, as its own connection gave up when it was refused.
    private func startAgain() async {
        guard !mac.isDemo, let host = mac.host else { return }
        await screen.start(settings: mac.settings, host: host, display: display?.id, resume: true)
        if screen.streaming, online, sharing, playSound, !sound.playing { sound.start(settings: mac.settings, host: host) }
    }

    private func send(_ input: ScreenInputParams) async {
        // Aimed at a picture that just stopped moving, before the notice could say so: dropped, and the notice shows.
        if Self.aimedActions.contains(input.action), screen.picture == .live, screen.checkPicture() != .live { return }
        if input.action == .click { await mac.liveField.willClick() }
        let liveDrag = [.dragStart, .dragMove, .dragEnd].contains(input.action)
        if liveDrag, oneShotDrags {
            await sendAsOneDrag(input)
            return
        }
        do {
            try await mac.send(Method.screenInput, input)
        } catch let error as WireError where Self.keyActions.contains(input.action) && error.code == WireError.badRequest("").code {
            // A hub from before the full keyboard: one message, not one per key.
            guard !keysUnsupported else { return }
            keysUnsupported = true
            fleet.toast = ToastEvent(message: "Update Blackhole on \(mac.name) for the full keyboard. Typing still works.",
                                     level: "error")
        } catch let error as WireError where liveDrag && error.code == WireError.badRequest("").code {
            // A hub from before live drags: from now on a drag goes as one, when it ends.
            oneShotDrags = true
            await sendAsOneDrag(input)
        } catch {
            // One message for a drag, not one for each move.
            guard input.action != .dragMove, input.action != .dragEnd else { return }
            fleet.toast = ToastEvent(message: HubClient.describe(error), level: "error")
        }
    }

    private static let keyActions: Set<ScreenInputParams.Action> = [.keyDown, .keyUp, .systemKey]
    private static let aimedActions: Set<ScreenInputParams.Action> = [.click, .doubleClick, .rightClick, .drag, .scroll]
    private static let pointerActions: Set<ScreenInputParams.Action> = [.click, .doubleClick, .rightClick, .drag,
                                                                         .dragEnd, .scroll]

    /// The Mac's sound started being heard here: the pill, unless the Mac's speakers are muted (read afresh).
    private func soundStarted() async {
        if let levels: MacLevels = try? await mac.request(Method.macLevels, MacLevelsParams(displayId: nil)) {
            macLevels = levels
        }
        soundNotice.soundStarted(macMuted: macLevels?.muted)
    }

    /// A live drag for a hub that knows only the one-shot drag: its start kept, and one drag from there at its end.
    private func sendAsOneDrag(_ input: ScreenInputParams) async {
        switch input.action {
        case .dragStart:
            oneShotDragStart = input
        case .dragEnd:
            guard let start = oneShotDragStart else { return }
            oneShotDragStart = nil
            await send(ScreenInputParams(displayId: input.displayId, action: .drag, x: start.x, y: start.y,
                                         toX: input.x, toY: input.y))
        default:
            break
        }
    }

    /// The Spaces bar: the page goes at once, zoomed in or in Drag to Scroll too, and the Mac follows.
    private func step(_ direction: Int) {
        guard let display else { return }
        if display.spaces.isEmpty {
            // A Mac whose Spaces can't be listed: the keys, and its word for where it is.
            Task {
                let list: [DisplayInfo]? = try? await mac.request(Method.screenSpace, ScreenSpaceParams(displayId: display.id, step: direction))
                if let list { apply(list) }
            }
            return
        }
        act(follower.step(direction))
    }

    private func missionControl() {
        guard let display else { return }
        Task { await mac.perform { try await mac.send(Method.screenSpace, ScreenSpaceParams(displayId: display.id, missionControl: true)) } }
    }
}

/// Over a picture that isn't the Mac's as it is now: dimmed, with what's going on. Taps go through to the picture, but
/// for the Start Again button when only the person can bring it back.
struct PictureNotice: View {
    var text: String
    var startAgain: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .allowsHitTesting(false)
            VStack(spacing: 12) {
                Label(text, systemImage: "pause.circle")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .allowsHitTesting(false)
                if let startAgain {
                    Button("Start Again", systemImage: "play.fill", action: startAgain)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.glass)
                }
            }
            .environment(\.colorScheme, .dark)
        }
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pictureNotice")
    }
}

/// The Spaces strip: previous and next, and a dot per Space with the current one filled. In the bottom bar upright
/// (where the bar is the glass) previous and next alone, the Space named under the Mac's name; down the margin on its
/// side, each part on its own glass, where Mission Control is in More.
struct SpacesBar: View {
    var spaces: [SpaceInfo]
    var current: UInt64?
    var switching: Bool
    var axis: Axis = .horizontal
    var onStep: (Int) -> Void
    var onMissionControl: () -> Void
    /// Inside the bottom bar: no glass of its own, and Mission Control alone when there's one Space.
    var bar = false

    /// The same strip, for the bottom bar.
    func inToolbar() -> SpacesBar {
        var copy = self
        copy.bar = true
        return copy
    }

    var body: some View {
        if bar {
            if spaces.count > 1 {
                // No dots here: a strip whose width follows the room offered (the dots where they fit) came back from
                // a hidden bar wider than the slot the bar kept for it, Next Space drawn over Sound and taking no tap.
                HStack(spacing: 0) {
                    stepButton(-1)
                    stepButton(1)
                }
                // The bar pads a custom item 5 points a side. With that, two 44-point arrows left Sound no room on a
                // 402-point iPhone, and the system moved it into an overflow menu.
                .padding(.horizontal, -5)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Spaces")
                .accessibilityValue(position)
            } else {
                Button("Mission Control", systemImage: "rectangle.3.group", action: onMissionControl)
            }
        } else {
            glassStrip
        }
    }

    private func stepButton(_ direction: Int) -> some View {
        Button(direction < 0 ? "Previous Space" : "Next Space", systemImage: direction < 0 ? "chevron.left" : "chevron.right") {
            onStep(direction)
        }
        .labelStyle(.iconOnly)
        .accessibilityValue(position)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.rect)
    }

    /// The frame is the button's label, not around the button: around it, the target stayed the size of the glyph.
    private func glassArrow(_ name: String, _ symbol: String) -> some View {
        Label(name, systemImage: symbol)
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
    }

    private var glassStrip: some View {
        let stack = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 8))
        return GlassEffectContainer(spacing: 10) {
            stack {
                Button { onStep(-1) } label: { glassArrow("Previous Space", "chevron.left") }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityShowsLargeContentViewer()
                dots
                    .padding(axis == .horizontal ? .horizontal : .vertical, axis == .horizontal ? 14 : 12)
                    .frame(width: axis == .vertical ? 44 : nil, height: axis == .horizontal ? 44 : nil)
                    .glassEffect(.regular, in: .capsule)
                Button { onStep(1) } label: { glassArrow("Next Space", "chevron.right") }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityShowsLargeContentViewer()
            }
        }
        // The glyphs grow with the text up to what a 44-point circle holds; beyond that the large content viewer
        // shows them, as in the system's bars.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var dots: some View {
        let stack = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 7)) : AnyLayout(VStackLayout(spacing: 7))
        return stack {
            ForEach(spaces) { space in
                Group {
                    if space.isFullscreen {
                        RoundedRectangle(cornerRadius: 2).frame(width: 12, height: 8)
                    } else {
                        Circle().frame(width: 8, height: 8)
                    }
                }
                .foregroundStyle(space.id == current ? Color.primary : Color.secondary.opacity(0.4))
            }
            if switching { ProgressView().controlSize(.mini) }
        }
        .accessibilityElement()
        .accessibilityLabel(position)
    }

    private var position: String { "Space \((spaces.firstIndex { $0.id == current } ?? 0) + 1) of \(spaces.count)" }
}

/// The gestures, in one place: what each does on the Mac.
struct GesturesHelp: View {
    @Environment(\.dismiss) private var dismiss

    private let rows: [(String, String, String)] = [
        ("hand.tap", "Tap", "Click. Two quick taps double-click."),
        ("hand.point.up.left", "Touch and hold, or tap with two fingers", "Right-click."),
        ("hand.draw", "Double-tap and drag", "Drag with the Mac's mouse: a window, a file, a selection."),
        ("arrow.up.and.down", "Drag", "Scroll, the page following your finger. Turn off Drag to Scroll in More to swipe between Spaces instead."),
        ("arrow.up.left.and.arrow.down.right", "Pinch", "Zoom in on something small. Two fingers move the zoomed picture."),
        ("arrow.left.and.right", "Swipe sideways", "The next or previous Space, with Drag to Scroll off. The Spaces bar always moves between them."),
        ("keyboard", "Keys", "Type on the Mac with the iPhone's keyboard. Esc, tab, ⌃ ⌥ ⌘ ⇧ fn and the arrows ride on it; Mac Keys has the function keys, the keypad, the media keys and shortcuts."),
        ("square.and.pencil", "Text Box", "Write or paste a longer text, edit it, then Insert it where the Mac's cursor is. In More, and beside the keys. Tap a text field on the Mac and it opens with that text, to edit live."),
    ]

    var body: some View {
        NavigationStack {
            List(rows, id: \.1) { symbol, gesture, effect in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(gesture).font(.headline)
                        Text(effect).font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: symbol)
                }
                .padding(.vertical, 4)
            }
            .navigationTitle("How to Control")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}
