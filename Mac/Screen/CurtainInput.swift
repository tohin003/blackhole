import CoreGraphics
import Foundation

/// What the privacy screen does with each mouse, trackpad and keyboard event while it's up.
enum CurtainInput {
    enum Decision: Equatable {
        /// A click or key a program posted (the hub for the phone, an AI agent): it goes through to the Mac.
        case pass
        /// Someone at the Mac: nothing happens.
        case swallow
        /// Someone at the Mac pressed a key or clicked: show how to unlock.
        case wake
        /// A key typed while unlocking: it goes to the password, never to an app.
        case key
        /// A posted key while the hub has the front for an unlock: only to this app, which had it.
        case deliver(pid_t)
        /// A posted modifier meanwhile: to this app, and through to the Mac, whose app switcher waits for ⌘ to come up.
        case passAndDeliver(pid_t)
    }

    /// The app that had the front before the hub took it, or is taking it, for an unlock.
    struct Front: Equatable, Sendable {
        var app: pid_t
        /// The hub has it already; otherwise the app still does.
        var hubThere: Bool
    }

    /// The events the curtain holds: the mouse and trackpad, the keyboard, and trackpad gestures (29 to 31 are the
    /// gesture, Dock and fluid swipe events, which have no public names; they would let someone switch Spaces).
    static let mask: CGEventMask = {
        let named: [CGEventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .mouseMoved,
                                    .leftMouseDragged, .rightMouseDragged, .keyDown, .keyUp, .flagsChanged,
                                    .scrollWheel, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
        return (named.map(\.rawValue) + [29, 30, 31]).reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
    }()

    /// Whether a program posted it: such an event carries its process, one from the Mac's own mouse, trackpad or
    /// keyboard carries 0. A utility that takes the keyboard's or mouse's events and posts them again as its own
    /// therefore passes too.
    static func isPosted(_ event: CGEvent) -> Bool {
        InputInjector.isOwn(event) || isDelivered(event) || event.getIntegerValueField(.eventSourceUnixProcessID) != 0
    }

    /// Marks a key the hub handed to the app itself, so it is never handed over again.
    private static let delivered: Int64 = 0x4147_4855_4222

    static func isDelivered(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == delivered
    }

    /// The copy of a posted key that goes to the app that had the front. Made from its data: an event takes a mark only
    /// once, and `copy()` keeps the one it has (the hub's own, on the phone's keys).
    static func delivery(of event: CGEvent) -> CGEvent? {
        let copy = event.data.flatMap { CGEvent(withDataAllocator: nil, data: $0) }
        copy?.setIntegerValueField(.eventSourceUserData, value: delivered)
        return copy
    }

    /// Whether macOS itself acts on the key, whatever app is in front: Mission Control, ⌃ and an arrow (the hub's own
    /// Space switches), ⌘Tab, ⌘Space and the screenshot keys (⇧⌘3 to 6).
    /// shortcut: a shortcut the owner set up in System Settings isn't known here, read `CopySymbolicHotKeys` if it matters.
    static func isForTheMac(_ code: Int64, _ flags: CGEventFlags) -> Bool {
        switch code {
        case 160: true
        case 123...126: flags.contains(.maskControl)
        case 48, 49: flags.contains(.maskCommand)
        case 20...23: flags.contains([.maskCommand, .maskShift])
        default: false
        }
    }

    /// Posted events never open the unlock panel or reach the password: they pass, also while someone unlocks. The hub
    /// then has the front, so posted keys, apart from those for the Mac itself, go to the app that had it (`front`).
    static func decide(_ type: CGEventType, posted: Bool, unlocking: Bool, front: Front? = nil,
                       forTheMac: Bool = false) -> Decision {
        if posted {
            guard let front else { return .pass }
            switch type {
            case .keyDown, .keyUp: return forTheMac ? .pass : .deliver(front.app)
            case .flagsChanged: return front.hubThere ? .passAndDeliver(front.app) : .pass
            default: return .pass
            }
        }
        switch type {
        case .keyDown:
            return unlocking ? .key : .wake
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return unlocking ? .swallow : .wake
        default:
            return .swallow
        }
    }
}

/// When the app that had the front before an unlock gets it back.
enum HandBack: Equatable {
    case now
    /// The hub asked for the front and doesn't have it yet: once it does.
    case whenActive
    /// Someone is still unlocking.
    case notYet

    static func next(hubActive: Bool, unlocking: Bool) -> HandBack {
        if unlocking { return .notYet }
        return hubActive ? .now : .whenActive
    }
}

/// The hub's own menu while the lock is on.
enum LockMenu {
    /// Whether Unlock… and Quit do anything. Not while the curtain is up: a click a program or the phone posts reaches
    /// the menu under it. A lock that couldn't go up (no Accessibility) has no curtain, and there they are the way out.
    static func endsLock(curtainUp: Bool) -> Bool { !curtainUp }
}

/// Whether the lock's Touch ID check may start. Its view turns the reader off while its window isn't the key window,
/// and on again only when the window becomes key once more. A window that became key just after the check started left
/// the reader off for good, so the check starts only in a window that is key already.
enum TouchIDStart: Equatable {
    case start
    /// The hub is in front, its window isn't key yet: it asks to be.
    case takeFocus
    /// Another app is in front.
    case wait

    static func next(hubActive: Bool, windowKey: Bool) -> TouchIDStart {
        guard hubActive else { return .wait }
        return windowKey ? .start : .takeFocus
    }
}

/// A key someone at the Mac pressed while unlocking.
enum CurtainKey: Equatable, Sendable {
    case text(String)
    case delete
    case submit
    case cancel

    init?(keyCode: Int64, characters: String, flags: CGEventFlags) {
        switch keyCode {
        case 36, 76: self = .submit
        case 51: self = .delete
        case 53: self = .cancel
        default:
            // Shortcuts, arrows and function keys aren't part of a password (function keys type private-use
            // characters).
            guard !flags.contains(.maskCommand), !flags.contains(.maskControl) else { return nil }
            let typed = characters.unicodeScalars.filter {
                !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
            }
            guard !typed.isEmpty else { return nil }
            self = .text(String(String.UnicodeScalarView(typed)))
        }
    }

    /// A key-down event, as the keyboard layout and modifiers type it.
    init?(_ event: CGEvent) {
        var length = 0
        var units = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        self.init(keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                  characters: String(utf16CodeUnits: units, count: length), flags: event.flags)
    }
}
