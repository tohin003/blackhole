import Foundation
import Observation

/// What the text box shows and changes: the ordinary draft (`TextBox`), or a field on the Mac (`LiveField`).
protocol BoxText: AnyObject {
    var text: String { get }
    /// Where the cursor is when the box comes up with this text; nil: at its end.
    var start: TextRange? { get }
    /// Typing is held still: the text is on its way.
    var busy: Bool { get }
    /// The person changed the text. `composing`: an input method has marked text in it.
    func typed(_ text: String, selection: TextRange, composing: Bool)
    /// The person moved the cursor.
    func moved(to selection: TextRange)
}

/// The text box's draft for one Mac, and sending it. Kept in memory on that Mac's connection, so it outlives the sheet
/// and the screen; never on disk.
@Observable
final class TextBox: BoxText {
    enum Send { case insert, insertAndReturn, type, copy }
    /// What a send asks of the Mac, one at a time, each answered before the next.
    enum Step: Equatable {
        case clipboard(String), paste, pressReturn, type(String)
    }

    /// The hub's `HubServer.maximumMessageSize`: a larger message drops the connection.
    static let largestMessage = 1024 * 1024

    var text = "" {
        didSet { if !text.isEmpty { done = nil } }
    }
    private(set) var busy = false
    private(set) var error: String?
    private(set) var done: String?
    /// Why this text is here, until it is sent (`LiveField.kept`).
    var note: String?
    @ObservationIgnored var start: TextRange?
    /// Counts the times the person asked for the box with the keyboard up, and how many of them the editor has answered.
    private(set) var keyboardAsks = 0
    @ObservationIgnored var keyboardGiven = 0

    func typed(_ text: String, selection: TextRange, composing: Bool) {
        if !self.text.isExactly(text) { self.text = text }
    }

    func moved(to selection: TextRange) {}

    /// Nothing in it, and nothing on its way.
    var isIdle: Bool { text.isEmpty && !busy }

    func askForKeyboard() { keyboardAsks += 1 }

    /// Whether `text` fits in one `mac.clipboard.set`, as encoded (a newline or a quote takes two bytes).
    static func fits(_ text: String) -> Bool {
        guard let params = try? JSONValue(encoding: ClipboardText(text: text)),
              let data = try? WireCoding.encoder.encode(ClientFrame(id: Int.max, method: Method.macClipboardSet, params: params))
        else { return false }
        return data.count <= largestMessage
    }

    /// Sends the draft, and clears it once the Mac has taken all of it. One send at a time: a second tap does nothing.
    func send(_ how: Send, perform: (Step) async throws -> Void) async {
        let sent = text
        guard !busy, !sent.isEmpty else { return }
        (error, done) = (nil, nil)
        if how != .type, !Self.fits(sent) {
            error = "Too long to send at once: the Mac takes up to 1 MB. Send it in parts, or type it key by key."
            return
        }
        busy = true
        defer { busy = false }
        var inserted = false
        do {
            switch how {
            case .insert, .insertAndReturn:
                try await perform(.clipboard(sent))
                try await perform(.paste)
                inserted = true
                if how == .insertAndReturn { try await perform(.pressReturn) }
            case .type:
                // The Mac types "\n" as Return; a "\r" before it would be typed too.
                for piece in MacKeyboard.pieces(of: sent.replacingOccurrences(of: "\r\n", with: "\n")) {
                    try await perform(.type(piece))
                    inserted = true
                }
            case .copy:
                try await perform(.clipboard(sent))
            }
            if text == sent { text = "" }
            note = nil
            done = how == .copy ? "On the Mac's clipboard." : how == .type ? "Typed on the Mac." : "Inserted on the Mac."
        } catch {
            let why = HubClient.describe(error)
            self.error = !inserted ? why
                : how == .type ? "Only part of it was typed. \(why)" : "The text was inserted, but Return wasn't pressed. \(why)"
        }
    }

    /// The Mac's clipboard, handed to `insert`, which puts it in the box at the cursor.
    func bring(from clipboard: () async throws -> String?, insert: (String) -> Void) async {
        guard !busy else { return }
        (error, done) = (nil, nil)
        busy = true
        defer { busy = false }
        do {
            guard let text = try await clipboard(), !text.isEmpty else {
                error = "The Mac's clipboard has no text."
                return
            }
            insert(text)
        } catch {
            self.error = HubClient.describe(error)
        }
    }
}
