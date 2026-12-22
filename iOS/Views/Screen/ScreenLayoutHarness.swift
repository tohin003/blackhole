#if DEBUG
import CoreVideo
import SwiftUI

/// For screenshots and UI tests (`-screenLayoutTest YES`, debug builds only): a Mac screen's own layout (the stage,
/// the controls in the bars or beside the picture, the stream's numbers and the Spaces) around a made-up Mac screen,
/// pushed in a navigation stack as the app does, upright and on its side. Nothing connects; the sheets talk to a
/// made-up Mac (`DemoHub`). `-screenLayoutAspect 1.78` draws a wider display (the landscape overlay),
/// `-screenLayoutStart landscape` lays it on its side at once, `-screenLayoutSheet keyboard|sound` brings up the keys or
/// the sound sheet (the text box opens from More and the key strip, and what it sends is written down as an input),
/// `-screenLayoutField "some text"` puts a text field with it in the made-up Mac's window: a tap on the picture opens it in the
/// box, and buttons change it from the Mac's side (`-screenLayoutFieldOneLine YES`: one for a single line),
/// `-screenLayoutDraftKB 60` starts with a long draft and a button that times typing in it, `-screenLayoutSwitchesOn YES` turns on Drag to Scroll and the lock,
/// `-screenLayoutNoLock YES` is a hub with no lock, `-screenLayoutTitle` names the Space under the Mac's name, `-screenLayoutVideo YES` shows the
/// picture through the video path (`VideoFeed`, `VideoSurfaceView`) with the Mac's pointer drawn here,
/// `-screenLayoutFrameLimit 30` shows the readout as when the hub holds the frame rate down, and `-harnessReadout YES`
/// shows what the picture sends, for the UI tests (`-harnessReadoutFaint YES`: out of sight, for pictures). With the live screen off, Keys asks to turn it on, as the screen
/// does.
struct ScreenLayoutHarness: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var mac = MacConnection(record: MacRecord(id: "harness", name: "Studio", hosts: ["127.0.0.1"],
                                                             port: WireProtocol.defaultPort, tokenAccount: "harness"),
                                           demo: (.online(host: "127.0.0.1"), nil))
    @State private var sound = MacAudioClient()
    /// The screen is pushed over a stand-in for the Macs list, as in the app.
    @State private var path: [Int] = [1]
    @State private var scrollMode = false
    @State private var zoomed = false
    @State private var zoomChanges = 0
    /// The pager and the made-up Mac's Spaces: the one it's on, and the switches asked of it.
    @State private var follower = SpaceFollower()
    @State private var macSpace = 0
    @State private var switchRequests = 0
    /// The window's safe area, for the tests that keep every control inside it.
    @State private var safeArea = EdgeInsets()
    @State private var quality = ScreenClient.Quality.balanced
    /// The Screen tab's own setting, so the options menu shows it as it is.
    @AppStorage("screen.smooth") private var smooth = false
    @State private var displayId: UInt32 = 1
    @State private var sharing = true
    @State private var privacy: Bool? = false
    @State private var playSound = false
    @State private var keysUp = false
    @State private var keyboard = MacKeyboard()
    @State private var showingMacKeys = false
    @State private var showingControls = false
    @State private var showingGestures = false
    @State private var showingTextBox = false
    @State private var typingInBox = false
    @State private var fieldMac: MadeUpFieldMac?
    /// How many of the Mac's own changes were asked for.
    @State private var fieldChanges = 0
    @State private var typingTimes = "not timed"
    private let fieldText = UserDefaults.standard.string(forKey: "screenLayoutField")
    @State private var askToTurnOn = false
    @State private var barsHidden = false
    @State private var inputs: [String] = []
    @State private var lastPoint = "none"
    /// Live-drag messages so far (starts, moves, ends, and moves to where the pointer already was: the phone's "still
    /// down" while a finger rests), and where the last drag started.
    @State private var drags = (starts: 0, moves: 0, ends: 0, still: 0)
    @State private var dragFrom = "none"
    /// The current Space's picture as decoded video, with the pointer (`-screenLayoutVideo YES`); nil: as an image.
    @State private var feed: VideoFeed?

    private let aspect: CGFloat
    private let image: UIImage
    private let readout = UserDefaults.standard.bool(forKey: "harnessReadout")
    private let faint = UserDefaults.standard.bool(forKey: "harnessReadoutFaint")
    /// `-screenLayoutLive YES`: the picture, the pointer and the numbers change 60 times a second, as a busy screen's do.
    private let liveMode = UserDefaults.standard.bool(forKey: "screenLayoutLive")
    /// `-screenLayoutAsBeforeA1 YES`: as the Screen tab was before fix 5's A1, the body reads the live numbers (so it
    /// rebuilds with each) and the controls get new bindings each build. Only to measure what the fix changed.
    private let asBeforeA1 = UserDefaults.standard.bool(forKey: "screenLayoutAsBeforeA1")
    @State private var live = HarnessLive()
    /// The made-up Mac's Spaces, "d" a desktop and "f" a full-screen app (`-screenLayoutSpaces dff`: theirs; by default
    /// two desktops and a full-screen Terminal), and how long it takes to switch (`-screenLayoutSwitchMs 600`).
    private let spaceKinds: [Bool] = {
        let asked = UserDefaults.standard.string(forKey: "screenLayoutSpaces") ?? "ddf"
        return asked.compactMap { $0 == "f" ? true : $0 == "d" ? false : nil }
    }()
    private let switchDelay = Duration.milliseconds(max(0, UserDefaults.standard.integer(forKey: "screenLayoutSwitchMs") > 0
        ? UserDefaults.standard.integer(forKey: "screenLayoutSwitchMs") : 600))
    private let stats = StreamStats(framesPerSecond: UserDefaults.standard.double(forKey: "screenLayoutFPS") > 0
                                        ? UserDefaults.standard.double(forKey: "screenLayoutFPS") : 12,
                                    megabitsPerSecond: 3.4, codec: "HEVC 4:4:4", path: "Direct",
                                            delayMs: 45,
                                            frameRateLimit: UserDefaults.standard.integer(forKey: "screenLayoutFrameLimit") > 0
                                                ? UserDefaults.standard.integer(forKey: "screenLayoutFrameLimit") : nil)

    init() {
        let asked = UserDefaults.standard.double(forKey: "screenLayoutAspect")
        aspect = asked > 0 ? asked : 16.0 / 10
        image = DemoScreen.makeImage(aspect: aspect)
        if UserDefaults.standard.bool(forKey: "screenLayoutVideo") { _feed = State(initialValue: Self.makeFeed(showing: image)) }
    }

    private var landscape: Bool { verticalSizeClass == .compact }

    private var display: DisplayInfo {
        DisplayInfo(id: 1, name: "Studio Display", width: 1600, height: 1600 / aspect, isMain: true, spaces: spaces)
    }

    /// The made-up Mac's Spaces, with the one it's on current.
    private var spaces: [SpaceInfo] { spaces(current: macSpace) }

    private func spaces(current: Int) -> [SpaceInfo] {
        let apps = ["Mail", "Terminal", "Xcode", "Safari", "Notes"]
        var fullScreen = 0
        return spaceKinds.enumerated().map { index, isFullscreen in
            defer { if isFullscreen { fullScreen += 1 } }
            return SpaceInfo(id: UInt64(index + 1), index: index, isFullscreen: isFullscreen, isCurrent: index == current,
                             title: isFullscreen ? apps[(spaceKinds.count == 3 && spaceKinds == [false, false, true] ? 1 : fullScreen) % apps.count] : nil)
        }
    }

    /// As the Screen tab does what its follower says, with the made-up Mac taking `switchDelay` to get there.
    private func act(_ action: SpaceFollower.Action) {
        guard case let .switchMac(index, _) = action else { return }
        switchRequests += 1
        // As the tab does: the new Space's page starts whole.
        zoomed = false
        PagerPacing.shared.asked()
        Task {
            try? await Task.sleep(for: switchDelay)
            macSpace = index
            act(follower.switched(spaces))
        }
    }

    /// Someone at the made-up Mac moves to its next Space (round to the first after the last).
    private func macSwitchesByItself() {
        macSpace = (macSpace + 1) % max(spaceKinds.count, 1)
        act(follower.received(spaces))
    }

    var body: some View {
        let _ = RenderCount.tick("tab")
        NavigationStack(path: $path) {
            Button("Open Screen") { path = [1] }
                .navigationTitle("Macs")
                .navigationDestination(for: Int.self) { _ in
                    dock
                    .navigationTitle("Studio")
                    .navigationSubtitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if !barsHidden { controls.toolbar }
                    }
                    .screenBottomBar(landscape: landscape, keysUp: keysUp)
                    .onPreferenceChange(StageHidesBarsKey.self) { hidden in barsHidden = hidden }
                    .background(Color.black.ignoresSafeArea())
                    .background {
                        KeyCatcher(keyboard: keyboard,
                                   active: $keysUp, showingMacKeys: $showingMacKeys, textBox: openTextBox)
                        HardwareKeys(keyboard: keyboard, active: !keysUp && !typingInBox)
                    }
                    .onChange(of: keysUp) { _, up in
                        if up {
                            showingTextBox = false
                            mac.liveField.close()
                        } else {
                            keyboard.releaseAll()
                            showingMacKeys = false
                        }
                    }
                }
        }
        .environment(mac)
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { safeArea = geometry.safeAreaInsets }
                    .onChange(of: geometry.safeAreaInsets) { _, insets in safeArea = insets }
            }
        }
        .alert("Turn on the live screen?", isPresented: $askToTurnOn) {
            Button("Turn On") {
                sharing = true
                keysUp = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Blackhole records the Mac's screen while you watch it here, and stops when you leave or turn it off.")
        }
        .sheet(isPresented: $showingGestures) { GesturesHelp() }
        .sheet(isPresented: $showingControls) {
            MacControlsSheet(displayId: displayId, playSound: $playSound, sound: sound, sharing: sharing)
                .environment(mac)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        // Upright, in the black above the picture; on its side, along the picture's top edge. Clear of every control.
        .overlay(alignment: .top) {
            // Off the very top edge on its side too: iOS 27.3 gives the taps there to the system, not to the buttons.
            if readout {
                VStack(spacing: 2) {
                    readoutStrip
                    if fieldText != nil { fieldStrip }
                    if UserDefaults.standard.integer(forKey: "screenLayoutDraftKB") > 0 { typingStrip }
                }
                .padding(.top, landscape ? 24 : 130)
                // For pictures: out of sight, and still there for the tests (nearly transparent, taps fell through it).
                .foregroundStyle(faint ? AnyShapeStyle(.clear) : AnyShapeStyle(.primary))
                .tint(faint ? .clear : nil)
            }
        }
        .task {
            keyboard.send = { record($0) }
            mac.liveField.mayOpen = {
                !keysUp && !showingControls && !showingGestures && !askToTurnOn && (!showingTextBox || mac.textBox.isIdle)
            }
            if let fieldText {
                let made = MadeUpFieldMac(mac.liveField, text: fieldText.replacingOccurrences(of: "\\n", with: "\n"),
                                          delay: .milliseconds(30))
                made.field.multiline = !UserDefaults.standard.bool(forKey: "screenLayoutFieldOneLine")
                fieldMac = made
            }
            mac.liveField.follow()
            let defaults = UserDefaults.standard
            let kilobytes = defaults.integer(forKey: "screenLayoutDraftKB")
            if kilobytes > 0 {
                let line = String(repeating: "words ", count: 10) + "end\n"
                mac.textBox.text = String(repeating: line, count: kilobytes * 1024 / line.utf8.count)
            }
            _ = follower.received(spaces)
            if defaults.bool(forKey: "screenLayoutResetSmooth") { smooth = false }
            if liveMode { live.start(feed: feed, base: stats) }
            if defaults.bool(forKey: "screenLayoutNoLock") { privacy = nil }
            if defaults.bool(forKey: "screenLayoutSwitchesOn") {
                scrollMode = true
                privacy = true
            }
            try? await Task.sleep(for: .milliseconds(600))
            if defaults.string(forKey: "screenLayoutStart") == "landscape" { OrientationLock.shared.allowLandscape() }
            guard let sheet = defaults.string(forKey: "screenLayoutSheet") else { return }
            // After the turn has finished: a sheet asked for mid-turn may not appear.
            try? await Task.sleep(for: .seconds(3))
            keysUp = sheet == "keyboard"
            showingControls = sheet == "sound"
        }
        // As the Screen tab does.
        .onChange(of: landscape) { zoomed = false }
        .onChange(of: zoomed) { zoomChanges += 1 }
        .onChange(of: path) { _, path in
            if path.isEmpty { OrientationLock.shared.standUpright() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { OrientationLock.shared.standUpright() }
        }
    }

    private var dock: some View {
        TextBoxDock(draft: mac.textBox, live: mac.liveField, showingDraft: $showingTextBox, typing: $typingInBox,
                    landscape: landscape, keysUp: keysUp, perform: perform, macClipboard: { "from the Mac" }) {
            ScreenStage(landscape: landscape, aspectRatio: display.aspectRatio, zoomed: zoomed, controls: controls,
                        stats: statsBadge, spaces: spacesBar) {
                pager
            }
        }
    }

    private var pager: some View {
        SpacesPager(follower: follower, onSettle: { page in act(follower.settled(on: page)) }) { space in
            let live = follower.isLive(space.id)
            let invites = follower.invitesSwitch(space.id)
            SpacePage(space: space, live: live, invitesSwitch: invites, snapshot: image, feed: feed) {
                RemoteScreenView(image: image, live: live, displayId: displayId, scrollMode: scrollMode,
                                 zoomed: $zoomed, video: live ? feed : nil,
                                 displayWidth: display.width, dimmed: invites) { input in
                    record(input)
                }
                .id(landscape)
            }
        }
    }

    private var spacesBar: SpacesBar {
        SpacesBar(spaces: spaces, current: follower.page, switching: follower.switching != nil, onStep: step,
                  onMissionControl: {})
    }

    /// As the screen: the live numbers are read by the badge alone.
    private var statsBadge: StreamStatsView {
        asBeforeA1 && liveMode
            ? StreamStatsView(stats: live.stats, roundTripMs: 18)
            : StreamStatsView(stats: stats, roundTripMs: 18,
                              live: liveMode ? { [live] in (stats: live.stats, roundTripMs: Double(18)) } : nil)
    }

    private var controls: ScreenControls {
        ScreenControls(landscape: landscape, canRotate: OrientationLock.shared.canRotate, sharing: sharing,
                       locked: privacy, soundPlaying: playSound, keysUp: keysUp, scrollMode: $scrollMode,
                       displays: [display],
                       displayId: asBeforeA1 ? Binding(get: { displayId }, set: { displayId = $0 }) : $displayId,
                       quality: asBeforeA1 ? Binding(get: { quality }, set: { quality = $0 }) : $quality, smooth: $smooth,
                       spaces: spacesBar,
                       stats: statsBadge,
                       rotate: {
                           if landscape { OrientationLock.shared.standUpright() } else { OrientationLock.shared.allowLandscape() }
                       },
                       toggleSharing: { sharing.toggle() },
                       setLocked: { on in privacy = on },
                       toggleKeys: {
                           if sharing { keysUp.toggle() } else { askToTurnOn = true }
                       },
                       showSound: { showingControls = true },
                       showMac: nil,
                       showGestures: { showingGestures = true },
                       showTextBox: openTextBox,
                       missionControl: {},
                       refreshSpaces: {})
    }

    private func openTextBox() {
        keyboard.releaseAll()
        keysUp = false
        mac.liveField.close()
        showingTextBox = true
        typingInBox = true
        mac.textBox.askForKeyboard()
    }

    private func perform(_ step: TextBox.Step) {
        switch step {
        case .clipboard: inputs.append("clipboard")
        case .paste: inputs.append("paste")
        case .pressReturn: inputs.append(fieldMac.map { "return after \($0.field.text)" } ?? "return")
        case .type: inputs.append("type")
        }
    }

    /// As the screen: what was typed in the field goes before the click.
    private func click() {
        guard let fieldMac else { return }
        Task {
            await mac.liveField.willClick()
            if !fieldMac.field.isGone { fieldMac.click() }
        }
    }

    /// Times letters typed in the middle of the box's text, each with the layout it causes, and a change of the height.
    private var typingStrip: some View {
        HStack(spacing: 8) {
            Button("Time Typing") {
                guard let view = UIResponder.currentFirstResponder as? UITextView else { return typingTimes = "no text view" }
                view.selectedRange = NSRange(location: view.textStorage.length / 2, length: 0)
                view.scrollRangeToVisible(view.selectedRange)
                Task {
                    var times: [Double] = []
                    for _ in 0..<20 {
                        let start = ContinuousClock.now
                        view.insertText("x")
                        view.window?.layoutIfNeeded()
                        CATransaction.flush()
                        times.append((ContinuousClock.now - start) / .milliseconds(1))
                        try? await Task.sleep(for: .milliseconds(30))
                    }
                    let sorted = times.sorted()
                    typingTimes = String(format: "typing median %.1f worst %.1f ms", sorted[10], sorted[19])
                }
            }
            Text(typingTimes).accessibilityIdentifier("typingTimes")
        }
        .font(.caption2.monospaced())
        .background(.background.opacity(faint ? 0 : 0.8))
    }

    /// The made-up Mac's text field, from its side.
    private var fieldStrip: some View {
        HStack(spacing: 8) {
            Button("Mac Types") {
                fieldChanges += 1
                if let fieldMac { fieldMac.change(to: "M\(fieldChanges) " + fieldMac.field.text) }
            }
            Button("Mac Adds Lines") {
                if let fieldMac { fieldMac.change(to: fieldMac.field.text + "\none\ntwo\nthree") }
            }
            Button("Field Goes") { fieldMac?.goes() }
            Button("Link Drops") { fieldMac?.drop() }
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                Text(fieldMac?.field.text ?? "").accessibilityIdentifier("macField")
            }
            .allowsHitTesting(false)
        }
        .lineLimit(1)
        .fixedSize()
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .dynamicTypeSize(.small)
        .font(.caption2.monospaced())
        .padding(.horizontal, 6)
        .background(.background.opacity(faint ? 0 : 0.8))
    }

    private var title: String {
        if let asked = UserDefaults.standard.string(forKey: "screenLayoutTitle") { return asked }
        let space = spaces.first { $0.id == follower.page } ?? spaces[0]
        return space.title ?? "Desktop \(space.index + 1)"
    }

    private func step(_ direction: Int) {
        act(follower.step(direction))
    }

    private func record(_ input: ScreenInputParams) {
        switch input.action {
        case .click:
            inputs.append("click \(input.clickCount ?? 1)")
            click()
        case .keyDown, .keyUp: inputs.append("\(input.action.rawValue) \(input.keyCode ?? 0)")
        case .scroll: inputs.append((input.dy ?? 0) < 0 ? "scroll down" : (input.dy ?? 0) > 0 ? "scroll up" : "scroll sideways")
        default: inputs.append(input.action.rawValue)
        }
        if let x = input.x, let y = input.y { lastPoint = String(format: "%.3f,%.3f", x, y) }
        switch input.action {
        case .dragStart:
            drags.starts += 1
            dragFrom = lastPoint
        case .dragMove:
            drags.moves += 1
            if lastPoint == dragFrom { drags.still += 1 }
        case .dragEnd:
            drags.ends += 1
        default:
            break
        }
    }

    /// What the picture sent, and a way out of the screen while its bars are hidden (as a pairing link would take you).
    private var readoutStrip: some View {
        HStack(spacing: 8) {
            Button("Leave Screen") { path = [] }
            Button("Mac Switches") { macSwitchesByItself() }
                .accessibilityIdentifier("macSwitch")
            Button("Reset Options") {
                quality = .balanced
                scrollMode = false
                smooth = false
            }
            .accessibilityIdentifier("resetOptions")
            Group {
                Text(inputs.last ?? "none").accessibilityIdentifier("lastInput")
                Text(lastPoint).accessibilityIdentifier("lastPoint")
                Text("\(inputs.count)").accessibilityIdentifier("inputCount")
                Text("drags \(drags.starts) \(drags.moves) \(drags.ends) still \(drags.still) from \(dragFrom)")
                    .accessibilityIdentifier("dragStats")
                Text(zoomed ? "zoomed" : "whole").accessibilityIdentifier("zoom")
                Text("\(zoomChanges)").accessibilityIdentifier("zoomChanges")
                Text("page \(follower.page.map(String.init) ?? "none")").accessibilityIdentifier("page")
                Text("mac space \(macSpace + 1)").accessibilityIdentifier("macSpace")
                Text(String(format: "safe %.0f %.0f %.0f %.0f", safeArea.top, safeArea.leading, safeArea.bottom, safeArea.trailing))
                    .accessibilityIdentifier("safeArea")
                Text("switches \(switchRequests)").accessibilityIdentifier("switchRequests")
                Text(landscape ? "landscape" : "portrait").accessibilityIdentifier("layout")
                Text(smooth ? "smooth on" : "smooth off").accessibilityIdentifier("smooth")
                Text("quality \(quality.rawValue)").accessibilityIdentifier("quality")
                Text(scrollMode ? "scroll on" : "scroll off").accessibilityIdentifier("scroll")
                Text(sharing ? "sharing on" : "sharing off").accessibilityIdentifier("sharing")
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let rates = RenderCount.perSecond()
                    Text("renders tab \(rates["tab"] ?? 0) controls \(rates["controls"] ?? 0) menu \(rates["menu"] ?? 0)")
                        .accessibilityIdentifier("renders")
                    let pacing = PagerPacing.shared.last
                    Text("pager frames \(pacing.frames) hitches \(pacing.hitches) worst \(Int(pacing.worstMs)) ms; \(PagerPacing.shared.release)")
                        .accessibilityIdentifier("pacing")
                    Text(PagerPacing.shared.trace.joined(separator: "; "))
                        .accessibilityIdentifier("pagerTrace")
                    Text(GestureTrace.shared.notes.joined(separator: "; "))
                        .accessibilityIdentifier("gestureTrace")
                    Text("held \(GestureTrace.shared.pickedUpByHolding) moved \(GestureTrace.shared.startedByMoving)")
                        .accessibilityIdentifier("dragStarts")
                }
            }
            .allowsHitTesting(false)
        }
        // One line, whatever the text size, from the leading edge (its buttons on screen): past the trailing edge its
        // labels are still there for the tests, and it never grows over the controls. `minWidth: 0` keeps the frame the
        // screen's width; without it, the frame takes the line's width and centres it, buttons off screen.
        .lineLimit(1)
        .fixedSize()
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .dynamicTypeSize(.small)
        .font(.caption2.monospaced())
        .padding(.horizontal, 6)
        .background(.background.opacity(faint ? 0 : 0.8))
    }

    /// The picture as the video path shows it: the image as a decoded frame (BGRA, IOSurface-backed, as the decoder
    /// gives them), and the Mac's arrow over the window, as the hub sends its position and shape. The arrow is twice the
    /// standard size (as with a larger pointer in the Mac's Accessibility settings), so it's easy to find on a phone.
    private static func makeFeed(showing image: UIImage) -> VideoFeed? {
        guard let picture = image.cgImage else { return nil }
        let width = picture.width, height = picture.height
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &made) == kCVReturnSuccess,
              let pixels = made else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        let feed = VideoFeed(displayID: 1)
        feed.show(VideoDecoder.Picture(pixelBuffer: CVReadOnlyPixelBuffer(unsafeBuffer: pixels), width: width, height: height,
                                       decodeMs: 0))
        let size = CGSize(width: 34, height: 46)
        let arrow = UIGraphicsImageRenderer(size: size).image { _ in
            let corners: [CGPoint] = [CGPoint(x: 2, y: 2), CGPoint(x: 2, y: 38), CGPoint(x: 11, y: 30), CGPoint(x: 17, y: 44),
                                      CGPoint(x: 24, y: 41), CGPoint(x: 18, y: 28), CGPoint(x: 30, y: 28)]
            let path = UIBezierPath()
            path.move(to: corners[0])
            for corner in corners.dropFirst() { path.addLine(to: corner) }
            path.close()
            path.lineJoinStyle = .round
            path.lineWidth = 3
            UIColor.white.setStroke()
            path.stroke()
            UIColor.black.setFill()
            path.fill()
        }
        let shape = PointerShape(id: 1, image: arrow, size: size, hotSpot: CGPoint(x: 2, y: 2))
        feed.movePointer(to: CursorPositionMessage(displayID: 1, x: 0.42, y: 0.38, visible: true, shapeID: 1), shapes: [1: shape])
        return feed
    }
}
extension UIResponder {
    private static weak var found: UIResponder?

    fileprivate static var currentFirstResponder: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(noteFirstResponder), to: nil, from: nil, for: nil)
        return found
    }

    @objc private func noteFirstResponder() { UIResponder.found = self }
}

/// The harness's busy screen (`-screenLayoutLive YES`): 60 times a second the numbers change, the picture is shown again
/// and the pointer moves, as with a video or a scroll on the Mac.
@Observable
final class HarnessLive {
    var stats = StreamStats()
    @ObservationIgnored private var running: Task<Void, Never>?

    func start(feed: VideoFeed?, base: StreamStats) {
        guard running == nil else { return }
        stats = base
        let picture = feed?.latest
        let size = feed?.size ?? .zero
        running = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                tick += 1
                guard let self else { return }
                self.stats.framesPerSecond = 55 + Double(tick % 6)
                self.stats.delayMs = 30 + Double(tick % 9)
                if let feed, let picture {
                    feed.show(VideoDecoder.Picture(pixelBuffer: picture, width: Int(size.width), height: Int(size.height), decodeMs: 0))
                    feed.movePointer(to: CursorPositionMessage(displayID: 1, x: 0.4 + 0.1 * sin(Double(tick) / 30),
                                                               y: 0.4, visible: true, shapeID: 1), shapes: [:])
                }
            }
        }
    }
}
#endif
