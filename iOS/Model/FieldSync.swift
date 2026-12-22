import Foundation

/// One text field of the Mac as this phone has it: the text both sides agree on, what was typed here since, and the
/// text the box shows, which is the one with the other on it. Only decisions: what to send, and what each word from the
/// Mac changes. `LiveField` does the sending and the waiting. Positions are UTF-16 units.
nonisolated struct FieldSync {
    /// The longest text one edit carries. The Mac holds everyone's input until an edit has landed.
    static let longestPiece = 2000

    let id: Int
    let app: String
    let multiline: Bool
    /// The Mac's text at `revision`, as far as the Mac has said.
    private(set) var synced: String
    private(set) var revision: Int
    /// What the box shows: `synced` with `edits` made on it, one after the other.
    private(set) var text: String
    var selection: TextRange
    /// Typed here and not confirmed yet. Each is made on the text the ones before it leave.
    private(set) var edits: [TextEdit] = []
    /// The first of `edits` was sent and its answer hasn't come.
    private(set) var underWay = false
    /// Nothing goes out until the Mac has said again what the field holds (`opened`).
    private(set) var unsure = false
    private(set) var gone = false

    private var ticket = 0
    /// The revision the edit under way was made on.
    private var base = 0
    /// Times in a row the Mac had to be asked again with no edit landing in between.
    private var doubts = 0

    init(id: Int, app: String, multiline: Bool, text: String, revision: Int, selection: TextRange?) {
        (self.id, self.app, self.multiline, self.revision) = (id, app, multiline, revision)
        (synced, self.text) = (text, text)
        self.selection = selection ?? TextRange(start: text.utf16.count)
    }

    /// Everything typed here is in the Mac's field.
    var settled: Bool { edits.isEmpty && !unsure }

    /// Whether `edits`, just made in this field, turn the text an editor shows into the field's. Not if it still shows
    /// another text, or missed a change.
    func follows(_ shown: String, by edits: [TextEdit]) -> Bool { edits.applied(to: shown)?.isExactly(text) == true }

    // MARK: From the phone

    /// The box holds `new` now.
    mutating func typed(_ new: String, selection: TextRange) {
        self.selection = selection
        guard let edit = TextEdit.between(text, new) else { return }
        text = new
        guard let last = edits.last, !(underWay && edits.count == 1) else { return edits.append(edit) }
        let lastEnd = last.start + last.text.utf16.count
        guard edit.start <= lastEnd, edit.end >= last.start else { return edits.append(edit) }
        // It touches what the last one typed: one edit does both.
        let start = min(last.start, edit.start), end = max(lastEnd, edit.end)
        let joined = TextEdit(start: start, length: end - start - last.growth,
                              text: new.units(from: start, to: end + edit.growth))
        edits.removeLast()
        if joined.length > 0 || !joined.text.isEmpty { edits.append(joined) }
    }

    /// The next edit to send, now under way; nil: none may go now. `answered` takes the ticket back.
    mutating func next() -> (ticket: Int, ask: FieldEditParams)? {
        guard !underWay, !unsure, !gone else { return nil }
        while let first = edits.first {
            guard let after = first.applied(to: synced) else {
                doubt()
                return nil
            }
            // Typed and taken back meanwhile.
            if after.isExactly(synced) {
                edits.removeFirst()
                continue
            }
            split()
            (underWay, base, ticket) = (true, revision, ticket + 1)
            return (ticket, FieldEditParams(id: id, base: revision, edit: edits[0]))
        }
        return nil
    }

    /// Leaves at most `longestPiece` in the first edit, cut between two characters; the rest follows it.
    private mutating func split() {
        let first = edits[0], units = first.text.utf16
        guard units.count > Self.longestPiece else { return }
        var cut = units.index(units.startIndex, offsetBy: Self.longestPiece)
        while cut > units.startIndex, cut.samePosition(in: first.text) == nil { cut = units.index(before: cut) }
        if cut == units.startIndex {
            // One character longer than a piece (letters with thousands of marks): between two of its scalars, then.
            cut = units.index(units.startIndex, offsetBy: Self.longestPiece)
            while cut.samePosition(in: first.text.unicodeScalars) == nil { cut = units.index(before: cut) }
        }
        let piece = String(first.text.unicodeScalars[..<cut]), rest = String(first.text.unicodeScalars[cut...])
        edits[0].text = piece
        edits.insert(TextEdit(start: first.start + piece.utf16.count, length: 0, text: rest), at: 1)
    }

    // MARK: From the Mac

    /// The Mac's answer to the edit with this ticket. Anything but a `WireError` the Mac sent leaves open whether it landed.
    mutating func answered(_ ticket: Int, _ answer: Result<FieldEditResult, Error>) {
        guard ticket == self.ticket, underWay else { return }
        switch answer {
        case let .success(result):
            guard base == revision, landed(at: result.revision) else { return doubt() }
        case let .failure(error):
            // Already waiting to hear what the field holds: that will tell.
            guard !unsure else { return }
            switch (error as? WireError)?.code {
            case WireError.changed.code:
                underWay = false
                if base == revision { doubt() }
            case WireError.unsupported.code:
                underWay = false
                gone = true
            case WireError.badRequest("").code:
                underWay = false
                doubt()
            default:
                doubt()
            }
        }
    }

    /// One change on the Mac. Returns what it changes in the box's text, one after the other.
    mutating func changed(_ edit: TextEdit, revision new: Int) -> [TextEdit] {
        guard !gone, !unsure, new > revision else { return [] }
        // An answer can be overtaken by the change behind it: this one is made on the edit under way.
        if underWay, base == revision, new == revision + 2 { landed(at: revision + 1) }
        guard new == revision + 1, let next = edit.applied(to: synced) else {
            doubt()
            return []
        }
        revision = new
        return shift([edit], to: next)
    }

    /// The field opened (again): this is what it holds. Returns what that changes in the box's text.
    mutating func opened(_ now: String, revision new: Int) -> [TextEdit] {
        guard !gone else { return [] }
        if underWay, didLand(in: now, revision: new) { landed(at: new) }
        // Asked for after a drop: no answer comes any more. Without one it still does.
        if unsure { underWay = false }
        unsure = false
        revision = new
        return shift(Self.changes(from: synced, to: now), to: now)
    }

    mutating func dropped() {
        if !gone { unsure = true }
    }

    mutating func lost() { gone = true }

    @discardableResult
    private mutating func landed(at new: Int) -> Bool {
        guard new >= revision, let next = edits[0].applied(to: synced) else { return false }
        (synced, revision) = (next, new)
        edits.removeFirst()
        underWay = false
        doubts = 0
        return true
    }

    /// The two sides don't fit together: the Mac is asked again, a few times at most.
    private mutating func doubt() {
        unsure = true
        doubts += 1
        if doubts > 3 { gone = true }
    }

    /// Takes in the Mac's changes, which make `now` of `synced`: moves everything typed here over them, and them over what
    /// was typed.
    private mutating func shift(_ changes: [TextEdit], to now: String) -> [TextEdit] {
        guard let (macs, mine) = Self.cross(changes, edits, on: synced), let after = macs.applied(to: text) else {
            doubt()
            return []
        }
        (synced, edits, text) = (now, mine, after)
        for edit in macs { selection = selection.moved(over: edit) }
        return macs
    }

    /// Two rows of edits made on the same text, the Mac's and the phone's: each as it must be after the other. Both ways end
    /// in the same text.
    private static func cross(_ macs: [TextEdit], _ phones: [TextEdit], on text: String) -> (macs: [TextEdit], phones: [TextEdit])? {
        guard let mac = macs.first, let phone = phones.first else { return (macs, phones) }
        if macs.count > 1 {
            guard let one = cross([mac], phones, on: text), let next = mac.applied(to: text),
                  let rest = cross(Array(macs.dropFirst()), one.phones, on: next) else { return nil }
            return (one.macs + rest.macs, rest.phones)
        }
        if phones.count > 1 {
            guard let one = cross(macs, [phone], on: text), let next = phone.applied(to: text),
                  let rest = cross(one.macs, Array(phones.dropFirst()), on: next) else { return nil }
            return (rest.macs, one.phones + rest.phones)
        }
        let after = (mac: mac.rebased(over: phone, macs: true), phone: phone.rebased(over: mac))
        // Apart, they only move.
        if mac.end < phone.start || phone.end < mac.start { return ([after.mac], [after.phone]) }
        guard let withMac = mac.applied(to: text), let withPhone = phone.applied(to: text) else { return nil }
        // Where they meet, the rebased one may write again what the other wrote. Kept that way, it would bring that back
        // after a later edit took it out: only what differs.
        return (after.mac.parts(on: withPhone), after.phone.parts(on: withMac))
    }

    /// Whether the edit under way when the connection dropped is in `now`.
    private func didLand(in now: String, revision new: Int) -> Bool {
        guard base == revision, let after = edits[0].applied(to: synced) else { return false }
        if now.isExactly(after) { return true }
        // One change since, and it isn't this one.
        guard new > revision + 1 else { return false }
        // Others changed it too: it landed if most of its letters are found where they would be, or for one that only takes
        // out, if the text is nearer to one without them.
        let edit = edits[0], letters = edit.text.utf16.count
        if let with = Self.distance(after, now) {
            if letters == 0 { return Self.distance(synced, now).map { with < $0 } ?? false }
            let bare = TextEdit(start: edit.start, length: edit.length, text: "").applied(to: synced) ?? synced
            // Each letter found is one less to put in, and not one more to take out.
            if let without = Self.distance(bare, now) { return without - with > 0 }
        }
        return !edit.text.isEmpty && now.count(of: edit.text) > synced.count(of: edit.text)
    }

    /// How many units differ; nil when so many may that finding out takes long.
    private static func distance(_ a: String, _ b: String) -> Int? {
        guard let edit = TextEdit.between(a, b) else { return 0 }
        let old = Array(a.units(from: edit.start, to: edit.end).utf16), new = Array(edit.text.utf16)
        if old.isEmpty || new.isEmpty { return old.count + new.count }
        guard old.count + new.count <= mostCompared else { return nil }
        return new.difference(from: old).count
    }

    /// Comparing takes the square of this, in the worst case.
    private static let mostCompared = 2000

    /// What makes `b` of `a`, one after the other: each place that changed by itself, so that what was typed here between
    /// two of them stays between them. For a large difference a single change.
    fileprivate static func changes(from a: String, to b: String) -> [TextEdit] {
        guard let whole = TextEdit.between(a, b) else { return [] }
        // Scalars: no change may cut one in half.
        let old = Array(a.units(from: whole.start, to: whole.end).unicodeScalars), new = Array(whole.text.unicodeScalars)
        guard !old.isEmpty, !new.isEmpty, old.count + new.count <= mostCompared else { return [whole] }
        let difference = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var edits: [TextEdit] = [], from = 0, to = 0, at = whole.start
        while from < old.count || to < new.count {
            var length = 0, text = String.UnicodeScalarView()
            while true {
                if removed.contains(from) {
                    length += old[from].utf16.count
                    from += 1
                } else if inserted.contains(to) {
                    text.append(new[to])
                    to += 1
                } else {
                    break
                }
            }
            if length > 0 || !text.isEmpty {
                let edit = TextEdit(start: at, length: length, text: String(text))
                edits.append(edit)
                at += edit.text.utf16.count
            } else {
                at += old[from].utf16.count
                from += 1
                to += 1
            }
        }
        return edits
    }
}

nonisolated extension TextEdit {
    /// The same change of `text`, in as many edits as there are places that differ.
    fileprivate func parts(on text: String) -> [TextEdit] {
        guard length > 0, end <= text.utf16.count else { return length == 0 && self.text.isEmpty ? [] : [self] }
        return FieldSync.changes(from: text.units(from: start, to: end), to: self.text).map {
            TextEdit(start: start + $0.start, length: $0.length, text: $0.text)
        }
    }
}

nonisolated extension [TextEdit] {
    /// The text after all of them, one after the other.
    fileprivate func applied(to text: String) -> String? {
        reduce(text) { text, edit in text.flatMap { edit.applied(to: $0) } }
    }
}

nonisolated extension TextRange {
    /// This cursor or selection once `edit` has happened: at the words it was at. New text at a cursor goes behind it,
    /// and new text at either end of a selection stays out of it.
    func moved(over edit: TextEdit) -> TextRange {
        func place(_ at: Int, stays: Bool) -> Int {
            if at < edit.start || (at == edit.start && (stays || edit.length > 0)) { return at }
            return at >= edit.end ? at + edit.growth : min(at, edit.start + edit.text.utf16.count)
        }
        let from = place(start, stays: length == 0)
        return TextRange(start: from, length: max(0, place(end, stays: true) - from))
    }
}

nonisolated extension String {
    /// The text between two UTF-16 positions.
    fileprivate func units(from start: Int, to end: Int) -> String {
        String(unicodeScalars[String.Index(utf16Offset: start, in: self)..<String.Index(utf16Offset: end, in: self)])
    }

    fileprivate func count(of part: String) -> Int {
        var count = 0, from = startIndex
        while let found = range(of: part, options: .literal, range: from..<endIndex) {
            count += 1
            from = found.upperBound
        }
        return count
    }
}
