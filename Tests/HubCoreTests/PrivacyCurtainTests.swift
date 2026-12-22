import CoreGraphics
import Testing

/// The privacy screen's hold on the Mac's own mouse and keyboard: the phone's and other programs' clicks and keys pass,
/// the Mac's own are swallowed, a key or click asks to unlock, and while unlocking the keys go to the password.
@Suite("Privacy screen")
struct PrivacyCurtainTests {
    @Test func thePhonesEventsPass() throws {
        let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
                                         mouseButton: .left))
        #expect(!InputInjector.isOwn(click))
        InputInjector.mark(click)
        #expect(InputInjector.isOwn(click))
        click.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(CurtainInput.isPosted(click), "by its mark alone")
        for type in [CGEventType.leftMouseDown, .mouseMoved, .keyDown, .scrollWheel] {
            #expect(CurtainInput.decide(type, posted: true, unlocking: false) == .pass)
            #expect(CurtainInput.decide(type, posted: true, unlocking: true) == .pass)
        }
    }

    /// An AI agent, or any other program that clicks and types on the locked Mac.
    @Test func anotherProgramsEventsPassAlsoWhileSomeoneUnlocks() throws {
        let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero,
                                         mouseButton: .left))
        let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 5, wheel2: 0,
                                          wheel3: 0))
        for event in [click, key, scroll] {
            event.setIntegerValueField(.eventSourceUnixProcessID, value: 4242)
            #expect(!InputInjector.isOwn(event) && CurtainInput.isPosted(event))
            for unlocking in [false, true] {
                #expect(CurtainInput.decide(event.type, posted: CurtainInput.isPosted(event), unlocking: unlocking) == .pass)
            }
            // The Mac's own trackpad and keyboard carry no process.
            event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            #expect(!CurtainInput.isPosted(event))
        }
    }

    @Test func theMacsOwnInputIsHeldBack() {
        #expect(CurtainInput.decide(.keyDown, posted: false, unlocking: false) == .wake)
        #expect(CurtainInput.decide(.leftMouseDown, posted: false, unlocking: false) == .wake)
        #expect(CurtainInput.decide(.rightMouseDown, posted: false, unlocking: false) == .wake)
        for type in [CGEventType.mouseMoved, .leftMouseUp, .leftMouseDragged, .scrollWheel, .keyUp, .flagsChanged] {
            #expect(CurtainInput.decide(type, posted: false, unlocking: false) == .swallow)
        }
        // A trackpad swipe between Spaces (a gesture event) does nothing either.
        if let swipe = CGEventType(rawValue: 29) {
            #expect(CurtainInput.decide(swipe, posted: false, unlocking: false) == .swallow)
        }
        #expect(CurtainInput.mask & (CGEventMask(1) << 29) != 0)
        #expect(CurtainInput.mask & (CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue)) != 0)
    }

    @Test func whileUnlockingKeysGoToThePassword() {
        #expect(CurtainInput.decide(.keyDown, posted: false, unlocking: true) == .key)
        #expect(CurtainInput.decide(.keyUp, posted: false, unlocking: true) == .swallow)
        #expect(CurtainInput.decide(.leftMouseDown, posted: false, unlocking: true) == .swallow)
    }

    @Test func whileTheHubHasTheFrontPostedKeysGoToTheAppThatHadIt() {
        for unlocking in [true, false] {   // false: given up, and the app doesn't have the front back yet
            func decide(_ type: CGEventType, hubThere: Bool, forTheMac: Bool = false) -> CurtainInput.Decision {
                CurtainInput.decide(type, posted: true, unlocking: unlocking, front: .init(app: 4242, hubThere: hubThere),
                                    forTheMac: forTheMac)
            }
            for hubThere in [true, false] {
                #expect(decide(.keyDown, hubThere: hubThere) == .deliver(4242))
                #expect(decide(.keyUp, hubThere: hubThere) == .deliver(4242))
                #expect(decide(.keyDown, hubThere: hubThere, forTheMac: true) == .pass)
                for type in [CGEventType.leftMouseDown, .leftMouseUp, .mouseMoved, .scrollWheel] {
                    #expect(decide(type, hubThere: hubThere) == .pass, "it reaches what's under the curtain")
                }
            }
            #expect(decide(.flagsChanged, hubThere: true) == .passAndDeliver(4242))
            #expect(decide(.flagsChanged, hubThere: false) == .pass, "the app has the front still: not twice")
        }
        #expect(CurtainInput.decide(.keyDown, posted: true, unlocking: true, front: nil) == .pass)
        // Someone at the Mac still types only the password.
        #expect(CurtainInput.decide(.keyDown, posted: false, unlocking: true, front: .init(app: 4242, hubThere: true)) == .key)
        #expect(CurtainInput.decide(.flagsChanged, posted: false, unlocking: true, front: .init(app: 4242, hubThere: true)) == .swallow)
    }

    @Test func aDeliveredKeyIsTheSameKeyAndGoesNoFurther() throws {
        let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        var units = Array("é".utf16)
        key.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        key.flags = .maskShift
        InputInjector.mark(key)
        #expect(!CurtainInput.isDelivered(key))
        let copy = try #require(CurtainInput.delivery(of: key))
        #expect(CurtainInput.isDelivered(copy) && CurtainInput.isPosted(copy) && !CurtainInput.isDelivered(key))
        #expect(copy.type == .keyDown && copy.flags.contains(.maskShift) && CurtainKey(copy) == .text("é"))
        copy.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(CurtainInput.isPosted(copy), "by its mark alone, so never the password's")
    }

    @Test func theMacsOwnShortcutsStillWorkDuringAnUnlock() throws {
        // As the hub posts them: the next Space, and Mission Control.
        for step in InputInjector.press(124, flags: .maskControl) + InputInjector.press(160, flags: []) {
            let event = try #require(InputInjector.events(for: step.event).first)
            #expect(CurtainInput.isForTheMac(event.getIntegerValueField(.keyboardEventKeycode), event.flags))
        }
        #expect(CurtainInput.isForTheMac(48, .maskCommand) && CurtainInput.isForTheMac(49, .maskCommand))
        #expect(CurtainInput.isForTheMac(21, [.maskCommand, .maskShift]))
        // An app's own: arrows, tab, space, a "4", ⌘4, ⌘Q.
        #expect(!CurtainInput.isForTheMac(124, [.maskSecondaryFn, .maskNumericPad]))
        #expect(!CurtainInput.isForTheMac(48, []) && !CurtainInput.isForTheMac(49, .maskShift))
        #expect(!CurtainInput.isForTheMac(21, []) && !CurtainInput.isForTheMac(21, .maskCommand))
        #expect(!CurtainInput.isForTheMac(12, .maskCommand))
    }

    @Test func theFrontGoesBackAlsoWhenTheHubGetsItAfterTheUnlockWasGivenUp() {
        #expect(HandBack.next(hubActive: true, unlocking: true) == .notYet)
        #expect(HandBack.next(hubActive: true, unlocking: false) == .now)
        // Esc first, then the activation lands.
        #expect(HandBack.next(hubActive: false, unlocking: false) == .whenActive)
        #expect(HandBack.next(hubActive: true, unlocking: false) == .now)
    }

    @Test func theMenuCantEndTheLockWhileTheCurtainIsUp() {
        #expect(!LockMenu.endsLock(curtainUp: true))
        #expect(LockMenu.endsLock(curtainUp: false), "locked without a curtain (no Accessibility) too")
    }

    @Test func touchIDStartsOnlyInTheKeyWindowOfTheAppInFront() {
        #expect(TouchIDStart.next(hubActive: true, windowKey: true) == .start)
        #expect(TouchIDStart.next(hubActive: true, windowKey: false) == .takeFocus, "in front alone isn't enough")
        #expect(TouchIDStart.next(hubActive: false, windowKey: false) == .wait)
        #expect(TouchIDStart.next(hubActive: false, windowKey: true) == .wait)
    }

    @Test func keysForThePassword() {
        #expect(CurtainKey(keyCode: 0, characters: "a", flags: []) == .text("a"))
        #expect(CurtainKey(keyCode: 0, characters: "A", flags: .maskShift) == .text("A"))
        #expect(CurtainKey(keyCode: 36, characters: "\r", flags: []) == .submit)
        #expect(CurtainKey(keyCode: 76, characters: "\u{3}", flags: []) == .submit)
        #expect(CurtainKey(keyCode: 51, characters: "\u{7F}", flags: []) == .delete)
        #expect(CurtainKey(keyCode: 53, characters: "\u{1B}", flags: []) == .cancel)
        // Shortcuts, arrows and function keys type nothing.
        #expect(CurtainKey(keyCode: 9, characters: "v", flags: .maskCommand) == nil)
        #expect(CurtainKey(keyCode: 123, characters: "\u{F702}", flags: []) == nil)
        #expect(CurtainKey(keyCode: 122, characters: "\u{10}", flags: []) == nil)
    }
}
