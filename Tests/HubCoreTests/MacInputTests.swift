import AppKit
import Carbon.HIToolbox
import CoreGraphics
import IOKit.hidsystem
import Testing

/// The Mac's input queue and keyboard, on a fake poster and a clock moved by hand: never a real event.
@Suite("Mac input queue and keyboard")
struct MacInputTests {
    /// The events posted, in order.
    final class Posted: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [InputEvent] = []
        func post(_ event: InputEvent) { lock.withLock { list.append(event) } }
        var events: [InputEvent] { lock.withLock { list } }
    }

    /// The holds between events, ended by hand.
    final class Holds: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [(hold: Duration, work: () -> Void)] = []
        func after(_ hold: Duration, _ work: @escaping () -> Void) { lock.withLock { pending.append((hold, work)) } }
        var waiting: [Duration] { lock.withLock { pending.map(\.hold) } }

        /// Ends the oldest hold, on the input queue; false if none runs.
        @discardableResult
        func end(on input: MacInput) -> Bool {
            guard let next = lock.withLock({ pending.isEmpty ? nil : pending.removeFirst() }) else { return false }
            input.queue.async(execute: next.work)
            input.sync()
            return true
        }

        func endAll(on input: MacInput) { while end(on: input) {} }
    }

    let display = CGMainDisplayID()
    let phone = UUID(), other = UUID()

    static func side(_ bits: UInt64) -> CGEventFlags { CGEventFlags(rawValue: bits) }
    static let leftCommand = CGEventFlags.maskCommand.union(side(UInt64(NX_DEVICELCMDKEYMASK)))
    static let leftShift = CGEventFlags.maskShift.union(side(UInt64(NX_DEVICELSHIFTKEYMASK)))
    static let leftOption = CGEventFlags.maskAlternate.union(side(UInt64(NX_DEVICELALTKEYMASK)))
    static let leftControl = CGEventFlags.maskControl.union(side(UInt64(NX_DEVICELCTLKEYMASK)))

    func rig() -> (MacInput, Posted, Holds) {
        let posted = Posted(), holds = Holds()
        let input = MacInput(poster: posted.post, queue: DispatchQueue(label: "test.input"), after: holds.after,
                             trusted: { true }, times: nil, log: { _ in })
        return (input, posted, holds)
    }

    func at(_ x: Double, _ y: Double) -> CGPoint { InputInjector.point(display: display, x: x, y: y) }
    func params(_ action: ScreenInputParams.Action, x: Double? = nil, y: Double? = nil) -> ScreenInputParams {
        ScreenInputParams(displayId: display, action: action, x: x, y: y)
    }
    func keyDown(_ code: Int, isRepeat: Bool = false) -> ScreenInputParams {
        ScreenInputParams(displayId: display, action: .keyDown, keyCode: UInt16(code), isRepeat: isRepeat ? true : nil)
    }
    func keyUp(_ code: Int) -> ScreenInputParams {
        ScreenInputParams(displayId: display, action: .keyUp, keyCode: UInt16(code))
    }
    func type(_ text: String) -> ScreenInputParams { ScreenInputParams(displayId: display, action: .type, text: text) }
    func mouse(_ type: CGEventType, _ point: CGPoint, clicks: Int64? = 1, _ flags: CGEventFlags = []) -> InputEvent {
        .mouse(type, point, type == .rightMouseDown || type == .rightMouseUp ? .right : .left, clicks: clicks, flags: flags)
    }
    func key(_ code: Int, down: Bool, isRepeat: Bool = false, _ flags: CGEventFlags = []) -> InputEvent {
        .key(CGKeyCode(code), down: down, isRepeat: isRepeat, flags: flags)
    }
    func click(_ point: CGPoint, _ flags: CGEventFlags = []) -> [InputEvent] {
        [mouse(.mouseMoved, point, clicks: nil, flags), mouse(.leftMouseDown, point, flags), mouse(.leftMouseUp, point, flags)]
    }

    // MARK: The queue

    @Test func aClicksReleaseWaitsOnTheQueueNotOnTheCaller() throws {
        let (input, posted, holds) = rig()
        let point = at(0.25, 0.75)
        try input.handle(params(.click, x: 0.25, y: 0.75), from: phone)
        input.sync()
        // The call came back with the release still to come: the gap is the queue's, and nothing slept for it.
        #expect(posted.events == Array(click(point).prefix(2)))
        #expect(holds.waiting == [InputInjector.clickGap])
        holds.end(on: input)
        #expect(posted.events == click(point))
        #expect(holds.waiting.isEmpty, "nothing waits after an action's last event")
    }

    @Test func theRealClockPostsTheReleaseInTurn() async throws {
        let posted = Posted()
        let input = MacInput(poster: posted.post, trusted: { true }, times: nil, log: { _ in })
        try input.handle(params(.click, x: 0.5, y: 0.5), from: phone)
        try input.handle(keyDown(kVK_ANSI_A), from: other)
        for _ in 0..<200 where posted.events.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(posted.events == click(at(0.5, 0.5)) + [key(kVK_ANSI_A, down: true)])
    }

    @Test func twoPhonesInputStaysInTheOrderItCame() throws {
        let (input, posted, holds) = rig()
        try input.handle(params(.click, x: 0.1, y: 0.1), from: phone)
        try input.handle(keyDown(kVK_ANSI_X), from: other)
        try input.handle(type("hi"), from: phone)
        try input.handle(keyUp(kVK_ANSI_X), from: other)
        input.sync()
        #expect(posted.events.count == 2, "the other phone's key waits behind the click's release")
        holds.endAll(on: input)
        #expect(posted.events == click(at(0.1, 0.1)) + [
            key(kVK_ANSI_X, down: true), .text("h", down: true), .text("h", down: false), .text("i", down: true),
            .text("i", down: false), key(kVK_ANSI_X, down: false),
        ])
    }

    @Test func aLongTextIsNeverOvertakenByAKeyAfterIt() throws {
        let (input, posted, holds) = rig()
        let text = "hello world"
        try input.handle(type(text), from: phone)
        try input.handle(keyDown(kVK_Return), from: phone)
        try input.handle(keyUp(kVK_Return), from: phone)
        input.sync()
        holds.endAll(on: input)
        let typed = text.map { [InputEvent.text(String($0), down: true), .text(String($0), down: false)] }.flatMap { $0 }
        #expect(posted.events == typed + [key(kVK_Return, down: true), key(kVK_Return, down: false)])
    }

    // MARK: Keys

    @Test func aChordPostsExactlyItsEventsWithItsFlags() throws {
        let (input, posted, holds) = rig()
        for step in [keyDown(kVK_Command), keyDown(kVK_Tab), keyUp(kVK_Tab), keyDown(kVK_Tab), keyUp(kVK_Tab),
                     keyUp(kVK_Command)] {
            try input.handle(step, from: phone)
        }
        input.sync()
        let command = Self.leftCommand
        #expect(posted.events == [
            .modifier(CGKeyCode(kVK_Command), flags: command),
            key(kVK_Tab, down: true, command), key(kVK_Tab, down: false, command),
            key(kVK_Tab, down: true, command), key(kVK_Tab, down: false, command),
            .modifier(CGKeyCode(kVK_Command), flags: []),
        ])
        #expect(holds.waiting.isEmpty, "the phone's own keys carry its timing")
        // As posted: command as a flags-changed event, as a keyboard's is (what keeps the app switcher open), tab
        // under it, then command's release; all the hub's own, so the lock lets them through.
        let made = posted.events.flatMap(InputInjector.events(for:))
        #expect(made.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .keyDown, .keyUp, .flagsChanged])
        #expect(made.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [55, 48, 48, 48, 48, 55].map(Int64.init))
        #expect(made.dropLast().allSatisfy { $0.flags.isSuperset(of: command) })
        #expect(made.last.map { $0.flags.isDisjoint(with: command) } == true)
        #expect(made.allSatisfy { CurtainInput.decide($0.type, posted: CurtainInput.isPosted($0), unlocking: false) == .pass })
    }

    @Test func aHeldModifierGoesOnClicksDragsAndScrolls() throws {
        // Shift-click; the other phone's click carries nothing of it.
        var (input, posted, holds) = rig()
        try input.handle(keyDown(kVK_Shift), from: phone)
        try input.handle(params(.click, x: 0.3, y: 0.3), from: phone)
        try input.handle(params(.click, x: 0.6, y: 0.6), from: other)
        input.sync()
        holds.endAll(on: input)
        #expect(posted.events == [.modifier(CGKeyCode(kVK_Shift), flags: Self.leftShift)] + click(at(0.3, 0.3), Self.leftShift)
            + click(at(0.6, 0.6)))
        #expect(posted.events.flatMap(InputInjector.events(for:))[2].flags.contains(.maskShift))

        // Option-drag.
        (input, posted, holds) = rig()
        try input.handle(keyDown(kVK_Option), from: phone)
        try input.handle(params(.dragStart, x: 0.2, y: 0.2), from: phone)
        try input.handle(params(.dragMove, x: 0.4, y: 0.4), from: phone)
        try input.handle(params(.dragEnd, x: 0.4, y: 0.4), from: phone)
        input.sync()
        #expect(holds.waiting == [.milliseconds(10)], "the drag's first step waits a moment after its press")
        holds.endAll(on: input)
        let option = Self.leftOption
        #expect(posted.events == [
            .modifier(CGKeyCode(kVK_Option), flags: option), mouse(.mouseMoved, at(0.2, 0.2), clicks: nil, option),
            mouse(.leftMouseDown, at(0.2, 0.2), option), mouse(.leftMouseDragged, at(0.4, 0.4), option),
            mouse(.leftMouseUp, at(0.4, 0.4), option),
        ])

        // Control-scroll.
        (input, posted, holds) = rig()
        try input.handle(keyDown(kVK_Control), from: phone)
        var scroll = params(.scroll, x: 0.5, y: 0.5)
        scroll.dy = 12
        try input.handle(scroll, from: phone)
        input.sync()
        #expect(posted.events == [.modifier(CGKeyCode(kVK_Control), flags: Self.leftControl),
                                  mouse(.mouseMoved, at(0.5, 0.5), clicks: nil, Self.leftControl),
                                  .scroll(dx: 0, dy: 12, flags: Self.leftControl)])
    }

    @Test func textIsTypedPlainWhateverIsHeld() throws {
        let (input, posted, holds) = rig()
        try input.handle(keyDown(kVK_Command), from: phone)
        try input.handle(type("é"), from: phone)
        try input.handle(keyDown(kVK_ANSI_C), from: phone)
        try input.handle(keyUp(kVK_ANSI_C), from: phone)
        try input.handle(type("x"), from: phone)
        input.sync()
        holds.endAll(on: input)
        let command = Self.leftCommand
        #expect(posted.events == [
            .modifier(CGKeyCode(kVK_Command), flags: command), .text("é", down: true), .text("é", down: false),
            key(kVK_ANSI_C, down: true, command), key(kVK_ANSI_C, down: false, command),
            .text("x", down: true), .text("x", down: false),
        ], "command stays down through the text, and goes on the key")
        let typed = try #require(InputInjector.events(for: .text("é", down: true)).first)
        #expect(!typed.flags.contains(.maskCommand))
        var length = 0
        var units = [UniChar](repeating: 0, count: 4)
        typed.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        #expect(String(utf16CodeUnits: units, count: length) == "é")
    }

    @Test func aPhoneLeavingLetsGoOfEachKeyOnce() throws {
        let (input, posted, _) = rig()
        for code in [kVK_Command, kVK_Shift, kVK_ANSI_A] { try input.handle(keyDown(code), from: phone) }
        try input.handle(keyDown(kVK_Shift), from: other)
        input.sync()
        let pressed = posted.events.count
        input.phoneLeft(phone)
        input.phoneLeft(phone)
        input.sync()
        // The letter first, then the modifiers; shift stays down for the other phone, so only command comes up.
        #expect(Array(posted.events.dropFirst(pressed)) == [
            key(kVK_ANSI_A, down: false, Self.leftCommand.union(Self.leftShift)),
            .modifier(CGKeyCode(kVK_Command), flags: Self.leftShift),
        ])
        input.phoneLeft(other)
        input.sync()
        #expect(posted.events.last == .modifier(CGKeyCode(kVK_Shift), flags: []))
        #expect(posted.events.count == pressed + 3)
    }

    @Test func aPhoneThatLeftHasItsWaitingInputDroppedButWhatItPressedComesUp() throws {
        let (input, posted, holds) = rig()
        // The phone holds A, clicks (the release waits for the click's gap) and has text and a press of B behind it;
        // the other phone's key waits behind them all.
        try input.handle(keyDown(kVK_ANSI_A), from: phone)
        try input.handle(params(.click, x: 0.2, y: 0.2), from: phone)
        try input.handle(type("hello"), from: phone)
        try input.handle(keyDown(kVK_ANSI_B), from: phone)
        try input.handle(keyDown(kVK_ANSI_X), from: other)
        input.sync()
        let point = at(0.2, 0.2)
        #expect(posted.events == [key(kVK_ANSI_A, down: true)] + click(point).prefix(2))
        input.phoneLeft(phone)
        input.sync()
        holds.endAll(on: input)
        // The click's button comes up and A comes up; the text and B, never posted, are dropped.
        #expect(posted.events == [key(kVK_ANSI_A, down: true)] + click(point)
            + [key(kVK_ANSI_X, down: true), key(kVK_ANSI_A, down: false)])
    }

    @Test func aDragOfAPhoneThatLeftLetsGoWithoutItsWaitingMoves() throws {
        let (input, posted, holds) = rig()
        try input.handle(params(.dragStart, x: 0.2, y: 0.2), from: phone)
        try input.handle(params(.dragMove, x: 0.4, y: 0.4), from: phone)
        input.sync()
        // The press is posted; the move waits behind its 10 ms.
        #expect(posted.events == [mouse(.mouseMoved, at(0.2, 0.2), clicks: nil), mouse(.leftMouseDown, at(0.2, 0.2))])
        input.phoneLeft(phone)
        input.sync()
        holds.endAll(on: input)
        #expect(posted.events == [mouse(.mouseMoved, at(0.2, 0.2), clicks: nil), mouse(.leftMouseDown, at(0.2, 0.2)),
                                  mouse(.leftMouseUp, at(0.4, 0.4))])
    }

    @Test func itSaysWhenAPhoneStartsAndStopsHoldingKeys() throws {
        let (input, _, holds) = rig()
        final class Told: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [String] = []
            func add(_ line: String) { lock.withLock { list.append(line) } }
            var lines: [String] { lock.withLock { list } }
        }
        let told = Told(), me = phone
        input.watchHolding { who, holding in told.add("\(who == me ? "phone" : "other") \(holding)") }
        // A held modifier counts, as a key does: neither repeats, so a phone holding one may send nothing for long.
        try input.handle(keyDown(kVK_Command), from: phone)
        try input.handle(keyDown(kVK_ANSI_A), from: phone)
        try input.handle(keyDown(kVK_ANSI_A, isRepeat: true), from: phone)
        try input.handle(keyUp(kVK_ANSI_A), from: phone)
        try input.handle(params(.click, x: 0.5, y: 0.5), from: phone)
        try input.handle(keyUp(kVK_Command), from: phone)
        try input.handle(keyDown(kVK_ANSI_B), from: other)
        input.phoneLeft(other)
        input.sync()
        holds.endAll(on: input)
        #expect(told.lines == ["phone true", "phone false", "other true", "other false"])
    }

    @Test func quittingLetsGoOfEverythingAtOnce() throws {
        let (input, posted, _) = rig()
        try input.handle(keyDown(kVK_Command), from: phone)
        try input.handle(keyDown(kVK_ANSI_A), from: other)
        try input.handle(params(.dragStart, x: 0.2, y: 0.2), from: phone)
        try input.handle(params(.dragMove, x: 0.4, y: 0.4), from: phone)
        try input.handle(type("never typed"), from: other)
        input.sync()
        let pressed = posted.events.count
        // No hold ends: the process is about to go, so the releases can't wait for one.
        input.letGo()
        let released = Array(posted.events.dropFirst(pressed))
        #expect(released.contains(mouse(.leftMouseUp, at(0.4, 0.4), Self.leftCommand)))
        #expect(released.contains(key(kVK_ANSI_A, down: false)))
        #expect(released.contains(.modifier(CGKeyCode(kVK_Command), flags: [])))
        #expect(released.count == 3, "only releases: the waiting move and text are dropped")
    }

    @Test func textLongerThanAThousandCharactersIsRefused() throws {
        let (input, posted, holds) = rig()
        let error = #expect(throws: WireError.self) { try input.handle(type(String(repeating: "é", count: 1_001)), from: phone) }
        #expect(error?.code == "bad_request")
        input.sync()
        #expect(posted.events.isEmpty)
        try input.handle(type(String(repeating: "a", count: 1_000)), from: phone)
        input.sync()
        holds.endAll(on: input)
        #expect(posted.events.count == 2_000)
    }

    @Test func aKeyUpForAKeyNotDownDoesNothing() throws {
        let (input, posted, _) = rig()
        try input.handle(keyUp(kVK_ANSI_A), from: phone)
        try input.handle(keyDown(kVK_ANSI_A, isRepeat: true), from: phone)
        input.sync()
        #expect(posted.events.isEmpty, "no key comes up, or repeats, without a press")
        // Another phone's key: this phone letting go of it does nothing; its own phone's does.
        try input.handle(keyDown(kVK_ANSI_A), from: other)
        try input.handle(keyUp(kVK_ANSI_A), from: phone)
        try input.handle(keyDown(kVK_ANSI_A, isRepeat: true), from: other)
        try input.handle(keyUp(kVK_ANSI_A), from: other)
        input.sync()
        #expect(posted.events == [key(kVK_ANSI_A, down: true), key(kVK_ANSI_A, down: true, isRepeat: true),
                                  key(kVK_ANSI_A, down: false)])
        let repeated = try #require(InputInjector.events(for: posted.events[1]).first)
        #expect(repeated.getIntegerValueField(.keyboardEventAutorepeat) == 1)
    }

    @Test func twoPhonesHoldingOneKeyPressItOnceAndReleaseItOnce() {
        var keys = HeldKeys()
        let command = CGKeyCode(kVK_Command), rightCommand = CGKeyCode(kVK_RightCommand)
        let steps = [keys.down(command, by: phone, isRepeat: false), keys.down(command, by: other, isRepeat: false),
                     keys.down(command, by: other, isRepeat: true), keys.up(command, by: phone)]
        #expect(steps == [[.modifier(command, flags: Self.leftCommand)], [], [], []],
                "down once for two phones, no repeat for a modifier, still down while the other holds it")
        #expect(keys.flags(of: phone) == [] && keys.flags(of: other) == Self.leftCommand)
        let last = keys.up(command, by: other)
        #expect(last == [.modifier(command, flags: [])])
        #expect(keys == HeldKeys())
        // Right command, then both at once.
        let right = keys.down(rightCommand, by: phone, isRepeat: false)
        let both = keys.down(command, by: phone, isRepeat: false)
        let rightSide = Self.side(UInt64(NX_DEVICERCMDKEYMASK))
        #expect(right == [.modifier(rightCommand, flags: CGEventFlags.maskCommand.union(rightSide))])
        #expect(both == [.modifier(command, flags: Self.leftCommand.union(rightSide))])
    }

    // MARK: Stage times

    @Test func stageTimesReportTheirMedianAnd95thEvery30Seconds() {
        let times = StageTimes()
        let start = ContinuousClock.now
        for ms in 1...100 { times.record(.input, ms: Double(ms)) }
        #expect(times.reportIfDue(now: start) == "stages: input received→posted p50 50.0 p95 95.0 ms (100)")
        times.record(.encode, ms: 3)
        #expect(times.reportIfDue(now: start + .seconds(29)) == nil, "not again within 30 s")
        #expect(times.reportIfDue(now: start + .seconds(30)) == "stages: capture→encoded p50 3.0 p95 3.0 ms (1)")
        for _ in 0..<5000 { times.record(.handoff, ms: 1) }
        #expect(times.reportIfDue(now: start + .seconds(60)) == "stages: encoded→sender p50 1.0 p95 1.0 ms (4096)",
                "a fixed buffer: the newest replace the oldest")
        #expect(times.reportIfDue(now: start + .seconds(90)) == nil, "nothing recorded")
    }

    @Test func refusedInputPostsNothing() {
        let (input, posted, _) = rig()
        var unknown = params(.key)
        unknown.key = "hyper"
        #expect(throws: WireError.self) { try input.handle(unknown, from: phone) }
        var media = params(.systemKey)
        media.systemKey = "warp"
        #expect(throws: WireError.self) { try input.handle(media, from: phone) }
        #expect(throws: WireError.self) { try input.handle(params(.keyDown), from: phone) }
        let untrusted = MacInput(poster: posted.post, queue: DispatchQueue(label: "test.untrusted"), trusted: { false },
                                 times: nil, log: { _ in })
        #expect(throws: WireError.self) { try untrusted.handle(params(.click, x: 0.5, y: 0.5), from: phone) }
        input.sync()
        untrusted.sync()
        #expect(posted.events.isEmpty)
    }

    // MARK: Tables

    @Test func theKeyTableHasEveryNamedKey() {
        let named: [String: Int] = [
            "return": kVK_Return, "escape": kVK_Escape, "tab": kVK_Tab, "delete": kVK_Delete, "space": kVK_Space,
            "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "forwarddelete": kVK_ForwardDelete, "help": kVK_Help,
            "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7,
            "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12, "f13": kVK_F13, "f14": kVK_F14,
            "f15": kVK_F15, "f16": kVK_F16, "f17": kVK_F17, "f18": kVK_F18, "f19": kVK_F19, "f20": kVK_F20,
            "keypad0": kVK_ANSI_Keypad0, "keypad1": kVK_ANSI_Keypad1, "keypad2": kVK_ANSI_Keypad2,
            "keypad3": kVK_ANSI_Keypad3, "keypad4": kVK_ANSI_Keypad4, "keypad5": kVK_ANSI_Keypad5,
            "keypad6": kVK_ANSI_Keypad6, "keypad7": kVK_ANSI_Keypad7, "keypad8": kVK_ANSI_Keypad8,
            "keypad9": kVK_ANSI_Keypad9, "keypaddecimal": kVK_ANSI_KeypadDecimal,
            "keypadmultiply": kVK_ANSI_KeypadMultiply, "keypadplus": kVK_ANSI_KeypadPlus,
            "keypadclear": kVK_ANSI_KeypadClear, "keypaddivide": kVK_ANSI_KeypadDivide,
            "keypadenter": kVK_ANSI_KeypadEnter, "keypadminus": kVK_ANSI_KeypadMinus,
            "keypadequals": kVK_ANSI_KeypadEquals,
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
            "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
            "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
            "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        ]
        for (name, code) in named {
            #expect(InputInjector.keyCode(name) == CGKeyCode(code), "\(name)")
            #expect(InputInjector.keyCode(name.uppercased()) == CGKeyCode(code), "\(name), any case")
        }
        #expect(InputInjector.keyCode("f21") == nil && InputInjector.keyCode("f0") == nil)
        #expect(InputInjector.modifierFlags(["cmd", "shift", "option", "control", "fn", "capslock"])
            == [.maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn, .maskAlphaShift])
        let modifiers = [kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
                         kVK_Control, kVK_RightControl, kVK_Function, kVK_CapsLock].map(CGKeyCode.init)
        #expect(Set(HeldKeys.modifiers.keys) == Set(modifiers))
        #expect(HeldKeys.modifiers[CGKeyCode(kVK_RightControl)]
            == CGEventFlags.maskControl.union(Self.side(UInt64(NX_DEVICERCTLKEYMASK))))
    }

    @Test func keysCarryWhatAHardwareKeyboardsDo() {
        // ⌃→, the next Space, needs the arrow's own fn and numeric-pad flags.
        var right = params(.key)
        right.key = "right"
        right.modifiers = ["control"]
        let flags: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
        #expect(InputInjector.steps(for: right, held: []) == [
            InputStep(event: key(kVK_RightArrow, down: true, flags), hold: InputInjector.keyGap),
            InputStep(event: key(kVK_RightArrow, down: false, flags)),
        ])
        #expect(InputInjector.ownFlags(CGKeyCode(kVK_F5)) == .maskSecondaryFn)
        #expect(InputInjector.ownFlags(CGKeyCode(kVK_ForwardDelete)) == .maskSecondaryFn)
        #expect(InputInjector.ownFlags(CGKeyCode(kVK_ANSI_Keypad5)) == .maskNumericPad)
        #expect(InputInjector.ownFlags(CGKeyCode(kVK_ANSI_5)) == [])
    }

    @Test func mediaAndSystemKeysByName() throws {
        let media: [String: Int32] = [
            "brightnessUp": NX_KEYTYPE_BRIGHTNESS_UP, "brightnessDown": NX_KEYTYPE_BRIGHTNESS_DOWN,
            "keyboardBrightnessUp": NX_KEYTYPE_ILLUMINATION_UP, "keyboardBrightnessDown": NX_KEYTYPE_ILLUMINATION_DOWN,
            "playPause": NX_KEYTYPE_PLAY, "next": NX_KEYTYPE_FAST, "previous": NX_KEYTYPE_REWIND,
            "mute": NX_KEYTYPE_MUTE, "volumeUp": NX_KEYTYPE_SOUND_UP, "volumeDown": NX_KEYTYPE_SOUND_DOWN,
            "eject": NX_KEYTYPE_EJECT,
        ]
        for (name, type) in media {
            #expect(InputInjector.systemKey(name) == [InputStep(event: .media(type, down: true), hold: InputInjector.keyGap),
                                                      InputStep(event: .media(type, down: false))], "\(name)")
        }
        #expect(InputInjector.systemKey("missionControl") == [InputStep(event: .open("com.apple.exposelauncher"))])
        #expect(InputInjector.systemKey("launchpad") == [InputStep(event: .open("com.apple.apps.launcher"))])
        #expect(InputInjector.systemKey("warp") == nil)

        // Through the queue: a press, its release after the gap.
        let (input, posted, holds) = rig()
        var play = params(.systemKey)
        play.systemKey = "playPause"
        try input.handle(play, from: phone)
        input.sync()
        holds.endAll(on: input)
        #expect(posted.events == [.media(NX_KEYTYPE_PLAY, down: true), .media(NX_KEYTYPE_PLAY, down: false)])

        // As posted: a system-defined event of the auxiliary control buttons, the key and its state in data1.
        for (down, state) in [(true, NX_KEYDOWN), (false, NX_KEYUP)] {
            let made = try #require(InputInjector.events(for: .media(NX_KEYTYPE_PLAY, down: down)).first)
            #expect(made.type.rawValue == UInt32(NX_SYSDEFINED))
            #expect(InputInjector.isOwn(made))
            let event = try #require(NSEvent(cgEvent: made))
            #expect(event.subtype.rawValue == Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS))
            #expect(event.data1 == Int(NX_KEYTYPE_PLAY) << 16 | Int(state) << 8)
        }
    }
}
