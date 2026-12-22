import CoreGraphics
import Foundation

/// The time as the field code reads it and waits by it; the tests move theirs by hand.
struct FieldClock {
    var now: () -> Duration
    var sleep: (Duration) -> Void

    static let real: FieldClock = {
        let start = ContinuousClock.now
        return FieldClock(now: { .now - start }, sleep: { Thread.sleep(forTimeInterval: $0 / .seconds(1)) })
    }()

    /// Asks again every few milliseconds until it's so, `limit` at the longest.
    func wait(_ limit: Duration, until isSo: () -> Bool) -> Bool {
        let end = now() + limit
        while true {
            if isSo() { return true }
            guard now() < end else { return false }
            sleep(.milliseconds(3))
        }
    }
}

/// Where the hub's own typing left the cursor of a page's field: at `position` of the text, which the app calls
/// `reported`.
struct FieldCaret: Equatable {
    var position: Int
    var reported: TextRange
}

/// Puts one edit into a field, the way its kind takes it, and says what the field then holds. It waits for the app
/// (on the caller's queue), every time with a limit.
struct FieldWriter {
    enum Outcome: Equatable {
        /// The field holds the expected text.
        case landed
        /// The app made something else of it.
        case became(String)
        /// It was written, and the field still holds what it held.
        case nothing
        /// Nothing was written: the place couldn't be made sure of.
        case refused
        /// Typing stopped midway: some of the edit may be in the field, the rest is not.
        case cut
        case gone
    }

    /// Chromium gives an input's or a text area's text only up to here, and doesn't say so.
    static let chromiumCut = 10_000
    /// The longest a range may take to be confirmed; without that nothing is typed.
    static let confirming: Duration = .milliseconds(150)
    /// The longest a write may take to show.
    static let landing: Duration = .milliseconds(500)
    /// A text that isn't the expected one is the app's own answer once it stood still this long.
    static let settled: Duration = .milliseconds(80)
    /// The most one key event carries.
    static let unitsPerKey = 20
    static let keyGap: Duration = .milliseconds(2)
    /// How much is typed before the app must have caught up.
    static let unitsPerBlock = 400

    /// How long an edit may hold up the phones' other input: the range, the keys and the landing.
    static func limit(for edit: TextEdit) -> Duration {
        confirming + landing + .milliseconds(350) + .milliseconds(edit.text.utf16.count / 4)
    }

    let field: MacTextField
    let facts: FieldFacts
    /// Whether the field has the keyboard in the app in front: keys go there and nowhere else.
    let inFront: () -> Bool
    /// Posts keys in the edit's turn; false once that is over.
    let post: ([InputEvent]) -> Bool
    let clock: FieldClock
    /// Where the last edit left the cursor (Chromium); set again by each write.
    var caret: FieldCaret?

    /// `edit` was made on `old`, which the field holds, and gives `expected`.
    mutating func write(_ edit: TextEdit, on old: FieldText, expected: String) -> Outcome {
        let known = caret
        caret = nil
        let range = TextRange(start: edit.start, length: edit.length)
        var edit = edit
        // An input on a page takes no new line: as a key it would send its form, and WebKit drops the whole edit.
        if facts.engine != .native, !facts.multiline { edit.text = edit.text.spacesForNewLines }
        switch facts.engine {
        case .native:
            guard select(range, holding: old.text.part(range), within: Self.confirming), selection == range else {
                return refuse(old)
            }
            field.replaceSelection(with: edit.text)
        case .webKit:
            if let there = field.text(in: range), !there.isExactly(old.text.part(range)) { return .refused }
            // Some editors (Lexical) ignore an empty replacement: a letter beside it is typed again.
            let wide = edit.text.isEmpty ? edit.withLetter(in: Array(old.text.utf16)) ?? edit : edit
            guard field.replace(TextRange(start: wide.start, length: wide.length), with: wide.text) else { return .refused }
            let outcome = outcome(from: old.text, to: expected)
            return outcome == .nothing && wide.text.isEmpty ? type(edit, on: old, expected: expected, caret: nil) : outcome
        case .chromium:
            return type(edit, on: old, expected: expected, caret: known)
        }
        return outcome(from: old.text, to: expected)
    }

    // MARK: Chromium: a range, then keys

    private mutating func type(_ edit: TextEdit, on old: FieldText, expected: String, caret known: FieldCaret?) -> Outcome {
        // An edit past the cut could never be seen to land.
        guard old.text.utf16.count >= Self.chromiumCut || expected.utf16.count < Self.chromiumCut - 1, inFront(),
              let edit = placeSpace(edit, in: old) ?? place(edit, in: old, caret: known), inFront() else { return refuse(old) }
        let pieces = Self.pieces(of: edit.text)
        guard post(pieces.isEmpty ? edit.length > 0 ? Self.key(51) : [] : []) else { return refuse(old) }
        var typed = 0, block = 0
        for piece in pieces {
            if typed > 0 { clock.sleep(Self.keyGap) }
            if block >= Self.unitsPerBlock {
                block = 0
                let before = TextEdit(start: edit.start, length: edit.length, text: edit.text.part(TextRange(start: 0, length: typed)))
                if let sofar = before.applied(to: old.text) { _ = outcome(from: nil, to: sofar) }
                guard inFront() else { return .cut }
            }
            // False: its turn is over, or the hub quits.
            guard post(piece.keys) else { return .cut }
            typed += piece.units
            block += piece.units
        }
        let outcome = outcome(from: old.text, to: expected)
        // The keyboard left during the last keys: what is missing is not the app's own answer.
        if outcome != .landed, outcome != .gone, !inFront() { return .cut }
        // The cursor stands after what was typed, as long as the text up to there is the expected one. (Rich text shows a
        // new line at the end as two.)
        let position = edit.start + edit.text.utf16.count
        if typed == edit.text.utf16.count, case let .text(now) = field.look(), now.text.utf16.count >= position,
           now.text.utf16.prefix(position).elementsEqual(expected.utf16.prefix(position)) {
            caret = FieldCaret(position: position, reported: now.selection)
        }
        return outcome
    }

    /// macOS makes a full stop of two spaces typed in a row, also when the second is typed elsewhere, and drops what came
    /// with it. So no key event starts with a space: the letter before it is typed again. Nil when there is no need, or
    /// no such letter.
    private func placeSpace(_ edit: TextEdit, in old: FieldText) -> TextEdit? {
        guard edit.text.first == " ", let wide = edit.withLetterBefore(in: Array(old.text.utf16)),
              wide.text.first?.isWhitespace == false else { return nil }
        return place(wide, in: old, caret: nil)
    }

    /// Selects what the keys are to replace, and makes sure of it by reading the selected text. The edit to type is this
    /// one, or one with the same result that types a letter again; nil when the place can't be confirmed.
    private func place(_ edit: TextEdit, in old: FieldText, caret known: FieldCaret?) -> TextEdit? {
        let text = old.text, range = TextRange(start: edit.start, length: edit.length)
        // Where the last one ended. Or after the second new line rich text shows for one typed at the end.
        if range.length == 0, let known, known.reported == old.selection, known.position <= range.start,
           text.utf16.dropFirst(known.position).prefix(range.start - known.position).allSatisfy({ $0 == Self.newLine }),
           known.position == range.start || range.start == text.utf16.count { return edit }
        if text.isEmpty { return edit }
        let start = clock.now()
        let near = text.surroundings(of: range)
        // What is around it first: one letter could as well be another one like it.
        if select(near, holding: text.part(near), within: .milliseconds(40)),
           near == range || select(range, holding: text.part(range), within: .milliseconds(40)) { return edit }
        guard facts.multiline, text.utf16.contains(Self.newLine) else { return nil }
        return placeInBlocks(edit, in: Array(text.utf16)) { max(.zero, Self.confirming - (clock.now() - start)) }
    }

    /// The same where a page's lines are blocks (rich text). The text has a new line between two blocks, but the
    /// positions of a selection don't count it: a line's end and the next line's start are one position, which Chromium
    /// takes for the start. So a line's end is reached from the letter before it, by an arrow key. An empty line may be
    /// in the positions and not in the text.
    private func placeInBlocks(_ edit: TextEdit, in units: [UInt16], rest: () -> Duration) -> TextEdit? {
        func isLetter(_ index: Int) -> Bool { units.indices.contains(index) && units[index] != Self.newLine }
        var edit = edit
        if edit.length > 0, !isLetter(edit.start) {
            // It starts with a new line: from the letter before that, which is typed again.
            guard isLetter(edit.start - 1), let wide = edit.withLetterBefore(in: units) else { return nil }
            edit = wide
        }
        let endsLine = !isLetter(edit.end)
        guard isLetter(edit.end - 1) || !endsLine else { return nil }
        // The last letter before a line's end, whole.
        let last = endsLine ? units.character(endingAt: edit.end) : edit.end
        guard edit.length == 0 || last >= edit.start else { return nil }

        // How the app counts: all of it selected up to there, one unit for each position. The empty lines it counts are
        // only seen in what it selects, and a range past its end selects nothing.
        let letters = Array(units[..<max(edit.end, last + 1)].filter { $0 != Self.newLine })
        var positions: [UInt16] = [], places: [Int] = []
        while places.count < letters.count {
            let length = letters.count + positions.count - places.count
            guard length > positions.count, rest() > .zero else { return nil }
            field.select(TextRange(start: 0, length: length))
            guard clock.wait(rest(), until: { field.selectedText()?.utf16.count == length }),
                  let selected = field.selectedText() else { return nil }
            positions = Array(selected.utf16)
            places = positions.indices.filter { positions[$0] != Self.newLine }
        }
        guard places.map({ positions[$0] }) == letters else { return nil }
        func place(_ index: Int) -> Int { places[units[..<index].count { $0 != Self.newLine }] }

        let from = place(min(edit.start, last)), to = place(last)
        // New lines in both, but not the same ones: an empty line the text doesn't show would go with it.
        let inText = units[min(edit.start, last)..<last].count { $0 == Self.newLine }
        let inPlaces = positions[from..<to].count { $0 == Self.newLine }
        guard inPlaces == 0 || inPlaces == inText else { return nil }
        let selected = String(decoding: positions[from..<to], as: UTF16.self)
        guard select(TextRange(start: from, length: to - from), holding: selected, within: rest()) else { return nil }
        guard endsLine else { return edit }
        let letter = String(decoding: units[last..<edit.end], as: UTF16.self)
        guard post(Self.key(Self.right, .maskShift)),
              clock.wait(rest(), until: { field.selectedText()?.isExactly(selected + letter) == true }) else { return nil }
        guard edit.length == 0 else { return edit }
        return post(Self.key(Self.right)) && clock.wait(rest()) { field.selectedText()?.isEmpty == true } ? edit : nil
    }

    private static let newLine = UInt16(10)
    private static let right = CGKeyCode(124)

    private func select(_ range: TextRange, holding text: String, within limit: Duration) -> Bool {
        field.select(range)
        return clock.wait(limit) { field.selectedText()?.isExactly(text) == true }
    }

    // MARK: After

    private var selection: TextRange? {
        if case let .text(now) = field.look() { now.selection } else { nil }
    }

    /// Nothing was written: the cursor goes back to where it was.
    private func refuse(_ old: FieldText) -> Outcome {
        field.select(old.selection)
        return .refused
    }

    /// Waits for the expected text. `old` (nil: none) standing still doesn't end the wait, anything else does.
    private func outcome(from old: String?, to expected: String) -> Outcome {
        var last = "", since = clock.now(), look = FieldLook.busy
        let end = clock.now() + Self.landing
        while true {
            look = field.look()
            if case .gone = look { return .gone }
            if case let .text(now) = look {
                if now.text.isExactly(expected) { return .landed }
                if !now.text.isExactly(last) { (last, since) = (now.text, clock.now()) }
                if old.map(now.text.isExactly) != true, clock.now() - since >= Self.settled { return .became(now.text) }
            }
            guard clock.now() < end else { break }
            clock.sleep(.milliseconds(3))
        }
        guard case let .text(now) = look else { return .gone }
        return old.map(now.text.isExactly) == true ? .nothing : .became(now.text)
    }

    // MARK: Keys

    struct Piece: Equatable {
        var units: Int
        var keys: [InputEvent]
    }

    static func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) -> [InputEvent] {
        [.key(code, down: true, isRepeat: false, flags: flags), .key(code, down: false, isRepeat: false, flags: flags)]
    }

    /// A text as key events, a few characters each, none cut in half, none after the first starting with a space
    /// (`placeSpace`). A new line is Shift-Return, which doesn't send a chat message. Other control characters are left
    /// out: as keys they would do something else than type.
    static func pieces(of text: String) -> [Piece] {
        var pieces: [Piece] = [], word = ""
        func finish() {
            guard !word.isEmpty else { return }
            pieces.append(Piece(units: word.utf16.count, keys: [.text(word, down: true), .text(word, down: false)]))
            word = ""
        }
        func add(_ part: String) {
            if word.utf16.count + part.utf16.count > unitsPerKey {
                let last = part == " " && word.count > 1 && word.last != " " ? String(word.removeLast()) : ""
                finish()
                word = last
            }
            word += part
        }
        for character in text {
            if character.isNewline {
                finish()
                pieces.append(Piece(units: character.utf16.count, keys: key(36, .maskShift)))
            } else if character.utf16.count <= unitsPerKey {
                if !character.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .control }) { add(String(character)) }
            } else {
                for scalar in character.unicodeScalars { add(String(scalar)) }
            }
        }
        finish()
        return pieces
    }
}

private extension String {
    func part(_ range: TextRange) -> String { (self as NSString).substring(with: NSRange(location: range.start, length: range.length)) }

    var spacesForNewLines: String { split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ") }

    /// The range with some of the text around it, in whole characters. With the new lines: a text that reads the same
    /// across one counts it.
    func surroundings(of range: TextRange) -> TextRange {
        let start = max(0, range.start - 16), end = min(utf16.count, range.end + 16)
        let whole = (self as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        return TextRange(start: whole.location, length: whole.length)
    }
}

private extension [UInt16] {
    /// Where the character that ends here starts.
    func character(endingAt end: Int) -> Int {
        let from = Swift.max(0, end - 64)
        return end - (String(decoding: self[from..<end], as: UTF16.self).last?.utf16.count ?? 0)
    }
}

private extension TextEdit {
    /// The same change with the character before it, or after it, typed again. Nil when there is none on its line, or
    /// when it is a picture or the like.
    func withLetter(in units: [UInt16]) -> TextEdit? {
        if start > 0, units[start - 1] != 10 { return withLetterBefore(in: units) }
        let next = String(decoding: units[end..<Swift.min(units.count, end + 64)], as: UTF16.self).first
        guard let next, !next.isNewline, next != "\u{FFFC}" else { return nil }
        return TextEdit(start: start, length: length + next.utf16.count, text: text + String(next))
    }

    func withLetterBefore(in units: [UInt16]) -> TextEdit? {
        let from = units.character(endingAt: start), letter = String(decoding: units[from..<start], as: UTF16.self)
        guard !letter.isEmpty, letter != "\u{FFFC}" else { return nil }
        return TextEdit(start: from, length: end - from, text: letter + text)
    }
}
