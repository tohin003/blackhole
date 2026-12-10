import AppKit
import SwiftUI

/// The menu bar panel: is the hub reachable, what macOS still needs to allow, the iPhone app's signing.
struct MenuPanel: View {
    @Bindable var hub: Hub
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            permissions
            Divider()
            RenewalSection(hub: hub)
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 360)
        .onAppear { hub.refreshRenewal() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: MenuBarIcon.image)
                .resizable()
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("Blackhole").font(.headline)
                Text(connectionLine).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var connectionLine: String {
        if !hub.connectedDevices.isEmpty { return "Connected: \(hub.connectedDevices.joined(separator: ", "))" }
        if let ip = hub.tailnet.ipv4 { return "Waiting for your iPhone on \(hub.tailnet.dnsName ?? ip)" }
        return "Tailscale is off: only this Mac can connect"
    }

    @ViewBuilder private var permissions: some View {
        Text("This Mac").font(.subheadline.bold())
        permissionRow("Screen Recording", allowed: ScreenService.screenRecordingAllowed, detail: "for the live screen") {
            ScreenService.requestScreenRecording()
        }
        permissionRow("Accessibility", allowed: InputInjector.trusted, detail: "for taps, keys and the privacy screen") {
            ScreenService.requestAccessibility()
        }
    }

    private func permissionRow(_ title: String, allowed: Bool, detail: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: allowed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(allowed ? .green : .orange)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !allowed {
                Button("Allow…", action: action)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button(copied ? "Copied" : "Copy Pairing Link", systemImage: copied ? "checkmark" : "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hub.pairingLink, forType: .string)
                copied = true
            }
            .help("Paste it into Blackhole on your iPhone (Mac tab › Pair) to connect without rebuilding.")
            Spacer()
            Button("Logs", systemImage: "doc.text.magnifyingglass") {
                NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Blackhole"))
            }
            .labelStyle(.iconOnly)
            Button("Quit", systemImage: "power") { NSApp.terminate(nil) }
                .labelStyle(.iconOnly)
                .help("Quit Blackhole (it starts again at your next login)")
        }
        .buttonStyle(.borderless)
    }
}
