import SwiftUI

/// The two places in Blackhole: your Mac's screen, and the Mac itself.
struct RootView: View {
    enum Section: Hashable {
        case screen, mac
    }

    @Environment(HubStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var section: Section = .screen

    var body: some View {
        TabView(selection: $section) {
            Tab("Screen", systemImage: "display", value: Section.screen) {
                ScreenTab(isActive: section == .screen)
            }
            Tab("Mac", systemImage: "laptopcomputer", value: Section.mac) {
                MacTab()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .sensoryFeedback(.selection, trigger: section)
        .overlay(alignment: .top) {
            ToastView()
        }
        .task {
            applyLaunchArguments()
            await store.connect()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !store.isConnected { Task { await store.connect() } }
        }
        .onOpenURL { url in
            Task { await open(url) }
        }
    }

    /// `-startTab mac` opens the Mac tab directly (used for checks).
    private func applyLaunchArguments() {
        if UserDefaults.standard.string(forKey: "startTab") == "mac" { section = .mac }
    }

    private func open(_ url: URL) async {
        guard url.host == "pair" else { return }
        let ok = await store.applyPairing(url)
        store.toast = ToastEvent(message: ok ? "Paired with \(store.settings.macName)." : "That pairing link isn't complete.",
                                 level: ok ? "info" : "error")
        section = .mac
    }
}

/// A short message at the top of the screen for failures and confirmations.
struct ToastView: View {
    @Environment(HubStore.self) private var store

    var body: some View {
        if let toast = store.toast {
            Label(toast.message, systemImage: toast.level == "error" ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(toast.level == "error" ? Color.orange : Color.green)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal)
                .padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: toast.message) {
                    try? await Task.sleep(for: .seconds(toast.level == "error" ? 5 : 3))
                    withAnimation { store.toast = nil }
                }
                .onTapGesture { withAnimation { store.toast = nil } }
                .accessibilityAddTraits(.isButton)
        }
    }
}
