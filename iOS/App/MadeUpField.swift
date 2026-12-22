#if DEBUG
import Foundation

/// The Mac's half of a live field, made up: the hub's rules (`docs/protocol.md`, "The live field") for one field, with
/// no Mac, for the logic checks and the layout harness.
nonisolated struct MadeUpField {
    var id = 7
    var app = "Notes"
    var multiline = true
    private(set) var text: String
    private(set) var revision = 1
    /// What the app makes of its text after each edit (a phone number put in form).
    var remake: ((String) -> String)?
    /// Whether edits go in.
    var takesEdits = true
    var isGone = false

    init(_ text: String) { self.text = text }

    func opening(_ selection: TextRange? = nil) -> FieldEvent {
        FieldEvent(id: id, revision: revision, text: text, selection: selection, app: app, multiline: multiline)
    }

    var gone: FieldEvent { FieldEvent(id: id, revision: revision, gone: true) }

    /// The text changes on the Mac.
    mutating func set(_ new: String) -> FieldEvent? {
        guard let edit = TextEdit.between(text, new) else { return nil }
        text = new
        revision += 1
        return FieldEvent(id: id, revision: revision, edit: edit)
    }

    /// The answer, and the event behind it.
    mutating func edit(_ ask: FieldEditParams) -> (Result<FieldEditResult, Error>, FieldEvent?) {
        guard ask.id == id, !isGone, takesEdits else { return (.failure(WireError.unsupported), nil) }
        guard ask.edit.text.utf8.count <= LiveFieldLimits.longestEdit else { return (.failure(WireError.badRequest("too large")), nil) }
        guard ask.base == revision else { return (.failure(WireError.changed), nil) }
        guard let new = ask.edit.applied(to: text) else { return (.failure(WireError.badRequest("range")), nil) }
        guard set(new) != nil else { return (.success(FieldEditResult(revision: revision)), nil) }
        let answer = FieldEditResult(revision: revision)
        return (.success(answer), remake.flatMap { set($0(text)) })
    }

    /// Reached again on a new connection: the number may go up without a change.
    mutating func reopened(_ asked: Int) -> FieldEvent {
        guard asked == id, !isGone else { return FieldEvent(id: asked, revision: 0, gone: true) }
        revision += 1
        return opening()
    }
}

/// A made-up Mac at the end of a slow link, which keeps the order in each direction, for a real `LiveField`.
final class MadeUpFieldMac {
    var field: MadeUpField
    /// One way.
    var delay: Duration
    /// Doesn't know `field.follow`.
    var old = false
    /// Answers no edit, as a link that is dying.
    var mute = false
    private(set) var edits: [FieldEditParams] = []
    private(set) var follows: [FieldFollowParams] = []
    private(set) var closes: [Int] = []
    private let live: LiveField
    private var up = Line(), down = Line()
    private var waiting: [Int: CheckedContinuation<FieldEditResult, Error>] = [:]
    private var asked = 0

    /// One direction of the link: everything arrives after the delay, in order.
    private final class Line {
        private var queue: [(due: ContinuousClock.Instant, work: () -> Void)] = []
        private var running: Task<Void, Never>?

        func send(after delay: Duration, _ work: @escaping () -> Void) {
            queue.append((.now + delay, work))
            guard running == nil else { return }
            running = Task {
                while let next = queue.first {
                    try? await Task.sleep(until: next.due)
                    guard !Task.isCancelled else { return }
                    queue.removeFirst()
                    next.work()
                }
                running = nil
            }
        }

        func cut() {
            running?.cancel()
            running = nil
            queue = []
        }
    }

    init(_ live: LiveField, text: String, delay: Duration = .milliseconds(5)) {
        (self.live, self.delay, field) = (live, delay, MadeUpField(text))
        live.hub = LiveField.Hub(follow: { [weak self] in try await self?.follow($0) },
                                 edit: { [weak self] in try await self?.edit($0) ?? FieldEditResult(revision: 0) },
                                 close: { [weak self] in self?.closes.append($0.id) })
    }

    private func follow(_ ask: FieldFollowParams) async throws {
        follows.append(ask)
        if old { throw WireError.badRequest("field.follow") }
        if let id = ask.field, ask.enabled { up.send(after: delay) { self.tell(self.field.reopened(id)) } }
    }

    private func edit(_ ask: FieldEditParams) async throws -> FieldEditResult {
        asked += 1
        let number = asked
        return try await withCheckedThrowingContinuation { waiter in
            waiting[number] = waiter
            up.send(after: delay) {
                self.edits.append(ask)
                let (answer, behind) = self.field.edit(ask)
                guard !self.mute else { return }
                self.down.send(after: self.delay) { self.waiting.removeValue(forKey: number)?.resume(with: answer) }
                if let behind { self.tell(behind) }
            }
        }
    }

    func tell(_ event: FieldEvent?) {
        guard let event else { return }
        down.send(after: delay) { self.live.received(event) }
    }

    /// The phone's click landed in the field.
    func click(_ selection: TextRange? = nil) { up.send(after: delay) { self.tell(self.field.opening(selection)) } }

    func change(to text: String) { tell(field.set(text)) }

    func goes() {
        field.isGone = true
        tell(field.gone)
    }

    /// The connection drops: what is on the link never arrives, in either direction.
    func drop() {
        up.cut()
        down.cut()
        let failed = waiting
        waiting = [:]
        for waiter in failed.values { waiter.resume(throwing: WireError.unanswered("The connection dropped.")) }
        live.dropped()
    }
}
#endif
