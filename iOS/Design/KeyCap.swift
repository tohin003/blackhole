import SwiftUI

/// A Mac key as printed: its symbol in the top corner and its name along the bottom ("⌘ command", "⇥ tab", "esc"), or
/// one large character (the arrows, the keypad).
struct MacKey: Hashable {
    /// The symbol printed on the key ("⌘"), if it has one.
    var symbol: String
    /// The word printed on the key ("command"), if it has one.
    var name: String
    /// A single large character instead (the arrows, the keypad's digits).
    var character: String?
    var width: Double = 1
    /// What VoiceOver says, where the printed key doesn't say it well.
    var spoken: String?

    var accessibilityName: String {
        if let spoken { return spoken }
        switch character {
        case "▲": return "up arrow"
        case "▼": return "down arrow"
        case "◀": return "left arrow"
        case "▶": return "right arrow"
        default: return character ?? name
        }
    }
}

/// Draws a Mac key. `isOn` lights a held modifier; `locked` adds a bar under its name, so a locked one differs from a
/// sticky one by more than colour.
struct KeyCapLabel: View {
    var key: MacKey
    var isOn = false
    var height = 46.0
    /// The width of a one-wide key.
    var unit = 44.0
    /// Taken off the width: the space after the key, on a keyboard whose `unit` includes it.
    var inset = 0.0
    var locked = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if height < 36 {
                compactFace
            } else if let character = key.character {
                Text(character)
                    .font(.system(size: key.symbol.isEmpty ? 17 : 16, weight: .medium, design: .rounded))
                if !key.symbol.isEmpty {
                    Text(key.symbol)
                        .font(.system(size: 10, weight: .medium))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(5)
                }
            } else {
                if !key.symbol.isEmpty {
                    Text(key.symbol)
                        .font(.system(size: 13, weight: .regular))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 5)
                        .padding(.trailing, 6)
                }
                Text(key.name)
                    .font(.system(size: 10.5, weight: .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: key.symbol.isEmpty ? .center : .bottomLeading)
                    .padding(.bottom, key.symbol.isEmpty ? 0 : 5)
                    .padding(.leading, key.symbol.isEmpty ? 0 : 6)
            }
        }
        .overlay(alignment: .bottom) {
            if locked {
                Capsule().frame(width: min(18, unit * key.width * 0.4), height: 2.5).padding(.bottom, 2.5)
            }
        }
        .foregroundStyle(isOn ? Theme.space : Color.primary)
        .frame(width: unit * key.width - inset, height: height)
        .background(keyFill, in: .rect(cornerRadius: 8))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.6 : 0.22), radius: 0, x: 0, y: 1)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06), lineWidth: 0.5)
        }
    }

    /// A short key has no room for a symbol above its name: one line, side by side, or the symbol alone on a narrow key.
    @ViewBuilder private var compactFace: some View {
        if let character = key.character {
            HStack(spacing: 3) {
                if !key.symbol.isEmpty {
                    Text(key.symbol).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }
                Text(character).font(.system(size: 14, weight: .medium, design: .rounded))
            }
        } else {
            let named = key.symbol.isEmpty || key.width >= 1.5
            Text(named ? key.name : key.symbol)
                .font(.system(size: named ? 10.5 : 14))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 2)
        }
    }

    private var keyFill: Color {
        if isOn { return .accentColor }
        return colorScheme == .dark ? Color(white: 0.2) : .white
    }
}
