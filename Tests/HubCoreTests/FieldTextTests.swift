import Foundation
import Testing

/// The pure part of the live field: one change to a text, and two changes made at the same moment.
@Suite("Changes to a field's text")
struct FieldTextTests {
    /// The same numbers in every run.
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static let pieces = ["a", "b", "b", " ", "\n", "e", "\u{301}", "é", "👨‍👩‍👧‍👦", "🇧🇩", "👍🏽", "বা", "\u{200D}", "🇧", "\r\n"]

    static func text(_ most: Int, _ dice: inout Dice) -> String {
        (0..<Int.random(in: 0...most, using: &dice)).map { _ in pieces.randomElement(using: &dice)! }.joined()
    }

    /// A change somewhere in `text`, with `typed` or nothing.
    static func change(in text: String, typed: String, _ dice: inout Dice) -> TextEdit {
        let places = text.unicodeScalars.reduce(into: [0]) { $0.append($0.last! + $1.utf16.count) }
        let a = places.randomElement(using: &dice)!, b = Bool.random(using: &dice) ? a : places.randomElement(using: &dice)!
        return TextEdit(start: min(a, b), length: abs(a - b), text: Int.random(in: 0..<4, using: &dice) == 0 ? "" : typed)
    }

    static func same(_ a: String?, _ b: String?) -> Bool { a.map { Array($0.utf16) } == b.map { Array($0.utf16) } }

    @Test func theChangeBetweenTwoTextsMakesTheSecondOfTheFirst() {
        var dice = Dice(state: 1)
        for _ in 0..<5_000 {
            let old = Self.text(9, &dice), new = Self.text(9, &dice)
            let edit = TextEdit.between(old, new)
            #expect(Self.same(edit.map { $0.applied(to: old) } ?? old, new), "\(old.debugDescription) to \(new.debugDescription)")
        }
    }

    @Test func theChangeIsTheSmallest() {
        #expect(TextEdit.between("one two three", "one 2 three") == TextEdit(start: 4, length: 3, text: "2"))
        #expect(TextEdit.between("abc", "abc") == nil)
        #expect(TextEdit.between("", "x") == TextEdit(start: 0, length: 0, text: "x"))
        #expect(TextEdit.between("aaa", "aa")?.length == 1)
    }

    @Test func itNeverCutsACharacter() {
        // The two share their first half, or all but one part.
        #expect(TextEdit.between("x👍y", "x👎y") == TextEdit(start: 1, length: 2, text: "👎"))
        #expect(TextEdit.between("x👍🏽y", "x👍🏿y") == TextEdit(start: 1, length: 4, text: "👍🏿"))
        #expect(TextEdit.between("👨‍👩‍👧", "👨‍👩‍👦") == TextEdit(start: 0, length: 8, text: "👨‍👩‍👦"))
        #expect(TextEdit.between("🇧🇩", "🇧🇪") == TextEdit(start: 0, length: 4, text: "🇧🇪"))
        let accent = TextEdit.between("cafe", "cafe\u{301}")
        #expect(accent == TextEdit(start: 3, length: 1, text: "e\u{301}"))
    }

    @Test func theSameCharacterWrittenAnotherWayIsAChange() {
        // Equal to `==`, and not the same positions.
        #expect("\u{E9}x" == "e\u{301}x")
        #expect(TextEdit.between("\u{E9}x", "e\u{301}x")?.growth == 1)
    }

    @Test(arguments: [TextEdit(start: -1, length: 0, text: "x"), TextEdit(start: 0, length: -1, text: "x"),
                      TextEdit(start: 5, length: 0, text: "x"), TextEdit(start: 2, length: 3, text: "x"),
                      TextEdit(start: 1, length: Int.max, text: "x"), TextEdit(start: 2, length: 1, text: "x"),
                      TextEdit(start: 0, length: 2, text: "")])
    func aRangeOutsideTheTextOrInsideAPairIsRefused(_ edit: TextEdit) {
        #expect(edit.applied(to: "a👍b") == nil)
    }

    @Test func twoChangesAtOnceEndTheSameInBothOrdersAndLoseNothing() {
        var dice = Dice(state: 2)
        for _ in 0..<20_000 {
            let text = Self.text(10, &dice)
            let phone = Self.change(in: text, typed: "PHONE", &dice), mac = Self.change(in: text, typed: "MAC", &dice)
            let macFirst = mac.applied(to: text).flatMap { phone.rebased(over: mac).applied(to: $0) }
            let phoneFirst = phone.applied(to: text).flatMap { mac.rebased(over: phone, macs: true).applied(to: $0) }
            let what = "\(text.debugDescription), phone \(phone), mac \(mac)"
            #expect(macFirst != nil && Self.same(macFirst, phoneFirst), "\(what)")
            let end = (macFirst ?? "") as NSString
            for typed in [phone.text, mac.text] where !typed.isEmpty {
                #expect(end.range(of: typed, options: .literal).location != NSNotFound, "\(what)")
            }
            // What neither deletes is still there: as many units as the text had, less those of either range.
            let gone = Set(phone.start..<phone.end).union(mac.start..<mac.end).count
            #expect(end.length == text.utf16.count - gone + phone.text.utf16.count + mac.text.utf16.count, "\(what)")
        }
    }

    @Test func atTheSamePlaceTheMacsTextComesFirst() {
        let phone = TextEdit(start: 1, length: 0, text: "P"), mac = TextEdit(start: 1, length: 0, text: "M")
        #expect(phone.rebased(over: mac).applied(to: "aMb") == "aMPb")
        #expect(mac.rebased(over: phone, macs: true).applied(to: "aPb") == "aMPb")
    }

    @Test func whatBothDeleteGoesOnce() {
        let phone = TextEdit(start: 1, length: 3, text: ""), mac = TextEdit(start: 2, length: 3, text: "")
        #expect(phone.rebased(over: mac).applied(to: "abf") == "af")
    }

    @Test func anEventWithoutTheNewFieldsStillDecodes() throws {
        let event = try WireCoding.decoder.decode(FieldEvent.self, from: Data(#"{"id":3,"revision":7,"gone":true}"#.utf8))
        #expect(event == FieldEvent(id: 3, revision: 7, gone: true))
        #expect(try WireCoding.decoder.decode(FieldFollowParams.self, from: Data(#"{"enabled":true}"#.utf8)).field == nil)
    }
}
