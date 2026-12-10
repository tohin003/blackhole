import SwiftUI

/// A Mac that isn't answering: connecting, or what to check and Try Again.
struct MacUnreachableView: View {
    var mac: MacConnection

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                OrbitGlyph(symbol: OrbitGlyph.symbol(for: mac.record), state: mac.isConnecting ? .connecting : .offline,
                           size: 96)
                    .padding(.top, 40)
                Text(mac.isConnecting ? "Connecting to \(mac.name)…" : "Can't reach \(mac.name)")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                if let reason = mac.offlineReason {
                    Text(reason)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Label("Tailscale is on, on this iPhone and on the Mac", systemImage: "point.3.filled.connected.trianglepath.dotted")
                    Label("The Mac is awake, with Blackhole in its menu bar", systemImage: "menubar.rectangle")
                    Label("Both are signed in to the same Tailscale account", systemImage: "person.badge.key")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding()
                .background(.fill.quaternary, in: .rect(cornerRadius: 18))
                Button {
                    mac.start()
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                        .frame(maxWidth: 280)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(mac.isConnecting)
            }
            .padding()
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
    }
}

/// A macOS permission Blackhole needs, and Allow to ask for it on the Mac.
struct PermissionRow: View {
    var title: String
    var detail: String
    var allowed: Bool
    var request: () -> Void

    var body: some View {
        HStack {
            Image(systemName: allowed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(allowed ? Theme.amber : .orange)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(allowed ? detail : "\(detail). Not allowed yet.").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if !allowed {
                Button("Allow", action: request)
                    .buttonStyle(.glass)
                    .accessibilityLabel("Allow \(title)")
            }
        }
        .accessibilityElement(children: .contain)
    }
}
