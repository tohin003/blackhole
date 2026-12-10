import SwiftUI

/// Blackhole's look: dark only. Black space, starlight white for text and the tint (the asset catalog's accent), the
/// amber of the mark's photon ring for what is on (online, locked), and a cool blue-white kept for the light the
/// black hole bends.
enum Theme {
    static let cardRadius = 24.0

    /// The near-black field the mark sits on (`#19181B` to `#080809`).
    static let space = Color(red: 0.031, green: 0.031, blue: 0.035)
    static let card = Color(red: 0.098, green: 0.094, blue: 0.106)
    /// The mark's light: warm white on the approaching side, amber on the ring.
    static let warmWhite = Color(red: 1, green: 0.957, blue: 0.878)
    static let amber = Color(red: 1, green: 0.706, blue: 0.353)
    static let amberDeep = Color(red: 0.784, green: 0.553, blue: 0.278)
    /// Starlight as lensing shows it, used sparingly.
    static let coolLight = Color(red: 0.82, green: 0.89, blue: 1)

    /// Text and symbols on the accent: graphite on the accent in dark mode, white on its deeper tone in light mode.
    static let onAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.12, green: 0.11, blue: 0.094, alpha: 1) : .white
    })
}
