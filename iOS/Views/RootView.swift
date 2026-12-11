import SwiftUI

/// Blackhole's places: the Macs (home), each Mac's screen (opened from its card, zooming out of it), and the sheets:
/// a Mac's More, Add a Mac, and Settings.
struct RootView: View {
    enum Sheet: Identifiable, Hashable {
        case add, settings, more(String)
        /// A pairing link opened from outside the app: what it would add, before anything is added.
        case pairing(URL)

        var id: String {
            switch self {
            case .add: "add"
            case .settings: "settings"
            case .more(let id): "more-" + id
            case .pairing: "pairing"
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
            case .pairing(let url):
                PairingSheet(link: url)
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
            if phase == .active { Task { await SigningReminder.schedule(expiration: SigningInfo.expiration) } }
        }
        // A Mac that's gone (removed, or folded into another entry) takes its screen with it.
        .onChange(of: fleet.macs.map(\.id)) { _, ids in
            path.removeAll { !ids.contains($0) }
        }
        // Any app or web page can open a pairing link: it shows what it would add, and adds nothing until asked.
        .onOpenURL { url in
            if url.host == "pair" { sheet = .pairing(url) }
        }
        #if DEBUG
        .task { applyLaunchArguments() }
        #endif
    }

    #if DEBUG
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
    #endif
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
