import CoreGraphics
import Testing

/// The mouse and keyboard events the hub makes from the phone's taps and keys.
@Suite("Mac input")
struct InputInjectorTests {
    /// An event carries exactly the modifiers the phone sent: a stray ⌃ in the system's input state must not make a
    /// tap a Control-click, which macOS takes as a right-click.
    @Test func eventsCarryOnlyTheModifiersSent() {
        let stray: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad, .maskNonCoalesced]
        #expect(InputInjector.flags(stray, modifiers: []) == [.maskNonCoalesced])
        #expect(InputInjector.flags(stray, modifiers: [.maskCommand]) == [.maskCommand, .maskNonCoalesced])
        #expect(InputInjector.flags([.maskAlphaShift], modifiers: [.maskShift]) == [.maskAlphaShift, .maskShift],
                "Caps Lock stays as it is")
    }

    /// Any scroll amount the phone's JSON can carry (up to about 1.8e308) makes an event: converting one past Int32's
    /// range traps, and the hub would stop.
    @Test func aScrollOfAnyAmountMakesAnEvent() {
        func scroll(_ dx: Double, _ dy: Double) -> [InputStep] {
            InputInjector.steps(for: ScreenInputParams(displayId: 1, action: .scroll, dx: dx, dy: dy), held: [])
        }
        #expect(scroll(1e300, -1e300) == [InputStep(event: .scroll(dx: .max, dy: .min, flags: []))])
        #expect(scroll(3_000_000_000, -2.6) == [InputStep(event: .scroll(dx: .max, dy: -3, flags: []))])
        #expect(scroll(12.4, 0) == [InputStep(event: .scroll(dx: 12, dy: 0, flags: []))])
        #expect(InputInjector.wheel(.nan) == 0 && InputInjector.wheel(.infinity) == 0 && InputInjector.wheel(nil) == 0)
    }
}
