import SwiftUI
import UserNotifications

/// The app itself: its signing (when it ends, which Mac renews it, Renew Now, renew automatically), the reminder a day
/// before, and about.
struct SettingsView: View {
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage(SigningReminder.enabledKey) private var remind = true
    @State private var notifications: UNAuthorizationStatus = .notDetermined
    @State private var renewing = false

    private var renewer: MacConnection? { fleet.renewingMac ?? fleet.online.first }

    var body: some View {
        NavigationStack {
            Form {
                signing
                reminder
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                    Text("See and drive your Macs from this iPhone over Tailscale: their screens, their sound, the mouse and keyboard, and a lock that blacks out their displays.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.space.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .task { await readNotifications() }
        }
    }

    private var signing: some View {
        Section {
            HStack(spacing: 14) {
                SigningOrbit(expiry: fleet.signingExpiry, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    if let expiry = fleet.signingExpiry {
                        Text("Works until \(expiry.formatted(.dateTime.weekday(.wide).day().month().hour().minute()))")
                        Text(expiry, format: .relative(presentation: .named))
                            .font(.footnote)
                            .foregroundStyle(expiry.timeIntervalSinceNow < 86_400 ? Color.orange : Color.secondary)
                    } else {
                        Text("A development build, with no signing deadline")
                    }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            if let mac = renewer, let renewal = mac.hub?.renewal {
                LabeledContent("Renewed By", value: mac.name)
                if let last = renewal.lastAttempt {
                    LabeledContent("Last Renewal") {
                        VStack(alignment: .trailing) {
                            Text(last, format: .relative(presentation: .named))
                            if let result = renewal.lastResult {
                                Text(result).font(.footnote)
                                    .foregroundStyle(renewal.lastSucceeded == false ? Color.orange : Color.secondary)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
                Button {
                    Task { await renew(on: mac) }
                } label: {
                    Label(renewal.running || renewing ? "Renewing on \(mac.name)…" : "Renew Now",
                          systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(renewal.running || renewing)
                Toggle("Renew Automatically", systemImage: "clock.arrow.circlepath", isOn: Binding(
                    get: { renewal.autoRenew ?? true },
                    set: { on in Task { await mac.setFlag(Method.macRenewAuto, on) } }))
            } else {
                Text("No Mac that renews it is online right now.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("This App's Signing")
        } footer: {
            Text("Signed with your own Apple ID, so each install lasts 7 days. A Mac renews it before then, whenever this iPhone is nearby on the same Wi-Fi or plugged in.")
        }
    }

    private var reminder: some View {
        Section {
            Toggle("Remind Me a Day Before", systemImage: "bell.badge", isOn: $remind)
                .onChange(of: remind) { _, on in
                    Task {
                        if on { await SigningReminder.askIfUndecided(expiration: fleet.signingExpiry) }
                        await SigningReminder.schedule(expiration: fleet.signingExpiry)
                        await readNotifications()
                    }
                }
            if remind, notifications == .denied {
                Button("Allow Notifications in Settings", systemImage: "gear") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
        } footer: {
            Text(remind && notifications == .denied
                 ? "Notifications are off for Blackhole, so the reminder can't show. The date stays at the foot of your Macs."
                 : "A notification 24 hours before the signing ends. If a Mac has renewed the app since, opening Blackhole once moves it.")
        }
    }

    private func readNotifications() async {
        notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func renew(on mac: MacConnection) async {
        renewing = true
        defer { renewing = false }
        await mac.perform {
            let result: OKResult = try await mac.request(Method.macRenew, Empty())
            fleet.toast = ToastEvent(message: result.message ?? "Renewing on \(mac.name).", level: "info")
            try? await Task.sleep(for: .seconds(3))
            await mac.refresh()
        }
    }
}
