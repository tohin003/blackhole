import SwiftUI

/// Adding a Mac takes no codes: put it on the same Tailscale account, install Blackhole on it, and it appears by
/// itself. Below, what's on the tailnet and how each answered; out of the way, a Tailscale name to type and the
/// pairing link.
struct AddMacView: View {
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var adding = false
    @State private var problem: String?
    @State private var showingPairing = false

    private static let install = "scripts/install.sh --mac-only"

    var body: some View {
        NavigationStack {
            List {
                Section {
                    step(1, "Sign the Mac in to Tailscale", "With the same account as this iPhone.")
                    step(2, "Install Blackhole on it", "In Terminal, in the Blackhole folder:") {
                        HStack {
                            // Non-breaking hyphens: a narrow line wraps at the space, never inside "--mac-only".
                            Text(Self.install.replacingOccurrences(of: "-", with: "\u{2011}"))
                                .font(.callout.monospaced())
                                .accessibilityLabel(Self.install)
                            Spacer(minLength: 4)
                            Button("Copy Command", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = Self.install
                                fleet.toast = ToastEvent(message: "Copied.", level: "info")
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                        }
                        .padding(.top, 4)
                    }
                    step(3, "It appears here by itself", "Blackhole looks over your tailnet when it opens, and each minute while your Macs are on screen.")
                }
                tailnet
                Section {
                    HStack {
                        TextField("Tailscale name, such as studio", text: $host)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .onSubmit { Task { await add() } }
                        if adding {
                            ProgressView()
                        } else {
                            Button("Add") { Task { await add() } }
                                .buttonStyle(.glass)
                                .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    Button("Paste a Pairing Link", systemImage: "link") { showingPairing = true }
                } header: {
                    Text("Or by Hand")
                } footer: {
                    Text(problem ?? "For a Mac that doesn't link devices by itself: its menu bar has Copy Pairing Link.")
                        .foregroundStyle(problem == nil ? Color.secondary : Color.orange)
                }
            }
            .scrollContentBackground(.hidden)
            .background {
                ZStack {
                    Theme.space
                    CurvedGrid(well: UnitPoint(x: 0.5, y: 0.12))
                }
                .ignoresSafeArea()
            }
            .navigationTitle("Add a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .refreshable { await fleet.discover() }
            .task { await fleet.discover() }
            .sheet(isPresented: $showingPairing) { PairingSheet { dismiss() } }
        }
    }

    private var tailnet: some View {
        Section {
            if fleet.findings.isEmpty {
                HStack(spacing: 10) {
                    if fleet.discovering { ProgressView() }
                    Text(fleet.online.isEmpty ? "Once one Mac answers, the others on your tailnet show here."
                                              : fleet.discovering ? "Looking…" : "No other Macs on your tailnet yet.")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(fleet.findings) { finding in
                FindingRow(finding: finding) { fleet.restore(finding) }
            }
        } header: {
            HStack {
                Text("On Your Tailnet")
                if fleet.discovering, !fleet.findings.isEmpty {
                    ProgressView().controlSize(.mini)
                }
            }
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        step(number, title, detail) { EmptyView() }
    }

    private func step<Extra: View>(_ number: Int, _ title: String, _ detail: String,
                                   @ViewBuilder extra: () -> Extra) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.callout.bold().monospacedDigit())
                .foregroundStyle(Theme.space)
                .frame(width: 26, height: 26)
                .background(Theme.warmWhite, in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                extra()
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number): \(title). \(detail)")
    }

    private func add() async {
        adding = true
        defer { adding = false }
        problem = await fleet.add(host: host)
        if problem == nil {
            fleet.toast = ToastEvent(message: "Added.", level: "info")
            host = ""
        }
    }
}

/// A Mac on the tailnet and how it answered.
private struct FindingRow: View {
    var finding: PeerFinding
    var restore: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.peer.name)
                if let dns = finding.peer.dnsName {
                    Text(dns).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            switch finding.status {
            case .linked:
                Label("Linked", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.amber)
                    .labelStyle(.titleAndIcon)
            case .removed:
                Button("Add Back", action: restore)
                    .buttonStyle(.glass)
            case .needsPairing:
                Text("Needs Its Link").foregroundStyle(.secondary)
            case .notInstalled:
                Text("Not Installed").foregroundStyle(.secondary)
            case .offline:
                Text("Offline").foregroundStyle(.secondary)
            }
        }
        .font(.body)
        .accessibilityElement(children: .combine)
    }
}

/// Paste the pairing link from a Mac's menu bar: for a Mac that doesn't link devices by itself.
struct PairingSheet: View {
    var done: () -> Void
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var pairing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("blackhole://pair?…", text: $link, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(2...5)
                    PasteButton(payloadType: String.self) { strings in
                        link = strings.first ?? ""
                    }
                } footer: {
                    Text("On the Mac, open Blackhole in the menu bar and choose Copy Pairing Link. With Universal Clipboard, paste it here.")
                }
            }
            .navigationTitle("Pairing Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Link", systemImage: "link") { Task { await pair() } }
                        .disabled(link.isEmpty || pairing)
                }
            }
        }
    }

    private func pair() async {
        pairing = true
        defer { pairing = false }
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              let name = await fleet.applyPairing(url) else {
            fleet.toast = ToastEvent(message: "That isn't a complete pairing link.", level: "error")
            return
        }
        fleet.toast = ToastEvent(message: "Linked \(name).", level: "info")
        dismiss()
        done()
    }
}
