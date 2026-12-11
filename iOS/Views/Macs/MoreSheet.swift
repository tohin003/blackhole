import SwiftUI

/// One Mac's sheet: quick actions (the lock, the displays, the clipboard both ways, power), volume and brightness,
/// staying awake with the lid closed, its sound on this iPhone, how it's doing, what macOS still needs to allow, and
/// rename and remove.
struct MoreSheet: View {
    var mac: MacConnection
    var onRemove: () -> Void
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    /// Play Mac Sound on iPhone, for this Mac: on unless turned off.
    @AppStorage private var playSound: Bool
    @State private var power: MacPowerParams.Action?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmingRemove = false

    init(mac: MacConnection, onRemove: @escaping () -> Void) {
        self.mac = mac
        self.onRemove = onRemove
        _playSound = AppStorage(wrappedValue: true, SoundPreference.key(mac.id))
    }

    var body: some View {
        NavigationStack {
            Form {
                if mac.isOnline, let hub = mac.hub {
                    quickActions(hub)
                    MacLevelsSection(title: "Sound & Brightness", displayId: nil)
                    switches(hub)
                    status(hub)
                    permissions(hub)
                } else {
                    unreachable
                }
                Section {
                    Button("Rename", systemImage: "pencil") {
                        newName = mac.name
                        renaming = true
                    }
                    Button("Remove This Mac", systemImage: "minus.circle", role: .destructive) { confirmingRemove = true }
                } footer: {
                    Text("A removed Mac doesn't come back by itself. Add a Mac brings it back.")
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle(mac.name)
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .alert("Rename", isPresented: $renaming) {
                TextField(mac.record.name, text: $newName)
                Button("Save") { fleet.rename(mac.id, to: newName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A name for this Mac on this iPhone. Leave it empty for the Mac's own name, \(mac.record.name).")
            }
            .confirmationDialog(powerTitle, isPresented: Binding(get: { power != nil }, set: { if !$0 { power = nil } }),
                                titleVisibility: .visible, presenting: power) { action in
                Button(powerVerb(action), role: .destructive) { Task { await send(action) } }
                Button("Cancel", role: .cancel) {}
            } message: { action in
                Text(powerNote(action))
            }
            .confirmationDialog("Remove \(mac.name)?", isPresented: $confirmingRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive, action: onRemove)
            } message: {
                Text("It leaves this iPhone's list and won't come back by itself. Add a Mac brings it back.")
            }
            .task { await mac.refresh() }
        }
        .environment(mac)
    }

    private var subtitle: String {
        if mac.isOnline {
            var parts = [mac.locked == true ? "Locked" : "Online", StatusLines.path(mac.host)]
            if let rtt = mac.roundTripMs { parts.append("\(rtt) ms") }
            if let os = mac.hub?.osVersion { parts.append("macOS \(os)") }
            return parts.joined(separator: " · ")
        }
        return mac.isConnecting ? "Connecting…" : "Offline"
    }

    // MARK: Sections

    private func quickActions(_ hub: HubInfo) -> some View {
        Section {
            HStack(spacing: 8) {
                if let locked = hub.privacyScreen {
                    action(locked ? "Unlock" : "Lock", locked ? "lock.fill" : "lock.open", prominent: locked) {
                        Task { await mac.setLocked(!locked) }
                    }
                }
                action("Display Off", "moon") {
                    Task { await send(.displaySleep) }
                }
                Menu {
                    Button("Copy the Mac's Clipboard Here", systemImage: "arrow.down.doc") { Task { await copyFromMac() } }
                    Button("Send This iPhone's Clipboard", systemImage: "arrow.up.doc") { Task { await sendToMac() } }
                } label: {
                    tileLabel("Clipboard", "doc.on.clipboard")
                }
                .buttonStyle(.glass)
                Menu {
                    Button("Wake Displays", systemImage: "sun.max") { Task { await send(.displayWake) } }
                    Button("Sleep", systemImage: "moon.zzz") { power = .sleep }
                    Button("Restart", systemImage: "arrow.clockwise") { power = .restart }
                    Button("Shut Down", systemImage: "power", role: .destructive) { power = .shutDown }
                } label: {
                    tileLabel("Power", "power")
                }
                .buttonStyle(.glass)
            }
            .labelStyle(.titleAndIcon)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private func action(_ title: String, _ symbol: String, prominent: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { tileLabel(title, symbol) }
            .modifier(TileStyle(prominent: prominent))
    }

    private func tileLabel(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title3)
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }

    @ViewBuilder private func switches(_ hub: HubInfo) -> some View {
        if let stayAwake = hub.stayAwake {
            Section {
                Toggle("Stay Awake with Lid Closed", systemImage: "laptopcomputer", isOn: Binding(
                    get: { stayAwake.enabled }, set: { on in Task { await mac.setFlag(Method.macStayAwake, on) } }))
            } footer: {
                Text(stayAwakeNote(stayAwake))
            }
        }
        Section {
            Toggle("Play Mac Sound on iPhone", systemImage: "speaker.wave.2", isOn: $playSound)
            Toggle("Live Screen", systemImage: "video", isOn: Binding(get: { mac.screenSharing }, set: { on in
                Task { _ = await mac.setScreenSharing(on) }
            }))
        } footer: {
            Text("The sound plays while this Mac's screen is open here, and keeps playing when the iPhone locks. With the live screen off, Blackhole doesn't record this Mac's screen for any phone.")
        }
    }

    private func stayAwakeNote(_ info: StayAwakeInfo) -> String {
        if info.enabled, !info.active {
            return info.note ?? (info.armed ? "On, but not active right now." : "Needs one-time setup on the Mac.")
        }
        if info.active { return "Its lid can close and it stays awake and reachable from here." }
        return "Off: closing the lid puts it to sleep, as usual."
    }

    private func status(_ hub: HubInfo) -> some View {
        Section("Status") {
            if let power = hub.power {
                if let battery = power.batteryPercent {
                    LabeledContent("Battery", value: "\(battery)% · \(power.charging == true ? "Charging" : power.onAC ? "On power" : "On battery")")
                } else {
                    LabeledContent("Power", value: power.onAC ? "On power" : "On battery")
                }
            }
            if let lid = hub.lidClosed {
                LabeledContent("Lid", value: lid ? (hub.stayAwake?.active == true ? "Closed · awake" : "Closed") : "Open")
            }
            if let load = hub.load {
                let cpu = Int(min(100, load.loadAverage / Double(max(load.cpuCount, 1)) * 100).rounded())
                LabeledContent("Load", value: "CPU \(cpu)% · Memory \(memoryWord(load.memoryPressure))")
            }
            LabeledContent("Reached", value: [StatusLines.path(mac.host), mac.roundTripMs.map { "\($0) ms" }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            if let model = hub.model {
                LabeledContent("Model", value: [model, hub.osVersion.map { "macOS \($0)" }].compactMap { $0 }.joined(separator: " · "))
            }
            LabeledContent("Mac User", value: hub.user)
            LabeledContent("Blackhole", value: hub.version)
        }
    }

    private func memoryWord(_ pressure: String) -> String {
        switch pressure {
        case "warning": "tight"
        case "critical": "critical"
        default: "fine"
        }
    }

    @ViewBuilder private func permissions(_ hub: HubInfo) -> some View {
        if !hub.screenRecording || !hub.accessibility {
            Section {
                PermissionRow(title: "Screen Recording", detail: "For the live screen", allowed: hub.screenRecording) {
                    Task { await ask("screen") }
                }
                PermissionRow(title: "Accessibility", detail: "For taps, typing and the lock", allowed: hub.accessibility) {
                    Task { await ask("accessibility") }
                }
            } header: {
                Text("On the Mac")
            } footer: {
                Text("macOS asks on the Mac. You can answer from its screen here: tap the switch in System Settings.")
            }
        }
    }

    private var unreachable: some View {
        Section {
            Label(mac.isConnecting ? "Connecting…" : (mac.offlineReason ?? "Not connected."),
                  systemImage: mac.isConnecting ? "antenna.radiowaves.left.and.right" : "wifi.slash")
                .foregroundStyle(.secondary)
            Button("Try Again", systemImage: "arrow.clockwise") { mac.start() }
                .disabled(mac.isConnecting)
        } footer: {
            // A refusal's next step is in its reason above.
            if mac.refusal == nil {
                Text("Check that the Mac is awake, with Blackhole in its menu bar, and that Tailscale is on here and on the Mac.")
            }
        }
    }

    // MARK: Actions

    private var powerTitle: String {
        switch power {
        case .restart: "Restart \(mac.name)?"
        case .shutDown: "Shut Down \(mac.name)?"
        default: "Put \(mac.name) to Sleep?"
        }
    }

    private func powerVerb(_ action: MacPowerParams.Action) -> String {
        switch action {
        case .restart: "Restart"
        case .shutDown: "Shut Down"
        default: "Sleep"
        }
    }

    private func powerNote(_ action: MacPowerParams.Action) -> String {
        switch action {
        case .restart: "A restarted Mac stays offline until someone logs in at it."
        case .shutDown: "It stays off until someone turns it on at the Mac."
        default: "A sleeping Mac goes offline until something wakes it."
        }
    }

    private func send(_ action: MacPowerParams.Action) async {
        await mac.perform {
            try await mac.send(Method.macPower, MacPowerParams(action: action))
            let done: String = switch action {
            case .displaySleep: "Displays off."
            case .displayWake: "Displays on."
            case .sleep: "Going to sleep."
            case .restart: "Restarting."
            case .shutDown: "Shutting down."
            }
            fleet.toast = ToastEvent(message: done, level: "info")
        }
    }

    private func copyFromMac() async {
        await mac.perform {
            let clip: ClipboardText = try await mac.request(Method.macClipboardGet, Empty())
            if let text = clip.text {
                UIPasteboard.general.string = text
                fleet.toast = ToastEvent(message: "Copied the Mac's clipboard.", level: "info")
            } else {
                fleet.toast = ToastEvent(message: "The Mac's clipboard has no text.", level: "info")
            }
        }
    }

    private func sendToMac() async {
        guard let text = UIPasteboard.general.string else {
            fleet.toast = ToastEvent(message: "This iPhone's clipboard has no text.", level: "info")
            return
        }
        await mac.perform {
            try await mac.send(Method.macClipboardSet, ClipboardText(text: text))
            fleet.toast = ToastEvent(message: "Sent to the Mac's clipboard.", level: "info")
        }
    }

    private func ask(_ kind: String) async {
        await mac.perform {
            let result: OKResult = try await mac.request(Method.macPermission, PermissionParams(kind: kind))
            fleet.toast = ToastEvent(message: result.message ?? "Asked on the Mac.", level: "info")
        }
    }
}

/// A quick action's tile: on glass, and on amber glass while it's on.
private struct TileStyle: ViewModifier {
    var prominent: Bool

    func body(content: Content) -> some View {
        if prominent {
            content.buttonStyle(.glassProminent).tint(Theme.amber).foregroundStyle(Color.black)
        } else {
            content.buttonStyle(.glass)
        }
    }
}
