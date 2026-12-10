import Foundation

/// macOS virtual key codes (`kVK_*` in Carbon's Events.h): a key's position on an ANSI keyboard, the same whatever
/// layout the Mac types with. What `keyDown` and `keyUp` carry.
nonisolated enum KeyCode {
    static let a: UInt16 = 0x00, s: UInt16 = 0x01, d: UInt16 = 0x02, f: UInt16 = 0x03, h: UInt16 = 0x04
    static let g: UInt16 = 0x05, z: UInt16 = 0x06, x: UInt16 = 0x07, c: UInt16 = 0x08, v: UInt16 = 0x09
    static let isoSection: UInt16 = 0x0A
    static let b: UInt16 = 0x0B, q: UInt16 = 0x0C, w: UInt16 = 0x0D, e: UInt16 = 0x0E, r: UInt16 = 0x0F
    static let y: UInt16 = 0x10, t: UInt16 = 0x11
    static let one: UInt16 = 0x12, two: UInt16 = 0x13, three: UInt16 = 0x14, four: UInt16 = 0x15, six: UInt16 = 0x16
    static let five: UInt16 = 0x17, equal: UInt16 = 0x18, nine: UInt16 = 0x19, seven: UInt16 = 0x1A
    static let minus: UInt16 = 0x1B, eight: UInt16 = 0x1C, zero: UInt16 = 0x1D, rightBracket: UInt16 = 0x1E
    static let o: UInt16 = 0x1F, u: UInt16 = 0x20, leftBracket: UInt16 = 0x21, i: UInt16 = 0x22, p: UInt16 = 0x23
    static let returnKey: UInt16 = 0x24, l: UInt16 = 0x25, j: UInt16 = 0x26, quote: UInt16 = 0x27, k: UInt16 = 0x28
    static let semicolon: UInt16 = 0x29, backslash: UInt16 = 0x2A, comma: UInt16 = 0x2B, slash: UInt16 = 0x2C
    static let n: UInt16 = 0x2D, m: UInt16 = 0x2E, period: UInt16 = 0x2F
    static let tab: UInt16 = 0x30, space: UInt16 = 0x31, grave: UInt16 = 0x32, delete: UInt16 = 0x33
    static let escape: UInt16 = 0x35
    static let rightCommand: UInt16 = 0x36, command: UInt16 = 0x37, shift: UInt16 = 0x38, capsLock: UInt16 = 0x39
    static let option: UInt16 = 0x3A, control: UInt16 = 0x3B, rightShift: UInt16 = 0x3C, rightOption: UInt16 = 0x3D
    static let rightControl: UInt16 = 0x3E, function: UInt16 = 0x3F
    static let keypadDecimal: UInt16 = 0x41, keypadMultiply: UInt16 = 0x43, keypadPlus: UInt16 = 0x45
    static let keypadClear: UInt16 = 0x47, keypadDivide: UInt16 = 0x4B, keypadEnter: UInt16 = 0x4C
    static let keypadMinus: UInt16 = 0x4E, keypadEquals: UInt16 = 0x51
    static let keypad0: UInt16 = 0x52, keypad1: UInt16 = 0x53, keypad2: UInt16 = 0x54, keypad3: UInt16 = 0x55
    static let keypad4: UInt16 = 0x56, keypad5: UInt16 = 0x57, keypad6: UInt16 = 0x58, keypad7: UInt16 = 0x59
    static let keypad8: UInt16 = 0x5B, keypad9: UInt16 = 0x5C
    static let jisYen: UInt16 = 0x5D, jisUnderscore: UInt16 = 0x5E, jisKeypadComma: UInt16 = 0x5F
    static let jisEisu: UInt16 = 0x66, jisKana: UInt16 = 0x68
    static let help: UInt16 = 0x72, home: UInt16 = 0x73, pageUp: UInt16 = 0x74, forwardDelete: UInt16 = 0x75
    static let end: UInt16 = 0x77, pageDown: UInt16 = 0x79
    static let left: UInt16 = 0x7B, right: UInt16 = 0x7C, down: UInt16 = 0x7D, up: UInt16 = 0x7E

    /// F1 to F20, in order. The codes aren't in order on the Mac.
    static let functionKeys: [UInt16] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
                                         0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A]

    /// F`n`, 1 to 20.
    static func function(_ n: Int) -> UInt16 { functionKeys[n - 1] }

    static let modifiers: Set<UInt16> = [command, rightCommand, shift, rightShift, option, rightOption, control,
                                         rightControl, function, capsLock]

    static func isModifier(_ code: UInt16) -> Bool { modifiers.contains(code) }

    /// The letters and digits by the character they type on a US keyboard, and the punctuation with whether it needs
    /// shift there: what a character typed on the iPhone's keyboard is, as a key, while a Mac modifier is held.
    static func forCharacter(_ character: Character) -> (code: UInt16, shift: Bool)? {
        let lower = Character(character.lowercased())
        if let code = plain[lower] { return (code, character.isUppercase) }
        if let code = shifted[character] { return (code, true) }
        return nil
    }

    private static let plain: [Character: UInt16] = [
        "a": a, "b": b, "c": c, "d": d, "e": e, "f": f, "g": g, "h": h, "i": i, "j": j, "k": k, "l": l, "m": m,
        "n": n, "o": o, "p": p, "q": q, "r": r, "s": s, "t": t, "u": u, "v": v, "w": w, "x": x, "y": y, "z": z,
        "1": one, "2": two, "3": three, "4": four, "5": five, "6": six, "7": seven, "8": eight, "9": nine, "0": zero,
        "-": minus, "=": equal, "[": leftBracket, "]": rightBracket, "\\": backslash, ";": semicolon, "'": quote,
        ",": comma, ".": period, "/": slash, "`": grave, " ": space, "\n": returnKey, "\t": tab,
    ]

    private static let shifted: [Character: UInt16] = [
        "!": one, "@": two, "#": three, "$": four, "%": five, "^": six, "&": seven, "*": eight, "(": nine, ")": zero,
        "_": minus, "+": equal, "{": leftBracket, "}": rightBracket, "|": backslash, ":": semicolon, "\"": quote,
        "<": comma, ">": period, "?": slash, "~": grave,
    ]

    /// How a key is written in a shortcut ("⌘", "⇧", "A", "F5", "Space").
    static func label(_ code: UInt16) -> String {
        if let index = functionKeys.firstIndex(of: code) { return "F\(index + 1)" }
        switch code {
        case command, rightCommand: return "⌘"
        case shift, rightShift: return "⇧"
        case option, rightOption: return "⌥"
        case control, rightControl: return "⌃"
        case function: return "fn"
        case capsLock: return "⇪"
        case returnKey: return "↩"
        case keypadEnter: return "⌤"
        case tab: return "⇥"
        case space: return "Space"
        case delete: return "⌫"
        case forwardDelete: return "⌦"
        case escape: return "esc"
        case left: return "←"
        case right: return "→"
        case up: return "↑"
        case down: return "↓"
        case home: return "↖"
        case end: return "↘"
        case pageUp: return "⇞"
        case pageDown: return "⇟"
        case help: return "help"
        case keypadClear: return "clear"
        default:
            if let character = plain.first(where: { $0.value == code })?.key { return String(character).uppercased() }
            if let keypad = keypadLabels[code] { return keypad }
            return "key \(code)"
        }
    }

    /// What VoiceOver says for a key in a shortcut.
    static func spokenLabel(_ code: UInt16) -> String {
        if let index = functionKeys.firstIndex(of: code) { return "F\(index + 1)" }
        switch code {
        case command, rightCommand: return "command"
        case shift, rightShift: return "shift"
        case option, rightOption: return "option"
        case control, rightControl: return "control"
        case function: return "function"
        case capsLock: return "caps lock"
        case returnKey: return "return"
        case keypadEnter: return "enter"
        case tab: return "tab"
        case delete: return "delete"
        case forwardDelete: return "forward delete"
        case escape: return "escape"
        case left: return "left arrow"
        case right: return "right arrow"
        case up: return "up arrow"
        case down: return "down arrow"
        case home: return "home"
        case end: return "end"
        case pageUp: return "page up"
        case pageDown: return "page down"
        case grave: return "grave accent"
        case comma: return "comma"
        case period: return "period"
        case slash: return "slash"
        default: return label(code)
        }
    }

    private static let keypadLabels: [UInt16: String] = [
        keypad0: "0", keypad1: "1", keypad2: "2", keypad3: "3", keypad4: "4", keypad5: "5", keypad6: "6",
        keypad7: "7", keypad8: "8", keypad9: "9", keypadDecimal: ".", keypadMultiply: "*", keypadPlus: "+",
        keypadMinus: "-", keypadDivide: "/", keypadEquals: "=",
    ]

    /// Modifiers first, in the Mac's order (⌃ ⌥ ⇧ ⌘), then the rest as given: how a shortcut is written and sent.
    static func ordered(_ codes: [UInt16]) -> [UInt16] {
        let rank: [UInt16: Int] = [function: 0, control: 1, rightControl: 1, option: 2, rightOption: 2, shift: 3,
                                   rightShift: 3, command: 4, rightCommand: 4, capsLock: 5]
        let modifiers = codes.filter(isModifier).sorted { rank[$0, default: 9] < rank[$1, default: 9] }
        return modifiers + codes.filter { !isModifier($0) }
    }
}

/// A hardware keyboard on the iPhone: UIKit's HID usage codes (`UIKeyboardHIDUsage`, page 7) as Mac key codes.
nonisolated enum HIDKeys {
    static func macCode(_ usage: Int) -> UInt16? {
        if (0x04...0x1D).contains(usage) { return letters[usage - 0x04] }
        if (0x1E...0x27).contains(usage) { return digits[usage - 0x1E] }
        if (0x3A...0x45).contains(usage) { return KeyCode.function(usage - 0x3A + 1) }
        if (0x68...0x6F).contains(usage) { return KeyCode.function(usage - 0x68 + 13) }
        return others[usage]
    }

    /// The media keys some hardware keyboards have, as the Mac's system keys.
    static func systemKey(_ usage: Int) -> SystemKey? {
        switch usage {
        case 0x7F: .mute
        case 0x80: .volumeUp
        case 0x81: .volumeDown
        default: nil
        }
    }

    private static let letters: [UInt16] = [
        KeyCode.a, KeyCode.b, KeyCode.c, KeyCode.d, KeyCode.e, KeyCode.f, KeyCode.g, KeyCode.h, KeyCode.i, KeyCode.j,
        KeyCode.k, KeyCode.l, KeyCode.m, KeyCode.n, KeyCode.o, KeyCode.p, KeyCode.q, KeyCode.r, KeyCode.s, KeyCode.t,
        KeyCode.u, KeyCode.v, KeyCode.w, KeyCode.x, KeyCode.y, KeyCode.z,
    ]

    /// 1 to 9, then 0, as HID numbers them.
    private static let digits: [UInt16] = [
        KeyCode.one, KeyCode.two, KeyCode.three, KeyCode.four, KeyCode.five, KeyCode.six, KeyCode.seven,
        KeyCode.eight, KeyCode.nine, KeyCode.zero,
    ]

    static let others: [Int: UInt16] = [
        0x28: KeyCode.returnKey, 0x29: KeyCode.escape, 0x2A: KeyCode.delete, 0x2B: KeyCode.tab, 0x2C: KeyCode.space,
        0x2D: KeyCode.minus, 0x2E: KeyCode.equal, 0x2F: KeyCode.leftBracket, 0x30: KeyCode.rightBracket,
        0x31: KeyCode.backslash, 0x32: KeyCode.backslash, 0x33: KeyCode.semicolon, 0x34: KeyCode.quote,
        0x35: KeyCode.grave, 0x36: KeyCode.comma, 0x37: KeyCode.period, 0x38: KeyCode.slash,
        0x39: KeyCode.capsLock,
        0x49: KeyCode.help, 0x4A: KeyCode.home, 0x4B: KeyCode.pageUp, 0x4C: KeyCode.forwardDelete,
        0x4D: KeyCode.end, 0x4E: KeyCode.pageDown,
        0x4F: KeyCode.right, 0x50: KeyCode.left, 0x51: KeyCode.down, 0x52: KeyCode.up,
        0x53: KeyCode.keypadClear, 0x54: KeyCode.keypadDivide, 0x55: KeyCode.keypadMultiply,
        0x56: KeyCode.keypadMinus, 0x57: KeyCode.keypadPlus, 0x58: KeyCode.keypadEnter,
        0x59: KeyCode.keypad1, 0x5A: KeyCode.keypad2, 0x5B: KeyCode.keypad3, 0x5C: KeyCode.keypad4,
        0x5D: KeyCode.keypad5, 0x5E: KeyCode.keypad6, 0x5F: KeyCode.keypad7, 0x60: KeyCode.keypad8,
        0x61: KeyCode.keypad9, 0x62: KeyCode.keypad0, 0x63: KeyCode.keypadDecimal,
        0x64: KeyCode.isoSection, 0x67: KeyCode.keypadEquals, 0x85: KeyCode.jisKeypadComma,
        0x87: KeyCode.jisUnderscore, 0x89: KeyCode.jisYen, 0x90: KeyCode.jisKana, 0x91: KeyCode.jisEisu,
        0xE0: KeyCode.control, 0xE1: KeyCode.shift, 0xE2: KeyCode.option, 0xE3: KeyCode.command,
        0xE4: KeyCode.rightControl, 0xE5: KeyCode.rightShift, 0xE6: KeyCode.rightOption, 0xE7: KeyCode.rightCommand,
    ]
}

/// The Mac's media and system keys, by their wire names (`systemKey`).
nonisolated enum SystemKey: String, CaseIterable {
    case brightnessDown, brightnessUp, keyboardBrightnessDown, keyboardBrightnessUp, missionControl, launchpad
    case previous, playPause, next, mute, volumeDown, volumeUp, eject

    var title: String {
        switch self {
        case .brightnessDown: "Dimmer"
        case .brightnessUp: "Brighter"
        case .keyboardBrightnessDown: "Key Light Down"
        case .keyboardBrightnessUp: "Key Light Up"
        case .missionControl: "Mission Control"
        case .launchpad: "Launchpad"
        case .previous: "Previous"
        case .playPause: "Play/Pause"
        case .next: "Next"
        case .mute: "Mute"
        case .volumeDown: "Quieter"
        case .volumeUp: "Louder"
        case .eject: "Eject"
        }
    }

    var symbol: String {
        switch self {
        case .brightnessDown: "sun.min"
        case .brightnessUp: "sun.max"
        case .keyboardBrightnessDown: "light.min"
        case .keyboardBrightnessUp: "light.max"
        case .missionControl: "rectangle.3.group"
        case .launchpad: "square.grid.3x3"
        case .previous: "backward.fill"
        case .playPause: "playpause.fill"
        case .next: "forward.fill"
        case .mute: "speaker.slash.fill"
        case .volumeDown: "speaker.wave.1.fill"
        case .volumeUp: "speaker.wave.3.fill"
        case .eject: "eject.fill"
        }
    }
}
