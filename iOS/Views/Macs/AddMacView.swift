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
        let result = await fleet.add(host: host)
        problem = result.added ? nil : result.message
        if result.added {
            fleet.toast = ToastEvent(message: result.message, level: "info")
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
            case .answersAs(let name):
                // Another address answering with a listed Mac's id: that Mac stays as it is.
                Text("Answers as \(name)").foregroundStyle(.orange).lineLimit(2).multilineTextAlignment(.trailing)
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

/// A pairing link from a Mac's menu bar, for a Mac that doesn't link devices by itself: pasted here, or opened from
/// outside the app. It shows the Mac's name and addresses, never the token, and adds nothing until Link; a Mac already
/// in the list changes only after a second yes that names it.
struct PairingSheet: View {
    /// A link opened from outside the app.
    var link: URL? = nil
    /// Once it's linked: closes what opened this too (Add a Mac).
    var done: () -> Void = {}
    @Environment(Fleet.self) private var fleet
    @Environment(\.dismiss) private var dismiss
    @State private var pasted: String?
    @State private var pairing = false
    /// A link for a Mac already in the list, waiting for the person's yes.
    @State private var confirming: Fleet.PairingPlan?

    private var url: URL? {
        guard let pasted else { return link }
        return URL(string: pasted.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private var settings: HubSettings? { url.flatMap(HubSettings.fromPairingLink) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let settings {
                        LabeledContent("Mac", value: settings.macName)
                        LabeledContent("Addresses", value: settings.hosts.joined(separator: ", "))
                    } else if url != nil || pasted != nil {
                        Text("That isn't a complete pairing link.")
                            .foregroundStyle(.orange)
                    }
                    PasteButton(payloadType: String.self) { strings in
                        pasted = strings.first ?? ""
                    }
                } footer: {
                    Text(link != nil && pasted == nil
                         ? "A pairing link was opened from outside Blackhole. Link adds this Mac with the link's token; nothing changes until then."
                         : "On the Mac, open Blackhole in the menu bar and choose Copy Pairing Link. With Universal Clipboard, paste it here.")
                }
            }
            .navigationTitle("Pairing Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if pairing {
                        ProgressView()
                    } else {
                        Button("Link", systemImage: "link") { Task { await pair() } }
                            .disabled(settings == nil)
                    }
                }
            }
            .confirmationDialog(replacing.map { "Use This Link for \($0.name)?" } ?? "",
                                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { plan in
                Button("Use This Link", role: .destructive) { finish(plan) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                if let replacing {
                    Text("\(replacing.name) is already in your Macs. This link would replace the pairing token this iPhone holds for it and try \(replacing.host) first. Only go on if you copied this link from \(replacing.name) yourself.")
                }
            }
        }
    }

    private var replacing: (name: String, host: String)? {
        if case .replace(_, let name, _, let host) = confirming { (name, host) } else { nil }
    }

    private func pair() async {
        guard let settings else { return }
        pairing = true
        defer { pairing = false }
        let plan = await fleet.review(settings)
        if case .replace = plan {
            confirming = plan
        } else {
            finish(plan)
        }
    }

    private func finish(_ plan: Fleet.PairingPlan) {
        guard let settings else { return }
        let outcome = fleet.accept(settings, plan)
        fleet.toast = outcome
        guard outcome.level != "error" else { return }
        dismiss()
        done()
    }
}
