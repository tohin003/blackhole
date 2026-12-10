import CoreGraphics
import Foundation

/// The keys each phone holds down on the Mac (a `keyDown` with no `keyUp` yet), and the events pressing and letting
/// go of them make. A key is down on the Mac while any phone holds it, so it goes down once and comes up once, when
/// the last phone holding it lets go or leaves; a `keyUp` from a phone that doesn't hold the key does nothing. A
/// phone's modifiers go on everything that phone sends; a modifier's own event says what every phone holds, as the
/// one keyboard a hardware Mac has would.
struct HeldKeys: Equatable {
    /// Each phone's keys, in the order they went down.
    private(set) var held: [UUID: [CGKeyCode]] = [:]

    /// The modifier keys (`kVK_*`) and their flags: the modifier, and which side it's on (IOLLEvent.h's
    /// `NX_DEVICE*KEYMASK`). Fn and Caps Lock have no side.
    static let modifiers: [CGKeyCode: CGEventFlags] = [
        55: [.maskCommand, CGEventFlags(rawValue: 0x08)], 54: [.maskCommand, CGEventFlags(rawValue: 0x10)],
        56: [.maskShift, CGEventFlags(rawValue: 0x02)], 60: [.maskShift, CGEventFlags(rawValue: 0x04)],
        58: [.maskAlternate, CGEventFlags(rawValue: 0x20)], 61: [.maskAlternate, CGEventFlags(rawValue: 0x40)],
        59: [.maskControl, CGEventFlags(rawValue: 0x01)], 62: [.maskControl, CGEventFlags(rawValue: 0x2000)],
        63: .maskSecondaryFn, 57: .maskAlphaShift,
    ]

    static func isModifier(_ code: CGKeyCode) -> Bool { modifiers[code] != nil }

    /// The modifiers a phone holds, for everything else it sends.
    func flags(of phone: UUID) -> CGEventFlags {
        Self.flags(held[phone] ?? [])
    }

    private static func flags<Codes: Sequence<CGKeyCode>>(_ codes: Codes) -> CGEventFlags {
        codes.reduce(into: CGEventFlags()) { $0.formUnion(modifiers[$1] ?? []) }
    }

    private var everyonesFlags: CGEventFlags { Self.flags(held.values.joined()) }

    private func isDown(_ code: CGKeyCode) -> Bool { held.values.contains { $0.contains(code) } }

    private func keyFlags(_ code: CGKeyCode, _ phone: UUID) -> CGEventFlags {
        flags(of: phone).union(InputInjector.ownFlags(code))
    }

    /// A phone's `keyDown`. A key it already holds repeats (a modifier doesn't); a repeat of a key it doesn't hold
    /// does nothing, so a key never goes down without a press.
    mutating func down(_ code: CGKeyCode, by phone: UUID, isRepeat: Bool) -> [InputEvent] {
        let mine = held[phone]?.contains(code) == true
        if Self.isModifier(code) {
            guard !mine else { return [] }
            let wasDown = isDown(code)
            held[phone, default: []].append(code)
            return wasDown ? [] : [.modifier(code, flags: everyonesFlags)]
        }
        if mine { return [.key(code, down: true, isRepeat: true, flags: keyFlags(code, phone))] }
        guard !isRepeat else { return [] }
        let wasDown = isDown(code)
        held[phone, default: []].append(code)
        return [.key(code, down: true, isRepeat: wasDown, flags: keyFlags(code, phone))]
    }

    /// A phone's `keyUp`: the key comes up on the Mac when no other phone holds it.
    mutating func up(_ code: CGKeyCode, by phone: UUID) -> [InputEvent] {
        guard var codes = held[phone], let index = codes.firstIndex(of: code) else { return [] }
        codes.remove(at: index)
        held[phone] = codes.isEmpty ? nil : codes
        guard !isDown(code) else { return [] }
        if Self.isModifier(code) { return [.modifier(code, flags: everyonesFlags)] }
        return [.key(code, down: false, isRepeat: false, flags: keyFlags(code, phone))]
    }

    /// The phone went: each key it holds comes up once, the others before the modifiers, newest first.
    mutating func left(_ phone: UUID) -> [InputEvent] {
        let codes = Array((held[phone] ?? []).reversed())
        let order = codes.filter { !Self.isModifier($0) } + codes.filter(Self.isModifier)
        return order.flatMap { up($0, by: phone) }
    }
}
