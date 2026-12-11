import SwiftUI

/// One Mac: what it is, its name, a status line that says the useful thing, and its lock, one tap away whenever the
/// Mac is online. Locking pulls the card in toward the lock and darkens it; unlocking lets the light back out.
struct MacCard: View {
    var mac: MacConnection
    var zoom: Namespace.ID
    var open: () -> Void
    var showMore: () -> Void
    @State private var locking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var locked: Bool { mac.isOnline && mac.locked == true }

    var body: some View {
        Button(action: tap) {
            HStack(alignment: .top, spacing: 14) {
                OrbitGlyph(symbol: OrbitGlyph.symbol(for: mac.record), state: orbit)
                VStack(alignment: .leading, spacing: 4) {
                    Text(mac.name)
                        .font(.headline)
                        .foregroundStyle(Theme.warmWhite)
                    StatusLines(mac: mac)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Room for the lock.
                Color.clear.frame(width: 48, height: 48)
            }
            .scaleEffect(locked && !reduceMotion ? 0.96 : 1, anchor: .trailing)
            .opacity(locked ? 0.86 : mac.isOnline || mac.isConnecting ? 1 : 0.8)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
            .overlay(alignment: .trailing) {
                // The dark spreading out of the lock.
                Circle()
                    .fill(Color.black.opacity(0.3))
                    .frame(width: 48, height: 48)
                    .scaleEffect(locked ? 16 : 0.01)
                    .padding(.trailing, 16)
                    .allowsHitTesting(false)
            }
            .clipShape(.rect(cornerRadius: Theme.cardRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cardRadius)
                    .strokeBorder(locked ? Theme.amber.opacity(0.35) : Color.white.opacity(0.06), lineWidth: 1)
            }
            .contentShape(.rect(cornerRadius: Theme.cardRadius))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityHint(mac.isOnline ? "Opens its screen." : "Shows what's known about it, and Try Again.")
        .accessibilityAction(named: "More") { showMore() }
        .overlay(alignment: .trailing) {
            if mac.isOnline, mac.locked != nil {
                lockButton.padding(.trailing, 16)
            }
        }
        .matchedTransitionSource(id: mac.id, in: zoom)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.6, bounce: 0.12), value: locked)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.7), trigger: locked)
        .contextMenu {
            if mac.isOnline { Button("Open Screen", systemImage: "display", action: open) }
            Button("More…", systemImage: "ellipsis.circle", action: showMore)
        }
    }

    private var orbit: OrbitGlyph.State {
        mac.isOnline ? .online : mac.isConnecting ? .connecting : .offline
    }

    /// Online, the screen; otherwise its More sheet, which says what's wrong and has Try Again.
    private func tap() {
        if mac.isOnline { open() } else { showMore() }
    }

    private var lockButton: some View {
        Button {
            locking = true
            Task {
                await mac.setLocked(!locked)
                locking = false
            }
        } label: {
            ZStack {
                if locking {
                    ProgressView()
                } else {
                    Image(systemName: locked ? "lock.fill" : "lock.open")
                        .font(.title3.weight(.medium))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 30, height: 30)
        }
        .buttonBorderShape(.circle)
        .modifier(LockStyle(locked: locked))
        .controlSize(.large)
        .disabled(locking)
        .accessibilityLabel(locked ? "Unlock \(mac.name)" : "Lock \(mac.name)")
        .accessibilityHint(locked ? "Shows the Mac's displays again." : "Blacks out the Mac's displays.")
    }
}

/// Locked: on amber glass, filled. Unlocked: on clear glass.
private struct LockStyle: ViewModifier {
    var locked: Bool

    func body(content: Content) -> some View {
        if locked {
            content.buttonStyle(.glassProminent).tint(Theme.amber).foregroundStyle(Color.black)
        } else {
            content.buttonStyle(.glass)
        }
    }
}

/// A card dims a little under the finger.
private struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.04 : 0)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
    }
}

/// What a Mac is up to, in words: how it's reached and how fast, then the most useful fact (locked, the lid and
/// staying awake, the battery). Not colour alone: the dot always comes with its word.
struct StatusLines: View {
    var mac: MacConnection

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(first)
            }
            ForEach(Self.details(mac), id: \.self) { Text($0) }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var dotColor: Color {
        if mac.isOnline { return mac.locked == true ? Color.orange : Theme.amber }
        return mac.isConnecting ? Theme.coolLight : Color.gray
    }

    private var first: String {
        if mac.isOnline {
            var parts = [mac.locked == true ? "Locked" : "Online", Self.path(mac.host)]
            if let rtt = mac.roundTripMs { parts.append("\(rtt) ms") }
            return parts.joined(separator: " · ")
        }
        return mac.isConnecting ? "Connecting…" : "Offline"
    }

    static func path(_ host: String?) -> String {
        guard let host else { return "" }
        if host == "127.0.0.1" || host == "localhost" { return "This Mac" }
        if host.hasSuffix(".ts.net") || host.hasPrefix("100.") || !host.contains(".") { return "Tailscale" }
        return "Local network"
    }

    static func details(_ mac: MacConnection) -> [String] {
        guard mac.isOnline, let hub = mac.hub else {
            // A Mac that turned the phone away isn't asleep: it says why (More has the next step).
            if mac.offlineReason != nil { return [mac.refusal?.summary ?? "Asleep, or off Tailscale"] }
            return []
        }
        var lines: [String] = []
        if hub.privacyScreen == true { lines.append("Its screen is black at the Mac") }
        var facts: [String] = []
        if let lid = hub.lidClosed {
            if lid {
                facts.append(hub.stayAwake?.active == true ? "Lid closed · awake" : "Lid closed")
            } else {
                facts.append("Lid open")
            }
        }
        if let battery = hub.power?.batteryPercent {
            facts.append(hub.power?.charging == true ? "Charging \(battery)%" : "Battery \(battery)%")
        }
        if !facts.isEmpty { lines.append(facts.joined(separator: " · ")) }
        if !hub.screenRecording || !hub.accessibility { lines.append("Needs a permission on the Mac") }
        return lines
    }
}
