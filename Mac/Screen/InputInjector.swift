import AppKit
import CoreGraphics

/// One event the hub posts on the Mac: what `InputInjector` makes of a phone's input, and what a test sees instead.
enum InputEvent: Equatable {
    /// A mouse event at a point: a move, a button going down or up, a drag. `clicks`: the click state (nil: as made).
    case mouse(CGEventType, CGPoint, CGMouseButton, clicks: Int64?, flags: CGEventFlags)
    case scroll(dx: Int32, dy: Int32, flags: CGEventFlags)
    /// A key going down (or repeating while held) or coming up.
    case key(CGKeyCode, down: Bool, isRepeat: Bool, flags: CGEventFlags)
    /// A modifier key going down or coming up; `flags` are the modifiers down after it.
    case modifier(CGKeyCode, flags: CGEventFlags)
    /// Text typed as it is (`type`), not as keys.
    case text(String, down: Bool)
    /// A media or system key (IOKit's `NX_KEYTYPE_*`) going down or coming up.
    case media(Int32, down: Bool)
    /// An app opened, as its key does (Mission Control, the apps launcher).
    case open(String)
}

/// An event, and how long the event after it waits: the gaps real hardware leaves inside one action (a click's press
/// and release). An action's last step holds nothing, so whatever comes next goes at once.
struct InputStep: Equatable {
    var event: InputEvent
    var hold: Duration = .zero
}

/// Turns the phone's taps, drags, scrolls and keys into mouse and keyboard events on the Mac: what they are
/// (`steps(for:held:)`), and the real events (`events(for:)`). `MacInput` posts them in order.
/// Needs Accessibility permission for Blackhole (System Settings › Privacy & Security › Accessibility).
enum InputInjector {
    private static let source = CGEventSource(stateID: .hidSystemState)

    /// The modifier keys. A new event starts with the modifiers the system's input state reports, not necessarily the
    /// ones the phone asked for, and a stray ⌃ would turn a click into a Control-click, which macOS treats as a
    /// right-click. So every event carries exactly the modifiers the phone sent.
    private static let modifierKeys: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand,
                                                      .maskSecondaryFn, .maskHelp, .maskNumericPad]
    /// Which side's modifier is down (IOLLEvent.h's `NX_DEVICE*KEYMASK`: 0x01 to 0x40, and 0x2000 for right control).
    static let sideBits = CGEventFlags(rawValue: 0x207F)

    /// `flags` with exactly `modifiers` as its modifier keys; its other bits (Caps Lock among them) are kept.
    static func flags(_ flags: CGEventFlags, modifiers: CGEventFlags) -> CGEventFlags {
        flags.subtracting(modifierKeys).subtracting(sideBits).union(modifiers)
    }

    /// Marks the events the hub posts, so the privacy screen lets the phone's clicks and keys through while it holds
    /// back the Mac's own mouse and keyboard.
    static let marker: Int64 = 0x4147_4855_4221

    static func mark(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: marker)
    }

    /// Whether the hub posted this event (for the phone).
    static func isOwn(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == marker
    }

    static var trusted: Bool { AXIsProcessTrusted() }

    /// A point on a display, from the phone's 0...1 coordinates, in global screen coordinates (points).
    static func point(display: CGDirectDisplayID, x: Double, y: Double) -> CGPoint {
        let bounds = CGDisplayBounds(display)
        let cx = min(max(x, 0), 1), cy = min(max(y, 0), 1)
        return CGPoint(x: bounds.minX + cx * (bounds.width - 1), y: bounds.minY + cy * (bounds.height - 1))
    }

    // MARK: What to post

    /// A click's press and release, and the double click's two clicks, are this far apart, as from a mouse.
    static let clickGap: Duration = .milliseconds(12)
    /// A named key's press and release.
    static let keyGap: Duration = .milliseconds(8)
    /// Between characters typed as text.
    static let textGap: Duration = .milliseconds(4)
    /// Between the steps of a one-shot drag.
    static let dragGap: Duration = .milliseconds(10)

    /// The steps for one input that needs nothing but the modifiers its phone holds (`held`). `type` is text and takes
    /// none of them: the phone sends a character under a modifier as a key. The live drag, held keys and media keys
    /// keep state, so `MacInput` makes theirs.
    static func steps(for input: ScreenInputParams, held: CGEventFlags) -> [InputStep] {
        let display = CGDirectDisplayID(input.displayId)
        let at = point(display: display, x: input.x ?? 0.5, y: input.y ?? 0.5)
        let flags = held.union(modifierFlags(input.modifiers ?? []))
        switch input.action {
        case .move:
            return [InputStep(event: move(to: at, flags: held))]
        case .click:
            // A quick second tap arrives as click 2, so apps see a double click just as from a mouse.
            return click(at: at, button: .left, count: min(max(input.clickCount ?? 1, 1), 3), flags: flags)
        case .doubleClick:
            return click(at: at, button: .left, count: 1, flags: flags, then: clickGap)
                + click(at: at, button: .left, count: 2, flags: flags)
        case .rightClick:
            return click(at: at, button: .right, count: 1, flags: flags)
        case .drag:
            let to = point(display: display, x: input.toX ?? input.x ?? 0.5, y: input.toY ?? input.y ?? 0.5)
            return drag(from: at, to: to, flags: flags)
        case .scroll:
            let move = input.x != nil && input.y != nil ? [InputStep(event: move(to: at, flags: held))] : []
            return move + [InputStep(event: .scroll(dx: wheel(input.dx), dy: wheel(input.dy), flags: flags))]
        case .type:
            return type(input.text ?? "")
        case .key:
            guard let name = input.key, let code = keyCode(name) else { return [] }
            return press(code, flags: flags)
        case .dragStart, .dragMove, .dragEnd, .keyDown, .keyUp, .systemKey:
            return []
        }
    }

    /// A scroll amount as the event takes it, whatever number the phone sent: converting one past Int32's range would
    /// stop the hub.
    static func wheel(_ points: Double?) -> Int32 {
        guard let points, points.isFinite else { return 0 }
        return Int32(min(max(points.rounded(), Double(Int32.min)), Double(Int32.max)))
    }

    static func move(to point: CGPoint, flags: CGEventFlags) -> InputEvent {
        .mouse(.mouseMoved, point, .left, clicks: nil, flags: flags)
    }

    /// The pointer to the point, the press, and the release `clickGap` later. `then`: how long the next event waits.
    static func click(at point: CGPoint, button: CGMouseButton, count: Int, flags: CGEventFlags,
                      then: Duration = .zero) -> [InputStep] {
        let (down, up): (CGEventType, CGEventType) = button == .right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        return [InputStep(event: move(to: point, flags: flags)),
                InputStep(event: .mouse(down, point, button, clicks: Int64(count), flags: flags), hold: clickGap),
                InputStep(event: .mouse(up, point, button, clicks: Int64(count), flags: flags), hold: then)]
    }

    static func drag(from start: CGPoint, to end: CGPoint, flags: CGEventFlags) -> [InputStep] {
        let steps = 12
        let moves = (1...steps).map { step -> InputStep in
            let t = Double(step) / Double(steps)
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            return InputStep(event: .mouse(.leftMouseDragged, p, .left, clicks: nil, flags: flags), hold: dragGap)
        }
        return [InputStep(event: move(to: start, flags: flags)),
                InputStep(event: .mouse(.leftMouseDown, start, .left, clicks: nil, flags: flags))]
            + moves + [InputStep(event: .mouse(.leftMouseUp, end, .left, clicks: nil, flags: flags))]
    }

    /// Each character as itself, whatever the keyboard layout; a new line as Return.
    static func type(_ text: String) -> [InputStep] {
        var steps: [InputStep] = []
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                steps += press(36, flags: [])
            } else {
                steps += [InputStep(event: .text(String(scalar), down: true)),
                          InputStep(event: .text(String(scalar), down: false))]
            }
            steps[steps.count - 1].hold = textGap
        }
        if !steps.isEmpty { steps[steps.count - 1].hold = .zero }
        return steps
    }

    /// A key down and, `keyGap` later, up, with the flags the key itself carries on a hardware keyboard.
    static func press(_ code: CGKeyCode, flags: CGEventFlags) -> [InputStep] {
        let flags = flags.union(ownFlags(code))
        return [InputStep(event: .key(code, down: true, isRepeat: false, flags: flags), hold: keyGap),
                InputStep(event: .key(code, down: false, isRepeat: false, flags: flags))]
    }

    /// The flags a hardware keyboard's key carries whatever is held: fn on the function and navigation keys, fn and
    /// the numeric pad on the arrows, the numeric pad on the keypad. Shortcuts such as ⌃→ (the next Space) need them.
    static func ownFlags(_ code: CGKeyCode) -> CGEventFlags {
        if (123...126).contains(code) { return [.maskSecondaryFn, .maskNumericPad] }
        if functionKeys.contains(code) || [114, 115, 116, 117, 119, 121].contains(code) { return .maskSecondaryFn }
        if keypad.values.contains(code) { return .maskNumericPad }
        return []
    }

    static func modifierFlags(_ names: [String]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for name in names {
            switch name.lowercased() {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "option", "alt": flags.insert(.maskAlternate)
            case "control", "ctrl": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            case "capslock": flags.insert(.maskAlphaShift)
            default: break
            }
        }
        return flags
    }

    /// F1 to F20 (`kVK_F*`), in order.
    static let functionKeys: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113,
                                            106, 64, 79, 80, 90]

    /// The numeric pad (`kVK_ANSI_Keypad*`), by name.
    static let keypad: [String: CGKeyCode] = [
        "keypad0": 82, "keypad1": 83, "keypad2": 84, "keypad3": 85, "keypad4": 86, "keypad5": 87, "keypad6": 88,
        "keypad7": 89, "keypad8": 91, "keypad9": 92, "keypaddecimal": 65, "keypadmultiply": 67, "keypadplus": 69,
        "keypadclear": 71, "keypaddivide": 75, "keypadenter": 76, "keypadminus": 78, "keypadequals": 81,
    ]

    static func keyCode(_ name: String) -> CGKeyCode? {
        let lower = name.lowercased()
        let named: [String: CGKeyCode] = [
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
            "forwarddelete": 117, "help": 114, "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "left": 123,
            "right": 124, "down": 125, "up": 126, "missioncontrol": 160,
        ]
        if let code = named[lower] ?? keypad[lower] { return code }
        if lower.hasPrefix("f"), let n = Int(lower.dropFirst()), (1...20).contains(n) { return functionKeys[n - 1] }
        let letters: [Character: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
            "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
            "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
            "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        ]
        guard name.count == 1, let character = lower.first else { return nil }
        return letters[character]
    }

    /// A `systemKey`'s press and release: a media key (IOKit's ev_keymap.h `NX_KEYTYPE_*`), or the app the key opens
    /// (Mission Control; Apps, which replaced Launchpad in macOS 26). Next and previous are the fast and rewind keys,
    /// as on Apple's keyboards. Nil for a name it doesn't know.
    static func systemKey(_ name: String) -> [InputStep]? {
        let media: [String: Int32] = [
            "volumeUp": 0, "volumeDown": 1, "brightnessUp": 2, "brightnessDown": 3, "mute": 7, "eject": 14,
            "playPause": 16, "next": 19, "previous": 20, "keyboardBrightnessUp": 21, "keyboardBrightnessDown": 22,
        ]
        if let type = media[name] {
            return [InputStep(event: .media(type, down: true), hold: keyGap), InputStep(event: .media(type, down: false))]
        }
        switch name {
        case "missionControl": return [InputStep(event: .open("com.apple.exposelauncher"))]
        case "launchpad": return [InputStep(event: .open("com.apple.apps.launcher"))]
        default: return nil
        }
    }

    // MARK: The real events

    /// The events to post for one, marked as the hub's own. Made, not posted: the tests read them.
    static func events(for event: InputEvent) -> [CGEvent] {
        let made: CGEvent?
        var modifiers: CGEventFlags?
        switch event {
        case let .mouse(type, point, button, clicks, flags):
            made = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
            if let clicks { made?.setIntegerValueField(.mouseEventClickState, value: clicks) }
            modifiers = flags
        case let .scroll(dx, dy, flags):
            made = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
            modifiers = flags
        case let .key(code, down, isRepeat, flags):
            made = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            if isRepeat { made?.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
            modifiers = flags
        case let .modifier(code, flags):
            made = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
            // A modifier is a flags-changed event (CGEventTypes.h), whose flags say what is down now.
            made?.type = .flagsChanged
            modifiers = flags
        case let .text(text, down):
            made = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            var units = Array(text.utf16)
            made?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            modifiers = []
        case let .media(type, down):
            // IOLLEvent.h: a system-defined event (NX_SYSDEFINED) of subtype NX_SUBTYPE_AUX_CONTROL_BUTTONS (8), the
            // key in the top half of data1 and NX_KEYDOWN (10) or NX_KEYUP (11) above its low byte.
            let state = down ? 0xA : 0xB
            made = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                      modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)), timestamp: 0,
                                      windowNumber: 0, context: nil, subtype: 8,
                                      data1: Int(type) << 16 | state << 8, data2: -1)?.cgEvent
        case .open:
            made = nil
        }
        guard let made else { return [] }
        if let modifiers { made.flags = flags(made.flags, modifiers: modifiers) }
        mark(made)
        return [made]
    }

    /// Posts one on the Mac (on `MacInput`'s queue).
    static func post(_ event: InputEvent) {
        if case .open(let bundleID) = event {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
        for made in events(for: event) { made.post(tap: .cghidEventTap) }
    }
}
