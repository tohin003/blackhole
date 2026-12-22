import SwiftUI

/// The screen's controls, defined once for both arrangements so they can't drift apart: two glass bars in portrait
/// (the navigation bar on top, with the way back, the Mac switcher and Landscape; the bottom bar with Keys, Lock,
/// the Spaces and Sound and More), and a glass column beside the picture in landscape. Each control has the same name,
/// symbol, state and action in both, and the same name for VoiceOver.
struct ScreenControls {
    enum Item: Hashable {
        case orientation, keys, lock, sound, more
    }

    /// The screen is laid on its side.
    var landscape: Bool
    /// Whether the app turns when asked (an iPhone).
    var canRotate: Bool
    /// Whether the live screen is on.
    var sharing: Bool
    /// Whether the lock blacks out the Mac's displays; nil when the hub has no lock.
    var locked: Bool?
    /// The Mac's sound is playing on this phone.
    var soundPlaying: Bool
    /// The Mac's own speakers are muted (its sound still plays here).
    var macMuted = false
    /// The keyboard and the row of Mac keys are up.
    var keysUp: Bool
    @Binding var scrollMode: Bool
    var displays: [DisplayInfo]
    @Binding var displayId: UInt32
    @Binding var quality: ScreenClient.Quality
    /// Smooth: frames at an even pace, a little later.
    @Binding var smooth: Bool
    /// The Spaces, for the bottom bar.
    var spaces: SpacesBar
    /// The stream's badge, at the trailing end of the navigation bar; nil until the picture streams.
    var stats: StreamStatsView? = nil
    var rotate: () -> Void
    var toggleSharing: () -> Void
    var setLocked: (Bool) -> Void
    var toggleKeys: () -> Void
    var showSound: () -> Void
    /// The Mac's own sheet (power, clipboard, stay awake, permissions); nil where there's none (the layout harness).
    var showMac: (() -> Void)?
    var showGestures: () -> Void
    var showTextBox: () -> Void
    var missionControl: () -> Void
    var refreshSpaces: () -> Void

    /// The landscape column, top to bottom: the way back upright first, then input, the lock, sound and the rest.
    var columnItems: [Item] {
        var items: [Item] = canRotate ? [.orientation] : []
        items.append(.keys)
        if locked != nil { items.append(.lock) }
        items += [.sound, .more]
        return items
    }

    /// Portrait: Landscape and the stream's badge in the navigation bar, the rest in the bottom bar.
    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        if canRotate {
            ToolbarItem(placement: .topBarTrailing) { control(.orientation) }
        }
        if let stats {
            // The disc is its own colour: no glass capsule around it.
            ToolbarItem(placement: .topBarTrailing) { stats }
                .sharedBackgroundVisibility(.hidden)
        }
        ToolbarItemGroup(placement: .bottomBar) {
            control(.keys).toggleStyle(.button)
            if locked != nil { control(.lock).toggleStyle(.button) }
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) { spaces.inToolbar() }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItemGroup(placement: .bottomBar) {
            control(.sound)
            control(.more)
        }
    }

    /// One control, unstyled: the bars and the column each dress it their own way.
    @ViewBuilder func control(_ item: Item) -> some View {
        let _ = RenderCount.tick("controls")
        switch item {
        case .orientation:
            Button(landscape ? "Portrait" : "Landscape",
                   systemImage: landscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate", action: rotate)
                .accessibilityHint(landscape ? "Stands the app upright again."
                                             : "Turns the app on its side, so the Mac's screen fills it.")
        case .keys:
            Toggle("Keys", systemImage: "keyboard", isOn: Binding(get: { keysUp }, set: { _ in toggleKeys() }))
                .accessibilityHint("The keyboard, with a row of Mac keys: esc, tab, ⌘ ⌥ ⌃ ⇧, arrows, function keys and shortcuts.")
        case .lock:
            Toggle("Lock", systemImage: locked == true ? "lock.fill" : "lock.open",
                   isOn: Binding(get: { locked == true }, set: { on in setLocked(on) }))
                .accessibilityHint("Blacks out the Mac's displays while you drive it from here. At the Mac, Touch ID or the password lifts it.")
        case .sound:
            // The Mac's own speakers muted: the sound is only on this iPhone.
            Button("Sound", systemImage: macMuted ? "iphone.radiowaves.left.and.right"
                                                  : soundPlaying ? "speaker.wave.2.fill" : "speaker.wave.2",
                   action: showSound)
            .accessibilityValue([soundPlaying ? "The Mac's sound is playing here" : nil, macMuted ? "Mac muted" : nil]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint("The Mac's sound on this iPhone, and the Mac's own speakers.")
        case .more:
            Menu("More", systemImage: "ellipsis") { options }
        }
    }

    @ViewBuilder private var options: some View {
        let _ = RenderCount.tick("menu")
        Section {
            Button("Text Box", systemImage: "square.and.pencil", action: showTextBox)
            Toggle("Drag to Scroll", systemImage: "scroll", isOn: $scrollMode)
            Button("How to Control", systemImage: "hand.tap", action: showGestures)
        }
        Section {
            if displays.count > 1 {
                Picker("Display", selection: $displayId) {
                    ForEach(displays) { display in
                        Label(display.name, systemImage: display.isMain ? "display" : "display.2").tag(display.id)
                    }
                }
            }
            Picker("Quality", selection: $quality) {
                ForEach(ScreenClient.Quality.allCases) { quality in Text(quality.title).tag(quality) }
            }
            Toggle(isOn: $smooth) {
                Text("Smooth Motion")
                Text("Evens out stutter, a refresh later.")
            }
            Button("Mission Control", systemImage: "rectangle.3.group", action: missionControl)
            Button("Refresh Spaces", systemImage: "arrow.clockwise", action: refreshSpaces)
        }
        Section {
            Button(sharing ? "Turn Off Live Screen" : "Turn On Live Screen",
                   systemImage: sharing ? "video.slash" : "video", action: toggleSharing)
            if let showMac {
                Button("Mac Controls", systemImage: "slider.horizontal.3", action: showMac)
            }
        }
    }
}

extension View {
    /// The bottom bar steps aside on its side (the controls stand beside the picture) and while the keys are up. Not for
    /// a zoomed picture: hidden and shown with each pinch, the picture's room changed size under the fingers.
    func screenBottomBar(landscape: Bool, keysUp: Bool) -> some View {
        toolbarVisibility(landscape || keysUp ? .hidden : .automatic, for: .bottomBar)
    }
}

/// The controls down a landscape margin: a 44-point glass circle each, icon only (VoiceOver and the large content
/// viewer still have the names). A switch that's on shows filled, on Starlight glass. On a short screen they close
/// up; in the short, wide room above a keyboard they stand three to a row; they scroll only if even that's too tall.
struct ScreenControlColumn: View {
    var controls: ScreenControls

    var body: some View {
        ViewThatFits(in: [.horizontal, .vertical]) {
            column(spacing: 8)
            column(spacing: 3)
            rows(of: 3, spacing: 8)
            ScrollView {
                column(spacing: 8)
                    .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
        .buttonStyle(ColumnButtonStyle())
        .toggleStyle(ColumnToggleStyle())
        .labelStyle(.iconOnly)
        .tint(.primary)
        // The glyphs grow with the text up to what a 44-point circle holds; beyond that the large content viewer
        // shows them, as in the system's bars.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func column(spacing: CGFloat) -> some View {
        GlassEffectContainer(spacing: spacing) {
            VStack(spacing: spacing) {
                ForEach(controls.columnItems, id: \.self) { item in
                    controls.control(item)
                        .accessibilityShowsLargeContentViewer()
                }
            }
        }
    }

    /// The column's order, read across and then down.
    private func rows(of count: Int, spacing: CGFloat) -> some View {
        let items = controls.columnItems
        return GlassEffectContainer(spacing: spacing) {
            Grid(horizontalSpacing: spacing, verticalSpacing: spacing) {
                ForEach(Array(stride(from: 0, to: items.count, by: count)), id: \.self) { start in
                    GridRow {
                        ForEach(items[start..<min(start + count, items.count)], id: \.self) { item in
                            controls.control(item)
                                .accessibilityShowsLargeContentViewer()
                        }
                    }
                }
            }
        }
    }
}

/// A column button: its icon centred in a 44-point glass circle, all of which takes the tap.
private struct ColumnButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(isOn ? AnyShapeStyle(Theme.onAccent) : AnyShapeStyle(.tint))
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .glassEffect(isOn ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: .circle)
    }
}

/// A column switch: a column button that flips it, filled and on Starlight glass while it's on (not by colour alone).
private struct ColumnToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .symbolVariant(configuration.isOn ? .fill : .none)
        }
        .buttonStyle(ColumnButtonStyle(isOn: configuration.isOn))
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}
