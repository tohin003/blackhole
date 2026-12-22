import Foundation
import Observation

/// The keys this phone holds down on one Mac, sent as real presses (`keyDown` / `keyUp` with a Mac key code). The Mac
/// keeps the modifiers a phone holds and applies them to everything that phone sends, clicks and drags included.
///
/// A key is down while something holds it: a finger on the Mac keys or a key of a hardware keyboard. A modifier can
/// also be latched with taps, for one hand:
/// - tapped alone, it sticks: it stays down for the next key (or click), and comes up after it;
/// - tapped again while it sticks, it locks: it stays down until it's tapped once more;
/// - held while another key is pressed, it's a chord, and comes up with the finger.
///
/// Text from the iPhone's keyboard goes as text (`type`), any language, emoji and dictation included; with a modifier
/// down, a character goes as its key instead, so ⌘ then "c" is ⌘C.
@Observable
final class MacKeyboard {
    enum Latch { case sticky, locked }

    /// Keys down on the Mac: sent down and not yet up.
    private(set) var down: [UInt16] = []
    /// Modifiers held by taps rather than fingers.
    private(set) var latches: [UInt16: Latch] = [:]

    @ObservationIgnored var displayId: UInt32 = 0
    /// Where each input goes, in order.
    @ObservationIgnored var send: (ScreenInputParams) -> Void = { _ in }
    /// How long a held key waits before it repeats, and then between repeats; nil: no repeats (the checks).
    @ObservationIgnored var repeatTiming: (delay: Duration, interval: Duration)? = (.milliseconds(450), .milliseconds(70))

    /// Fingers and hardware keys holding each key.
    @ObservationIgnored private var holders: [UInt16: Int] = [:]
    /// Modifiers a finger holds that another key went down under: they come up with the finger, unlatched.
    @ObservationIgnored private var chorded: Set<UInt16> = []
    @ObservationIgnored private var repeaters: [UInt16: Task<Void, Never>] = [:]

    func isDown(_ code: UInt16) -> Bool { down.contains(code) }
    var anyModifierDown: Bool { down.contains(where: KeyCode.isModifier) }

    /// A finger, or a hardware key, goes down on `code`.
    func press(_ code: UInt16) {
        holders[code, default: 0] += 1
        guard holders[code] == 1 else { return }
        if KeyCode.isModifier(code) {
            chorded.remove(code)
            if !isDown(code) { keyDown(code) }
        } else {
            for modifier in down where KeyCode.isModifier(modifier) && holders[modifier, default: 0] > 0 {
                chorded.insert(modifier)
            }
            keyDown(code)
            startRepeating(code)
        }
    }

    /// The finger or hardware key on `code` lets go. `latching`: a modifier tapped alone sticks (the Mac keys); a
    /// hardware keyboard's modifiers, and a touch the system took back (a scroll), come up as they do.
    func release(_ code: UInt16, latching: Bool = true) {
        guard let count = holders[code] else { return }
        holders[code] = count > 1 ? count - 1 : nil
        guard count == 1 else { return }
        if KeyCode.isModifier(code) {
            if chorded.remove(code) != nil || !latching {
                latches[code] = nil
                keyUp(code)
                return
            }
            switch latches[code] {
            case nil: latches[code] = .sticky
            case .sticky: latches[code] = .locked
            case .locked:
                latches[code] = nil
                keyUp(code)
            }
        } else {
            stopRepeating(code)
            keyUp(code)
            releaseSticky()
        }
    }

    /// A tap: down and straight up (a key in the row, VoiceOver's activate).
    func tap(_ code: UInt16) {
        press(code)
        release(code)
    }

    /// A shortcut from the palette: its modifiers down (those not down already), its key down and up, then those
    /// modifiers up in reverse; sticky ones are used up.
    func chord(_ codes: [UInt16]) {
        let ordered = KeyCode.ordered(codes)
        let modifiers = ordered.filter(KeyCode.isModifier).filter { !isDown($0) }
        for modifier in modifiers { keyDown(modifier) }
        for key in ordered where !KeyCode.isModifier(key) {
            keyDown(key)
            keyUp(key)
        }
        for modifier in modifiers.reversed() { keyUp(modifier) }
        releaseSticky()
    }

    /// What typing sends, without a connection: see `typing(_:held:sticky:)`.
    enum Typed: Equatable {
        case down(UInt16), up(UInt16)
        /// Text the Mac types as it is, whatever is held.
        case text(String)
        /// A one-shot named key (return, tab), which a hub from before the full keyboard understands too.
        case key(String)
    }

    /// Text from the iPhone's keyboard, under the modifiers `held` (in the order they went down), of which `sticky` come
    /// up after the next key. With nothing held it goes as text. With a modifier held, each character that has a key goes
    /// as that key, wrapped in shift if it needs shift (an uppercase letter, "?"), and the sticky modifiers come up after
    /// it; a character with no key (emoji, "é") goes as text and leaves them held.
    /// shortcut: key positions are US ANSI, so a Mac on another layout gets the key at that position, not the letter;
    /// asking the Mac for its layout would fix it.
    static func typing(_ text: String, held: [UInt16], sticky: Set<UInt16>) -> [Typed] {
        var events: [Typed] = []
        var held = held
        var plain = ""
        func flush() {
            switch plain {
            case "": return
            case "\n": events.append(.key("return"))
            case "\t": events.append(.key("tab"))
            default: events += pieces(of: plain).map(Typed.text)
            }
            plain = ""
        }
        for character in text {
            guard !held.isEmpty, let key = KeyCode.forCharacter(character) else {
                plain.append(character)
                continue
            }
            flush()
            let addsShift = key.shift && !held.contains(KeyCode.shift) && !held.contains(KeyCode.rightShift)
            if addsShift { events.append(.down(KeyCode.shift)) }
            events += [.down(key.code), .up(key.code)]
            if addsShift { events.append(.up(KeyCode.shift)) }
            for code in held.reversed() where sticky.contains(code) { events.append(.up(code)) }
            held.removeAll { sticky.contains($0) }
        }
        flush()
        return events
    }

    /// The most text one `type` carries, in Unicode scalars: the Mac refuses more (a paste of a megabyte once stalled
    /// everyone's input).
    static let typeLimit = 1000

    /// `text` in order, in pieces of at most `limit` scalars, each cut between characters, never inside one (an emoji
    /// with its modifiers, a flag, a letter and its accents). A single character longer than that goes alone.
    static func pieces(of text: String, limit: Int = typeLimit) -> [String] {
        var pieces: [String] = []
        var piece = ""
        var scalars = 0
        for character in text {
            let size = character.unicodeScalars.count
            if scalars + size > limit, !piece.isEmpty {
                pieces.append(piece)
                piece = ""
                scalars = 0
            }
            piece.append(character)
            scalars += size
        }
        if !piece.isEmpty { pieces.append(piece) }
        return pieces
    }

    /// Text from the iPhone's keyboard (`typing(_:held:sticky:)`).
    func type(_ text: String) {
        let held = down.filter(KeyCode.isModifier)
        let sticky = Set(held.filter { latches[$0] == .sticky && holders[$0] == nil })
        let events = Self.typing(text, held: held, sticky: sticky)
        // A modifier a finger holds comes up with the finger once a key went down under it.
        if events.contains(where: { if case .down = $0 { true } else { false } }) {
            for modifier in held where holders[modifier, default: 0] > 0 { chorded.insert(modifier) }
        }
        for event in events {
            switch event {
            case .down(let code): keyDown(code)
            case .up(let code):
                if latches[code] == .sticky { latches[code] = nil }
                keyUp(code)
            case .text(let text): send(ScreenInputParams(displayId: displayId, action: .type, text: text))
            case .key(let name): oneShot(name)
            }
        }
    }

    /// The iPhone keyboard's delete.
    func deleteBackward() {
        if anyModifierDown { chord([KeyCode.delete]) } else { oneShot("delete") }
    }

    /// A media or system key, pressed and released.
    func system(_ key: SystemKey) {
        send(ScreenInputParams(displayId: displayId, action: .systemKey, systemKey: key.rawValue))
    }

    /// A click, drag or scroll on the picture went with the modifiers held: sticky ones are used up.
    func pointerUsed() { releaseSticky() }

    /// Leaving the screen, the keys or the app: every key this phone holds comes up, other keys before modifiers.
    func releaseAll() {
        for task in repeaters.values { task.cancel() }
        repeaters = [:]
        let held = down
        holders = [:]
        chorded = []
        latches = [:]
        for code in held.reversed() where !KeyCode.isModifier(code) { keyUp(code) }
        for code in held.reversed() where KeyCode.isModifier(code) { keyUp(code) }
    }

    /// The connection dropped: the Mac has let go of everything already, so nothing is sent. Locked modifiers stay
    /// locked here, to go down again on the Mac once it's back (`reconnected()`).
    func forget() {
        for task in repeaters.values { task.cancel() }
        repeaters = [:]
        holders = [:]
        chorded = []
        latches = latches.filter { $0.value == .locked }
        down = []
    }

    /// The connection is back: the locked modifiers go down on the Mac again.
    func reconnected() {
        for code in KeyCode.ordered(Array(latches.keys)) where !isDown(code) { keyDown(code) }
    }

    // MARK: Inside

    private func keyDown(_ code: UInt16, isRepeat: Bool = false) {
        if !isRepeat { down.append(code) }
        send(ScreenInputParams(displayId: displayId, action: .keyDown, keyCode: code, isRepeat: isRepeat ? true : nil))
    }

    private func keyUp(_ code: UInt16) {
        down.removeAll { $0 == code }
        send(ScreenInputParams(displayId: displayId, action: .keyUp, keyCode: code))
    }

    private func oneShot(_ name: String) {
        send(ScreenInputParams(displayId: displayId, action: .key, key: name))
    }

    /// Sticky modifiers no finger holds come up, the last down first.
    private func releaseSticky() {
        for code in down.reversed() where latches[code] == .sticky && holders[code] == nil {
            latches[code] = nil
            keyUp(code)
        }
    }

    private func startRepeating(_ code: UInt16) {
        guard let timing = repeatTiming else { return }
        repeaters[code]?.cancel()
        repeaters[code] = Task { [weak self] in
            try? await Task.sleep(for: timing.delay)
            while !Task.isCancelled, let self, self.isDown(code) {
                self.keyDown(code, isRepeat: true)
                try? await Task.sleep(for: timing.interval)
            }
        }
    }

    private func stopRepeating(_ code: UInt16) {
        repeaters.removeValue(forKey: code)?.cancel()
    }
}

/// Inputs sent in the order pushed, several in flight: the connection keeps their order and the Mac takes them as they
/// arrive, so no reply is waited for before the next goes (on a slow link each key would cost two round trips).
@MainActor
final class InputQueue {
    /// Must put its input on the connection before it first suspends: that keeps the order.
    var deliver: (ScreenInputParams) async -> Void = { _ in }
    /// The most in flight, so a dead link doesn't pile up thousands.
    static let limit = 16
    /// Waiting their turn, oldest first.
    private(set) var pending: [ScreenInputParams] = []
    private var flying = 0
    private var repeatFlying = false
    private var pumping = false

    func push(_ input: ScreenInputParams) {
        // A held key repeats faster than a slow link takes input: at most one repeat is waiting or in flight, and none
        // waits past its key's lift, so the Mac stops when the finger does.
        if input.isRepeat == true, repeatFlying || pending.contains(where: { $0.isRepeat == true }) { return }
        if input.action == .keyUp { pending.removeAll { $0.isRepeat == true && $0.keyCode == input.keyCode } }
        if let joined = joined(input) {
            pending[pending.count - 1] = joined
        } else {
            pending.append(input)
        }
        pump()
    }

    /// The connection changed: what was waiting was meant for the old one.
    func drop() { pending = [] }

    /// Returns once everything pushed is on the connection, so what is sent next arrives after it.
    func sent() async {
        while !pending.isEmpty {
            guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return }
        }
    }

    /// The last waiting input with `input`'s text on its end, when both are text and one `type` carries the two.
    private func joined(_ input: ScreenInputParams) -> ScreenInputParams? {
        guard input.action == .type, var last = pending.last, last.action == .type, last.displayId == input.displayId,
              let first = last.text, let more = input.text,
              first.unicodeScalars.count + more.unicodeScalars.count <= MacKeyboard.typeLimit else { return nil }
        last.text = first + more
        return last
    }

    private func pump() {
        // A delivery that fails at once finishes inside this loop, which then takes the next one.
        guard !pumping else { return }
        pumping = true
        defer { pumping = false }
        while flying < Self.limit, !pending.isEmpty {
            let input = pending.removeFirst()
            flying += 1
            if input.isRepeat == true { repeatFlying = true }
            Task.immediate {
                await deliver(input)
                flying -= 1
                if input.isRepeat == true { repeatFlying = false }
                pump()
            }
        }
    }
}
