import AppKit
import SwiftUI

/// The menu bar panel, top to bottom: this Mac and its phones, the lock, staying awake with the lid closed, what
/// macOS still needs to allow, the iPhone app's signing, the linked devices, and the pairing link.
struct MenuPanel: View {
    @Bindable var hub: Hub
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            // Until an older copy has gone and the settings are loaded, nothing here may change them or the Mac.
            Group {
                lock
                if hub.power.lidClosed != nil {
                    stayAwake
                }
                if !ScreenService.screenRecordingAllowed || !InputInjector.trusted {
                    Divider()
                    permissions
                }
                Divider()
                RenewalSection(hub: hub)
                Divider()
                devices
            }
            .disabled(!hub.tookOver)
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 360)
        .onAppear {
            hub.refreshRenewal()
            hub.recheckStayAwake()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(Host.current().localizedName ?? "This Mac").font(.headline)
                Text(connectionLine).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var connectionLine: String {
        if !hub.tookOver { return "Starting…" }
        if let problem = hub.serverProblem { return problem }
        if !hub.connectedDevices.isEmpty { return "Connected: \(hub.connectedDevices.joined(separator: ", "))" }
        if hub.tailnet.ipv4 != nil { return "No phone connected" }
        return "Tailscale is off: only this Mac can connect"
    }

    // MARK: Lock

    private var lock: some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(hub.config.locked ? "Locked" : "Lock")
                Text(hub.config.locked ? "Unlock at the Mac with Touch ID or your password"
                                       : "Blacks out the displays; your iPhone still sees them")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if hub.config.locked {
                Button("Unlock…") { hub.unlockAtTheMac() }
                    .disabled(!LockMenu.endsLock(curtainUp: hub.curtain.isOn))
            } else {
                Button("Lock Now", action: lockNow)
            }
        }
    }

    private func lockNow() {
        Task {
            do {
                try await hub.setPrivacyScreen(true)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn't lock this Mac"
                alert.informativeText = (error as? WireError)?.message ?? error.localizedDescription
                alert.runModal()
            }
        }
    }

    // MARK: Stay awake

    private var stayAwake: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Stay Awake with Lid Closed", isOn: Binding(get: { hub.config.stayAwake }, set: { hub.setStayAwake($0) }))
            Text(stayAwakeLine)
                .font(.caption).foregroundStyle(.secondary)
            if hub.config.stayAwake, hub.sleepArmed == false {
                HStack {
                    Text("Run once in Terminal: scripts/enable-lid-awake.sh")
                        .font(.caption)
                    Spacer()
                    if let repo = hub.config.repoPath {
                        Button("Copy Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Shell.quote(repo + "/scripts/enable-lid-awake.sh"), forType: .string)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var stayAwakeLine: String {
        guard hub.config.stayAwake else { return "Off: closing the lid puts this Mac to sleep" }
        if hub.sleepArmed == nil { return "Checking…" }
        if let note = hub.stayAwake.note { return note }
        if hub.stayAwake.muteOutput { return "On: running with the lid closed, speakers muted" }
        return "On: keeps running and reachable when the lid closes"
    }

    // MARK: Permissions

    @ViewBuilder private var permissions: some View {
        Text("Permissions").font(.subheadline.bold())
        if !ScreenService.screenRecordingAllowed {
            permissionRow("Screen Recording", detail: "for the live screen and sound") {
                ScreenService.requestScreenRecording()
            }
        }
        if !InputInjector.trusted {
            permissionRow("Accessibility", detail: "for taps, keys and the lock") {
                ScreenService.requestAccessibility()
            }
        }
    }

    private func permissionRow(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Allow…", action: action)
        }
    }

    // MARK: Linked devices

    private var devices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Linked Devices").font(.subheadline.bold())
            if hub.config.linkedDevices.isEmpty {
                Text("None yet").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(hub.config.linkedDevices.sorted { $0.lastSeen > $1.lastSeen }) { device in
                HStack {
                    Text(device.name)
                    Spacer()
                    Text(device.lastSeen, format: .relative(presentation: .named))
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            Toggle("Link Automatically", isOn: Binding(get: { hub.config.autoLink }, set: { hub.setAutoLink($0) }))
            Text(hub.config.autoLink
                ? "iPhones and iPads on your Tailscale account connect without the pairing link"
                : "New devices need the pairing link; linked devices still connect")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button(copied ? "Copied" : "Copy Pairing Link", systemImage: copied ? "checkmark" : "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hub.pairingLink, forType: .string)
                copied = true
            }
            .help("Paste it into Blackhole on your iPhone to connect a device that isn't on your Tailscale account.")
            .disabled(!hub.tookOver)
            Spacer()
            Button("Logs", systemImage: "doc.text.magnifyingglass") {
                NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Blackhole"))
            }
            .labelStyle(.iconOnly)
            Button("Quit", systemImage: "power") { NSApp.terminate(nil) }
                .labelStyle(.iconOnly)
                .help("Quit Blackhole (it starts again at your next login)")
                .disabled(!LockMenu.endsLock(curtainUp: hub.curtain.isOn))
        }
        .buttonStyle(.borderless)
    }
}
