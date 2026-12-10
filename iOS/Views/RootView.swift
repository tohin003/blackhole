import SwiftUI

/// Blackhole's places: the Macs (home), each Mac's screen (opened from its card, zooming out of it), and the sheets:
/// a Mac's More, Add a Mac, and Settings.
struct RootView: View {
    enum Sheet: Identifiable, Hashable {
        case add, settings, more(String)

        var id: String {
            switch self {
            case .add: "add"
            case .settings: "settings"
            case .more(let id): "more-" + id
            }
        }
    }

    @Environment(Fleet.self) private var fleet
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [String] = []
    @State private var sheet: Sheet?
    @Namespace private var zoom

    var body: some View {
        NavigationStack(path: $path) {
            MacsView(zoom: zoom, open: { path = [$0] }, show: { sheet = $0 })
                .navigationDestination(for: String.self) { id in
                    ScreenView(macID: id, switchTo: { path = [$0] }, showMore: { sheet = .more(id) })
                        .navigationTransition(.zoom(sourceID: id, in: zoom))
                }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add:
                AddMacView()
            case .settings:
                SettingsView()
            case .more(let id):
                if let mac = fleet.mac(id) {
                    MoreSheet(mac: mac, onRemove: {
                        self.sheet = nil
                        path.removeAll()
                        fleet.remove(id)
                    })
                    .presentationDetents([.medium, .large])
                }
            }
        }
        .overlay(alignment: .top) {
            ToastView()
        }
        .preferredColorScheme(.dark)
        // In front, every Mac connects; in the background they let go (`Fleet.setActive`).
        .onChange(of: scenePhase != .background, initial: true) { _, inFront in
            fleet.setActive(inFront)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { Task { await SigningReminder.schedule(expiration: fleet.signingExpiry) } }
        }
        // A Mac that's gone (removed, or folded into another entry) takes its screen with it.
        .onChange(of: fleet.macs.map(\.id)) { _, ids in
            path.removeAll { !ids.contains($0) }
        }
        .onOpenURL { url in
            Task { await open(url) }
        }
        .task { applyLaunchArguments() }
    }

    private func open(_ url: URL) async {
        guard url.host == "pair" else { return }
        if let name = await fleet.applyPairing(url) {
            fleet.toast = ToastEvent(message: "Linked \(name).", level: "info")
        } else {
            fleet.toast = ToastEvent(message: "That pairing link isn't complete.", level: "error")
        }
    }

    /// `-demoOpen screen|more|add|settings` opens a place at launch, for screenshots and checks.
    private func applyLaunchArguments() {
        let first = fleet.online.first?.id
        switch UserDefaults.standard.string(forKey: "demoOpen") {
        case "screen": if let first { path = [first] }
        case "more": if let first { sheet = .more(first) }
        case "add": sheet = .add
        case "settings": sheet = .settings
        default: break
        }
    }
}

/// A short message at the top of the screen for failures and confirmations.
struct ToastView: View {
    @Environment(Fleet.self) private var fleet

    var body: some View {
        if let toast = fleet.toast {
            Label(toast.message, systemImage: toast.level == "error" ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(toast.level == "error" ? Color.orange : Theme.warmWhite)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: toast.message) {
                    try? await Task.sleep(for: .seconds(toast.level == "error" ? 5 : 3))
                    withAnimation { fleet.toast = nil }
                }
                .onTapGesture { withAnimation { fleet.toast = nil } }
                .accessibilityAddTraits(.isButton)
        }
    }
}
