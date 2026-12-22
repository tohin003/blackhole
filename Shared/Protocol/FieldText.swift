import Foundation

// The live field: the text field on the Mac that a phone's click landed in, followed and edited from the phone
// (`field.follow`, `field.edit`, `field.close`, the `field` event). All positions are UTF-16 units.

nonisolated public enum LiveFieldLimits {
    /// The longest text the Mac offers or keeps following, in UTF-8 bytes.
    public static let longestText = 100 * 1024
    /// The most one `field.edit` may insert, in UTF-8 bytes. The phone splits a larger paste.
    public static let longestEdit = 16 * 1024
}

/// A stretch of a text: `length` UTF-16 units from `start`. A cursor has the length 0.
nonisolated public struct TextRange: Codable, Sendable, Hashable {
    public var start: Int
    public var length: Int

    public init(start: Int, length: Int = 0) {
        self.start = start
        self.length = length
    }

    public var end: Int { start + length }
}

/// `field.follow`: tell this connection when a click of its own lands in a text field.
nonisolated public struct FieldFollowParams: Codable, Sendable {
    public var enabled: Bool
    /// After a reconnect: the id of the field the phone's box still has open. The Mac opens it again for this
    /// connection, with the text of now, or says it is `gone`.
    public var field: Int?

    public init(enabled: Bool, field: Int? = nil) {
        self.enabled = enabled
        self.field = field
    }
}

/// `field.edit`: taken only when `base` is the field's current revision; answered with `FieldEditResult`.
nonisolated public struct FieldEditParams: Codable, Sendable {
    public var id: Int
    public var base: Int
    public var edit: TextEdit

    public init(id: Int, base: Int, edit: TextEdit) {
        self.id = id
        self.base = base
        self.edit = edit
    }
}

nonisolated public struct FieldEditResult: Codable, Sendable, Hashable {
    /// The revision the edit made.
    public var revision: Int

    public init(revision: Int) { self.revision = revision }
}

/// `field.close`: the box closed; the Mac stops following the field for this connection.
nonisolated public struct FieldCloseParams: Codable, Sendable {
    public var id: Int

    public init(id: Int) { self.id = id }
}

/// The `field` event, one of three: a field opened (`text`, with the rest), one change to it (`edit`, from
/// `revision` - 1), or it can't be followed any more (`gone`).
nonisolated public struct FieldEvent: Codable, Sendable, Hashable {
    /// One field on the Mac, the same number while the hub knows it, also for a second connection.
    public var id: Int
    public var revision: Int
    public var text: String?
    public var selection: TextRange?
    /// The app's name.
    public var app: String?
    /// It takes more than one line.
    public var multiline: Bool?
    public var edit: TextEdit?
    public var gone: Bool?

    public init(id: Int, revision: Int, text: String? = nil, selection: TextRange? = nil, app: String? = nil,
                multiline: Bool? = nil, edit: TextEdit? = nil, gone: Bool? = nil) {
        self.id = id
        self.revision = revision
        self.text = text
        self.selection = selection
        self.app = app
        self.multiline = multiline
        self.edit = edit
        self.gone = gone
    }
}

/// One change to a text: `length` UTF-16 units from `start` replaced by `text`.
nonisolated public struct TextEdit: Codable, Sendable, Hashable {
    public var start: Int
    public var length: Int
    public var text: String

    public init(start: Int, length: Int, text: String) {
        self.start = start
        self.length = length
        self.text = text
    }

    /// The smallest single change that makes `new` of `old`, never cutting a character (a grapheme cluster) of either
    /// in half; nil when they are the same, unit for unit.
    public static func between(_ old: String, _ new: String) -> TextEdit? {
        let a = Array(old.utf16), b = Array(new.utf16)
        guard a != b else { return nil }
        let most = min(a.count, b.count)
        var head = 0
        while head < most, a[head] == b[head] { head += 1 }
        while !(old.startsCharacter(at: head) && new.startsCharacter(at: head)) { head -= 1 }
        var tail = 0
        while tail < most - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        while !(old.startsCharacter(at: a.count - tail) && new.startsCharacter(at: b.count - tail)) { tail -= 1 }
        return TextEdit(start: head, length: a.count - head - tail,
                        text: String(decoding: b[head..<(b.count - tail)], as: UTF16.self))
    }

    /// The text after this change; nil when the range isn't inside it or cuts a surrogate pair in half.
    public func applied(to old: String) -> String? {
        let count = old.utf16.count
        guard start >= 0, length >= 0, start <= count, length <= count - start else { return nil }
        let from = String.Index(utf16Offset: start, in: old), to = String.Index(utf16Offset: start + length, in: old)
        guard from.samePosition(in: old.unicodeScalars) != nil, to.samePosition(in: old.unicodeScalars) != nil else { return nil }
        var units = old.unicodeScalars
        units.replaceSubrange(from..<to, with: text.unicodeScalars)
        return String(units)
    }

    /// This change, made on the same text as `other`, as it must be once `other` has happened. Ranges apart are moved.
    /// Where they overlap, what both delete goes once and what each typed stays. The Mac's text comes first: `other`
    /// is the Mac's change and this one the phone's, or the other way round with `macs: true`. So for the phone's `p`
    /// and the Mac's `m`, `m` then `p.rebased(over: m)` ends in the same text as `p` then `m.rebased(over: p, macs: true)`.
    public func rebased(over other: TextEdit, macs: Bool = false) -> TextEdit {
        let mac = macs ? self : other, phone = macs ? other : self
        if mac.end <= phone.start { return macs ? self : moved(by: other.growth) }
        if phone.end <= mac.start { return macs ? moved(by: other.growth) : self }
        // Both together: the Mac's text, then the phone's, in place of everything either deletes.
        let start = min(self.start, other.start), end = max(self.end, other.end)
        // `other` already put its text there. Only this one's own is typed, unless `other`'s has to move out of the way.
        if macs, end == other.end { return TextEdit(start: start, length: other.start - start, text: text) }
        if !macs, start == other.start {
            return TextEdit(start: start + other.text.utf16.count, length: end - other.end, text: text)
        }
        return TextEdit(start: start, length: end - start + other.growth, text: mac.text + phone.text)
    }

    public var end: Int { start + length }
    /// How much longer the text is after it.
    public var growth: Int { text.utf16.count - length }

    private func moved(by units: Int) -> TextEdit { TextEdit(start: start + units, length: length, text: text) }
}

nonisolated extension String {
    /// The same text unit for unit. `==` calls "é" and "e" with an accent after it equal, although positions differ.
    func isExactly(_ other: String) -> Bool { utf8.elementsEqual(other.utf8) }

    /// Whether a character (a grapheme cluster) starts, or the text ends, at this UTF-16 position.
    fileprivate func startsCharacter(at offset: Int) -> Bool {
        String.Index(utf16Offset: offset, in: self).samePosition(in: self) != nil
    }
}
