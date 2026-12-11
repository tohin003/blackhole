import SwiftUI

/// Home: the mark in a lensed star field, the Available / All switch, and a card per Mac with its lock on it. New Macs
/// on the tailnet join by themselves: when the app comes to the front, on pull to refresh, and each minute while this
/// list is on screen.
struct MacsView: View {
    var zoom: Namespace.ID
    var open: (String) -> Void
    var show: (RootView.Sheet) -> Void
    @Environment(Fleet.self) private var fleet
    @AppStorage("macs.showAll") private var showAll = false

    private var available: [MacConnection] { fleet.macs.filter(\.isAvailable) }
    private var shown: [MacConnection] { showAll ? fleet.macs : available }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if fleet.macs.isEmpty {
                    EmptyFleetView { show(.add) }
                } else {
                    Picker("Show", selection: $showAll) {
                        Text("Available · \(available.count)").tag(false)
                        Text("All · \(fleet.macs.count)").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.large)
                    if shown.isEmpty, fleet.macs.contains(where: \.isFirstTry) {
                        connecting
                    } else if shown.isEmpty {
                        noneAvailable
                    } else {
                        ForEach(shown) { mac in
                            MacCard(mac: mac, zoom: zoom, open: { open(mac.id) }, showMore: { show(.more(mac.id)) })
                        }
                    }
                }
                SigningFooter(expiry: fleet.signingExpiry) { show(.settings) }
                    .padding(.top, 12)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .animation(.snappy, value: shown.map(\.id))
        }
        .scrollClipDisabled()
        .background(Theme.space.ignoresSafeArea())
        .navigationTitle("Macs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The hero carries the name; the bar keeps only its buttons.
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gearshape") { show(.settings) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add a Mac", systemImage: "plus") { show(.add) }
            }
        }
        .refreshable { await fleet.refresh() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                await fleet.discover()
            }
        }
    }

    /// The mark and the name, over stars its gravity bends.
    private var header: some View {
        HStack(spacing: 12) {
            BlackholeMark()
                .frame(width: 46, height: 46)
            Text("Blackhole")
                .font(.largeTitle.bold())
                .foregroundStyle(Theme.warmWhite)
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.top, 4)
        .background(alignment: .topLeading) {
            GeometryReader { row in
                let above: CGFloat = 180
                LensedStarField(centre: CGPoint(x: 16 + 23, y: above + row.size.height / 2), horizon: 46 * BlackholeMark.horizonRadius)
                    .frame(width: row.size.width + 400, height: row.size.height + above + 60)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.7),
                                                 .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .offset(x: -16, y: -above)
            }
        }
    }

    /// The app just came to the front and no Mac has answered yet, either way.
    private var connecting: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Connecting to your Macs…")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }

    private var noneAvailable: some View {
        VStack(spacing: 10) {
            Text("No Mac is answering right now")
                .font(.headline)
            Text("They may be asleep, or off Tailscale. All shows every Mac and what each last said.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Show All") { showAll = true }
                .buttonStyle(.glass)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}

/// When the app's signing ends, quietly, as an orbit that completes over the 7 days. Opens Settings.
private struct SigningFooter: View {
    var expiry: Date?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                SigningOrbit(expiry: expiry)
                VStack(alignment: .leading, spacing: 2) {
                    if let expiry {
                        Text("iPhone app signed until \(expiry.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))")
                            .foregroundStyle(expiry.timeIntervalSinceNow < 86_400 ? Color.orange : Color.secondary)
                        Text("Renews by itself when a Mac is nearby")
                            .foregroundStyle(.tertiary)
                    } else {
                        Text("This build's signing date can't be read")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Settings.")
    }
}

/// No Macs yet: curved space, what to do, and Add a Mac.
struct EmptyFleetView: View {
    var add: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 150)
            Text("No Macs Yet")
                .font(.title2.bold())
            Text("Install Blackhole on a Mac signed in to your Tailscale account. It appears here by itself, no codes.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Add a Mac", systemImage: "plus", action: add)
                .buttonStyle(.glassProminent)
                .foregroundStyle(Theme.space)
                .controlSize(.large)
                .padding(.top, 6)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 420)
        .background {
            CurvedGrid(well: UnitPoint(x: 0.5, y: 0.28))
                .padding(.horizontal, -16)
        }
    }
}
