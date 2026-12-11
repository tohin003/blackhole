import SwiftUI
import UIKit

/// One Mac key as drawn: its code, how it's printed, and its width in keys. A nil code is a gap.
struct KeySpec: Identifiable {
    var id: String
    var code: UInt16?
    var key: MacKey

    init(_ code: UInt16, _ character: String, width: Double = 1) {
        id = "\(code)"
        self.code = code
        key = MacKey(symbol: "", name: "", character: character, width: width, spoken: KeyCode.spokenLabel(code))
    }

    init(_ code: UInt16, name: String, symbol: String = "", width: Double = 1, spoken: String? = nil) {
        id = "\(code)"
        self.code = code
        key = MacKey(symbol: symbol, name: name, width: width, spoken: spoken ?? KeyCode.spokenLabel(code))
    }

    static func gap(_ width: Double, _ id: String) -> KeySpec {
        var spec = KeySpec(0, name: "", width: width)
        spec.id = "gap-\(id)"
        spec.code = nil
        return spec
    }
}

/// The Mac keys the iPhone's keyboard doesn't have, as rows; a row is one or more blocks side by side (the home keys
/// and the arrows). Letters, digits and punctuation are never drawn: they come from the iPhone's own keyboard.
enum MacKeyRows {
    /// On the iPhone's keyboard: esc, tab, return, the modifiers and the arrows.
    static let strip: [[[KeySpec]]] = [[[
        KeySpec(KeyCode.escape, name: "esc"), KeySpec(KeyCode.tab, name: "tab", symbol: "⇥", width: 1.15),
        KeySpec(KeyCode.returnKey, name: "return", symbol: "↩\u{FE0E}", width: 1.45),
        KeySpec(KeyCode.control, name: "control", symbol: "⌃", width: 1.3),
        KeySpec(KeyCode.option, name: "option", symbol: "⌥", width: 1.3),
        KeySpec(KeyCode.command, name: "command", symbol: "⌘", width: 1.45),
        KeySpec(KeyCode.shift, name: "shift", symbol: "⇧", width: 1.3),
        KeySpec(KeyCode.function, name: "fn", spoken: "function"),
        left, up, down, right,
    ]]]

    /// F1 to F20: four rows upright, two on its side.
    static func function(landscape: Bool) -> [[[KeySpec]]] {
        let rows = landscape ? [1...10, 11...20] : [1...5, 6...10, 11...15, 16...20]
        return rows.map { [$0.map { KeySpec(KeyCode.function($0), name: "F\($0)") }] }
    }

    /// The home keys beside the arrows, as on a full Mac keyboard.
    static let navigation: [[[KeySpec]]] = [
        [[KeySpec(KeyCode.help, name: "help"), KeySpec(KeyCode.home, name: "home"), KeySpec(KeyCode.pageUp, name: "page up")],
         [.gap(1, "up-a"), up, .gap(1, "up-b")]],
        [[KeySpec(KeyCode.forwardDelete, name: "del", symbol: "⌦", spoken: "forward delete"),
          KeySpec(KeyCode.end, name: "end"), KeySpec(KeyCode.pageDown, name: "page down")],
         [left, down, right]],
        [[KeySpec(KeyCode.returnKey, name: "return", symbol: "↩\u{FE0E}", width: 3)], [.gap(3, "return")]],
    ]

    /// The numeric keypad: as on the Mac upright, in four wider rows on its side.
    static func keypad(landscape: Bool) -> [[[KeySpec]]] {
        let clear = KeySpec(KeyCode.keypadClear, name: "clear"), equals = KeySpec(KeyCode.keypadEquals, "=")
        let divide = KeySpec(KeyCode.keypadDivide, "/"), multiply = KeySpec(KeyCode.keypadMultiply, "*")
        let minus = KeySpec(KeyCode.keypadMinus, "-"), plus = KeySpec(KeyCode.keypadPlus, "+")
        let decimal = KeySpec(KeyCode.keypadDecimal, ".")
        let enter = KeySpec(KeyCode.keypadEnter, name: "enter", symbol: "⌤", width: landscape ? 2 : 1)
        let digits = [KeyCode.keypad0, KeyCode.keypad1, KeyCode.keypad2, KeyCode.keypad3, KeyCode.keypad4, KeyCode.keypad5,
                      KeyCode.keypad6, KeyCode.keypad7, KeyCode.keypad8, KeyCode.keypad9]
            .enumerated().map { KeySpec($1, "\($0)", width: $0 == 0 ? 2 : 1) }
        let rows: [[KeySpec]] = landscape
            ? [[digits[7], digits[8], digits[9], divide, clear],
               [digits[4], digits[5], digits[6], multiply, equals],
               [digits[1], digits[2], digits[3], minus, plus],
               [digits[0], decimal, enter]]
            : [[clear, equals, divide, multiply],
               [digits[7], digits[8], digits[9], minus],
               [digits[4], digits[5], digits[6], plus],
               [digits[1], digits[2], digits[3], enter],
               [digits[0], decimal, .gap(1, "pad")]]
        return rows.map { [$0] }
    }

    private static let left = KeySpec(KeyCode.left, "◀")
    private static let right = KeySpec(KeyCode.right, "▶")
    private static let up = KeySpec(KeyCode.up, "▲")
    private static let down = KeySpec(KeyCode.down, "▼")
}

/// Drawn Mac keys, multi-touch: each finger holds its own key, down as it lands and up as it lifts, so ⌘ held with one
/// finger and F3 tapped with another is ⌘F3. A key keeps the finger that landed on it, as a real key does. Each key is
/// also its own VoiceOver button.
struct DrawnKeyboard: View {
    var rows: [[[KeySpec]]]
    /// What a finger does: `press` as it lands, `release` as it lifts (`MacKeyboard`, or the recorder's).
    var keyboard: MacKeyboard
    var rowHeight = 40.0
    /// A one-wide key's width; nil: the keys share the width they're given.
    var unit: Double?
    @State private var frames: [UInt16: CGRect] = [:]

    private static let spacing = 5.0
    private static let blockGap = 12.0

    /// Each block's width in keys: the widest of its rows.
    private var widths: [Double] {
        let blocks = rows.first?.count ?? 1
        return (0..<blocks).map { block in rows.map { $0[block].reduce(0) { $0 + $1.key.width } }.max() ?? 1 }
    }

    private var height: Double { Double(rows.count) * (rowHeight + Self.spacing) - Self.spacing }

    var body: some View {
        if let unit {
            keys(unit: unit)
                .frame(width: width(unit: unit), height: height)
        } else {
            GeometryReader { geometry in
                // A key is `unit` per width less the space after it, so rows of the same width line up at both ends.
                let blocks = Double(widths.count)
                keys(unit: (geometry.size.width + blocks * Self.spacing - (blocks - 1) * Self.blockGap)
                     / widths.reduce(0, +))
                    .frame(width: geometry.size.width)
            }
            .frame(height: height)
        }
    }

    private func width(unit: Double) -> Double {
        let blocks = Double(widths.count)
        return unit * widths.reduce(0, +) - blocks * Self.spacing + (blocks - 1) * Self.blockGap
    }

    private func keys(unit: Double) -> some View {
        VStack(spacing: Self.spacing) {
            ForEach(rows.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: Self.blockGap) {
                    ForEach(rows[index].indices, id: \.self) { block in
                        HStack(spacing: Self.spacing) {
                            ForEach(rows[index][block]) { spec in key(spec, unit: unit) }
                        }
                        .frame(width: widths[block] * unit - Self.spacing, alignment: widths.count > 1 ? .leading : .center)
                    }
                }
            }
        }
        .coordinateSpace(.named("keys"))
        .onPreferenceChange(KeyFramesKey.self) { frames = $0 }
        .overlay {
            MultiTouchKeys(frames: frames, press: keyboard.press, release: { keyboard.release($0, latching: $1) })
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func key(_ spec: KeySpec, unit: Double) -> some View {
        if let code = spec.code {
            let latch = keyboard.latches[code]
            KeyCapLabel(key: spec.key, isOn: keyboard.isDown(code), height: rowHeight, unit: unit,
                        inset: Self.spacing, locked: latch == .locked)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: KeyFramesKey.self, value: [code: proxy.frame(in: .named("keys"))])
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(spec.key.accessibilityName)
                .accessibilityValue(latch == .locked ? "locked" : latch == .sticky ? "held for the next key"
                                    : keyboard.isDown(code) ? "down" : "")
                .accessibilityHint(KeyCode.isModifier(code) ? "Tap for the next key; tap twice to keep it down." : "")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { keyboard.tap(code) }
        } else {
            Color.clear.frame(width: unit * spec.key.width - Self.spacing, height: rowHeight).accessibilityHidden(true)
        }
    }
}

private struct KeyFramesKey: PreferenceKey {
    static let defaultValue: [UInt16: CGRect] = [:]
    static func reduce(value: inout [UInt16: CGRect], nextValue: () -> [UInt16: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The touches over the drawn keys: which key each finger landed on, and when it lifts. A touch the system takes back
/// (the strip scrolling under it) lets its key up without latching it.
private struct MultiTouchKeys: UIViewRepresentable {
    var frames: [UInt16: CGRect]
    var press: (UInt16) -> Void
    var release: (UInt16, Bool) -> Void

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.frames = frames
        view.press = press
        view.release = release
    }

    final class TouchView: UIView {
        var frames: [UInt16: CGRect] = [:]
        var press: (UInt16) -> Void = { _ in }
        var release: (UInt16, Bool) -> Void = { _, _ in }
        private var held: [ObjectIdentifier: UInt16] = [:]
        private let haptic = UIImpactFeedbackGenerator(style: .light)

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            for touch in touches {
                guard let code = key(at: touch.location(in: self)) else { continue }
                held[ObjectIdentifier(touch)] = code
                haptic.impactOccurred(intensity: 0.6)
                press(code)
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, latching: true) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, latching: false) }

        private func lift(_ touches: Set<UITouch>, latching: Bool) {
            for touch in touches {
                if let code = held.removeValue(forKey: ObjectIdentifier(touch)) { release(code, latching) }
            }
        }

        /// The key under a point; between keys, the nearest one a few points away.
        private func key(at point: CGPoint) -> UInt16? {
            if let hit = frames.first(where: { $0.value.contains(point) }) { return hit.key }
            return frames.filter { $0.value.insetBy(dx: -4, dy: -4).contains(point) }
                .min { distance($0.value, point) < distance($1.value, point) }?.key
        }

        private func distance(_ rect: CGRect, _ point: CGPoint) -> CGFloat {
            hypot(rect.midX - point.x, rect.midY - point.y)
        }
    }
}
