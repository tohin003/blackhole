import SwiftUI

/// A small glass pill as the Mac's sound starts being heard here: it's also playing aloud on the Mac, with a switch to
/// mute the Mac's speakers and, on tap, the Mac's volume. What the phone plays never changes with it. It goes by
/// itself after a few seconds, but not while a finger is on it.
struct SoundNoticePill: View {
    @Binding var levels: MacLevels?
    var done: () -> Void
    @Environment(MacConnection.self) private var mac
    /// The screenshots' `-demoNotice open`: the volume shown, and the pill stays.
    private static let demoNotice: String? = {
        #if DEBUG
        DemoHub.isOn ? UserDefaults.standard.string(forKey: "demoNotice") : nil
        #else
        nil
        #endif
    }()
    @State private var expanded = Self.demoNotice == "open"
    @State private var touching = false
    /// Bumped by each touch, to start the wait to go again.
    @State private var lastTouch = 0
    @State private var volume = 0.5
    @State private var sender = LevelSender()
    /// A mute asked of the Mac and not answered yet. If it fails, the Mac's own state shows again.
    @State private var pendingMute: Bool?

    private var muted: Bool { pendingMute ?? (levels?.muted == true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    expanded.toggle()
                    lastTouch += 1
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(Theme.amber)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(muted ? "Muted on the Mac" : "Also playing on the Mac")
                                .font(.footnote.weight(.semibold))
                            Text("You keep hearing it here")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(expanded ? "Hides the Mac's volume." : "Shows the Mac's volume.")
                Toggle(isOn: Binding(get: { muted }, set: setMuted)) {
                    Label(muted ? "Muted" : "Mute Mac", systemImage: muted ? "speaker.slash.fill" : "speaker.slash")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(muted ? Theme.space : Color.primary)
                }
                .toggleStyle(.button)
                .buttonStyle(.glass)
                .accessibilityLabel("Mute the Mac's speakers")
                .accessibilityHint("You keep hearing it here.")
            }
            if expanded, levels?.volume != nil {
                Slider(value: Binding(get: { volume }, set: setVolume), in: 0...1) {
                    Text("Mac's Volume")
                } minimumValueLabel: {
                    Image(systemName: "speaker.fill")
                } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3.fill")
                } onEditingChanged: { editing in
                    touching = editing
                    lastTouch += 1
                }
                .tint(Theme.warmWhite)
                .padding(.trailing, 8)
                .padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: 380)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 16)
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in touching = true }
            .onEnded { _ in
                touching = false
                lastTouch += 1
            })
        .onAppear { volume = levels?.volume ?? volume }
        .onChange(of: levels?.volume) { _, value in if let value, !touching { volume = value } }
        .task(id: lastTouch) {
            guard Self.demoNotice == nil else { return }
            try? await Task.sleep(for: .seconds(expanded ? 8 : 5))
            if !touching, !Task.isCancelled { done() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mac sound")
    }

    private func setMuted(_ mute: Bool) {
        lastTouch += 1
        pendingMute = mute
        change(MacLevelsParams(displayId: nil, muted: mute))
    }

    /// Turning the volume up also unmutes, as the Mac's own volume keys do.
    private func setVolume(_ value: Double) {
        volume = value
        let unmute = muted && value > 0
        if unmute { pendingMute = false }
        change(MacLevelsParams(displayId: nil, volume: value, muted: unmute ? false : nil))
    }

    /// The pill shows what the Mac answered; a change that fails goes back to what it last said, and says why.
    private func change(_ params: MacLevelsParams) {
        sender.send(params, mac: mac) { result in
            pendingMute = nil
            switch result {
            case .success(let current):
                levels = current
            case .failure(let error):
                volume = levels?.volume ?? volume
                mac.onToast?(ToastEvent(message: HubClient.describe(error), level: "error"))
            }
        }
    }
}
