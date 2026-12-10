import SwiftUI

/// Blackhole's shared look: one tint (the asset catalog's accent), system backgrounds and text styles.
enum Theme {
    static let cardRadius = 18.0

    /// Text and symbols on the accent: graphite on the accent in dark mode, white on its deeper tone in light mode.
    static let onAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.12, green: 0.11, blue: 0.094, alpha: 1) : .white
    })
}
