import Foundation
import Observation

/// The Mac's text field in the phone's text box: opened by this phone's own click, edited from both sides
/// (`FieldSync` has the rules). One for each Mac's connection. This part sends, waits, and says when the box is there.
/// The text is kept in memory while the box is open, and is never logged.
@Observable
final class LiveField: BoxText {
    /// The three requests; made-up ones in the checks.
    struct Hub {
        var follow: (FieldFollowParams) async throws -> Void
        var edit: (FieldEditParams) async throws -> FieldEditResult
        var close: (FieldCloseParams) async throws -> Void
    }

    /// What arrives from the Mac, taken strictly in turn.
    private enum News {
        case event(FieldEvent), answer(Int, Result<FieldEditResult, Error>), dropped
    }

    /// How long typing is joined into one edit, while none is under way.
    static let joining: Duration = .milliseconds(80)
    /// A second tap this soon makes it a double-click: the box, which moves the picture, waits for it.
    static let doubleTap: Duration = .milliseconds(350)
    /// After this long the person has gone on: the box doesn't come up any more.
    static let tapHolds: Duration = .seconds(3)

    private(set) var field: FieldSync?
    /// The box shows `field`.
    private(set) var isOpen = false
    /// What was in the box when its field went away with the person still in it, or with typing the Mac never got:
    /// an ordinary draft from then on, but not the person's own one.
    private(set) var kept: TextBox?
    private(set) var returning = false
    private(set) var error: String?
    private(set) var done: String?

    @ObservationIgnored var hub: Hub?
    /// Whether the screen has room for a box that opens by itself: no keys, no sheet, no draft being written.
    @ObservationIgnored var mayOpen: () -> Bool = { false }
    /// The editor on screen: shows changes of the Mac's, one after the other, and ends an input method's marked text.
    @ObservationIgnored var show: (([TextEdit], TextRange) -> Void)?
    @ObservationIgnored var commit: (() -> Void)?
    @ObservationIgnored var hasKeyboard = false {
        didSet { if hasKeyboard != oldValue { tidy() } }
    }

    @ObservationIgnored private var composing = false
    @ObservationIgnored private var news: [News] = []
    @ObservationIgnored private var tapped: ContinuousClock.Instant?
    /// The connection is up, as far as anyone knows.
    private(set) var isOnline = false
    @ObservationIgnored private var asks = 0
    /// Counts the fields opened: an answer that comes for an earlier one is nobody's.
    @ObservationIgnored private var openings = 0
    @ObservationIgnored private var join: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    /// The text `kept` started with, when all of it is on the Mac.
    @ObservationIgnored private var arrived: String?

    // MARK: The live screen

    /// The screen is on show over a new connection: the Mac is asked to tell. An older one can't, and that is that.
    func follow() {
        leaving?.cancel()
        take(.dropped)
        isOnline = true
        ask()
    }

    /// The screen went away: what was typed goes out, then the Mac is told.
    func leave() {
        close()
        let closing = closing
        leaving = Task { [weak self] in
            await closing?.value
            guard let self, !Task.isCancelled else { return }
            try? await self.hub?.follow(FieldFollowParams(enabled: false))
        }
    }

    /// The connection ended.
    func dropped() {
        isOnline = false
        take(.dropped)
    }

    private func ask() {
        let id = field?.id
        asks += 1
        let mine = asks
        Task {
            do {
                try await hub?.follow(FieldFollowParams(enabled: true, field: id))
            } catch {
                // It doesn't know the feature (any more), or doesn't answer; a dropped connection asks again by itself.
                guard mine == asks, isOnline, let id, field?.id == id else { return }
                field?.lost()
                tidy()
            }
        }
    }

    // MARK: Taps in the picture

    /// Before a click goes to the Mac: it may end the field that is open, so what was typed there goes first.
    func willClick() async {
        tapped = .now
        // One that was just closed may still be sending.
        guard field?.settled == false else { return }
        if isOpen { commit?() }
        await settle(within: .seconds(2))
        tapped = .now
    }

    // MARK: The box

    var text: String { field?.text ?? "" }
    var app: String { field?.app ?? "" }
    var start: TextRange? { field?.selection }
    var busy: Bool { returning }

    /// What the box holds after a change made in it. `composing`: an input method has marked text in it. Then nothing is
    /// sent, and nothing from the Mac is taken in under it.
    func typed(_ text: String, selection: TextRange, composing: Bool) {
        guard isOpen, field != nil else { return }
        if error != nil || done != nil, field?.text.isExactly(text) == false { (error, done) = (nil, nil) }
        field?.typed(text, selection: selection)
        let ended = self.composing && !composing
        self.composing = composing
        if ended { drain() }
        guard !composing, join == nil, field?.underWay == false, field?.edits.isEmpty == false else { return }
        join = Task { [weak self] in
            try? await Task.sleep(for: Self.joining)
            guard !Task.isCancelled else { return }
            self?.join = nil
            self?.send()
        }
    }

    func moved(to selection: TextRange) {
        if isOpen { field?.selection = selection }
    }

    /// Something else asked of the Mac from the box (its clipboard): `said` once it worked, or why it didn't.
    func run(_ work: () async throws -> Void, said: String? = nil) async {
        guard isOpen, !returning, let id = field?.id else { return }
        (error, done) = (nil, nil)
        var why: String?
        do { try await work() } catch { why = HubClient.describe(error) }
        if isOpen, field?.id == id { (error, done) = (why, why == nil ? said : nil) }
    }

    /// The Mac's clipboard, handed to `insert`, which puts it in the box at the cursor: only while the box still shows the
    /// field it was asked for.
    func bring(from clipboard: () async throws -> String?, insert: (String) -> Void) async {
        let mine = openings
        await run {
            let text = try await clipboard()
            guard isOpen, mine == openings else { return }
            guard let text, !text.isEmpty else { throw WireError.failed("The Mac's clipboard has no text.") }
            insert(text)
        }
    }

    /// Return on the Mac, once it has everything typed here. One at a time.
    func pressReturn(_ press: () async throws -> Void) async {
        guard isOpen, !returning, let id = field?.id else { return }
        commit?()
        (returning, error, done) = (true, nil, nil)
        defer {
            returning = false
            tidy()
        }
        await settle(within: .seconds(30))
        guard field?.id == id, isOpen else { return }
        guard field?.gone == false else {
            error = "The field on the Mac is gone, so Return wasn't pressed."
            return
        }
        guard isOnline, field?.settled == true else {
            error = isOnline ? "The Mac didn't get all of the text, so Return wasn't pressed."
                : "Not connected to this Mac, so Return wasn't pressed."
            return
        }
        do {
            try await press()
        } catch {
            self.error = WireError.isRefusal(error) ? "Return wasn't pressed. \(HubClient.describe(error))"
                : "Return may not have been pressed. Look at the Mac before you try again."
        }
    }

    /// The live field's box closes. The last of the typing still goes to the Mac; what doesn't get there is `kept`.
    func close() {
        if isOpen { commit?() }
        composing = false
        opening?.cancel()
        opening = nil
        (isOpen, error, done) = (false, nil, nil)
        // A field that was only on its way to being opened isn't any more.
        tapped = nil
        drain()
        guard field != nil, closing == nil else { return }
        // Nothing can be sent: kept at once, so the box doesn't go and come back.
        guard isOnline else { return finish() }
        closing = Task { [weak self] in
            await self?.settle(within: .seconds(5))
            guard let self else { return }
            self.closing = nil
            if !self.isOpen { self.finish() }
        }
    }

    /// The person throws away what was kept.
    func discard() { (kept, arrived) = (nil, nil) }

    /// The end of a closed field, with all of its typing on the Mac or not.
    private func finish() {
        guard let field else { return }
        if !field.edits.isEmpty { keep(field, Self.notAllArrived) }
        forget()
        refuse(field.id)
        // What waited for an answer in it.
        drain()
    }

    private static let notAllArrived = "The Mac didn't get all of this text. It is kept here."

    private func keep(_ field: FieldSync, _ note: String) {
        guard !field.text.isEmpty else { return }
        let box = TextBox()
        box.text = field.text
        box.start = field.selection
        box.note = note
        (kept, arrived) = (box, nil)
    }

    // MARK: News from the Mac

    func received(_ event: FieldEvent) { take(.event(event)) }

    private func take(_ one: News) {
        news.append(one)
        drain()
    }

    private func drain() {
        while !composing, let next = news.first {
            if case let .event(event) = next, event.text != nil, event.id != field?.id {
                if let field, field.underWay, !field.unsure {
                    // Another field opens while an edit in this one has no answer yet. The answer came first, or is close
                    // behind: it tells whether everything typed here has arrived.
                    guard let index = news.firstIndex(where: { if case .answer = $0 { true } else { false } }) else { return }
                    handle(news.remove(at: index))
                    continue
                }
                if !isOpen, let tapped, .now < tapped + Self.doubleTap {
                    opening = opening ?? Task { [weak self] in
                        try? await Task.sleep(until: tapped + Self.doubleTap)
                        guard !Task.isCancelled else { return }
                        self?.opening = nil
                        self?.drain()
                    }
                    return
                }
            }
            news.removeFirst()
            handle(next)
        }
        tidy()
        send()
    }

    private func handle(_ one: News) {
        switch one {
        case .dropped:
            field?.dropped()
        case let .answer(ticket, answer):
            sync { field in
                field.answered(ticket, answer)
                return []
            }
        case let .event(event):
            if event.id != field?.id {
                if let text = event.text { open(event, text) }
            } else if event.gone == true {
                field?.lost()
            } else if let text = event.text {
                sync { $0.opened(text, revision: event.revision) }
                if !isOpen, isWanted { (isOpen, kept, arrived) = (true, nil, nil) }
            } else if let edit = event.edit {
                sync { $0.changed(edit, revision: event.revision) }
            }
        }
    }

    /// Lets `change` at the field, shows what it did, and asks the Mac again if the two no longer fit together.
    private func sync(_ change: (inout FieldSync) -> [TextEdit]) {
        guard field != nil else { return }
        let sure = field?.unsure == false
        let edits = change(&field!)
        if !edits.isEmpty, isOpen, let field { show?(edits, field.selection) }
        if sure, isOnline, let field, field.unsure, !field.gone { ask() }
    }

    /// The person's own tap was a moment ago, and there is room.
    private var isWanted: Bool {
        guard let tapped, .now - tapped < Self.tapHolds else { return false }
        if let kept, !kept.text.isEmpty, arrived.map(kept.text.isExactly) != true { return false }
        return mayOpen()
    }

    private func open(_ event: FieldEvent, _ text: String) {
        if let field, !field.edits.isEmpty {
            // Its field is closed on the Mac now, and not all of the typing got there: the text stays in view.
            self.field?.lost()
            return refuse(event.id)
        }
        guard isOpen || isWanted else { return refuse(event.id) }
        openings += 1
        field = FieldSync(id: event.id, app: event.app ?? "the Mac", multiline: event.multiline ?? true, text: text,
                          revision: event.revision, selection: event.selection)
        (isOpen, kept, arrived, error, done) = (true, nil, nil, nil, nil)
    }

    private func refuse(_ id: Int) {
        Task { try? await hub?.close(FieldCloseParams(id: id)) }
    }

    /// A field that is gone: its box closes without a word, unless the person is in it or the Mac didn't get everything.
    private func tidy() {
        if let kept, let arrived, !hasKeyboard, kept.text.isExactly(arrived), !kept.busy {
            (self.kept, self.arrived) = (nil, nil)
        }
        guard let field, field.gone, !returning, !composing, !field.underWay || field.unsure else { return }
        let whole = field.edits.isEmpty && !field.underWay
        if isOpen, hasKeyboard || !whole || error != nil {
            keep(field, error.map { "\($0) Your text is kept here." } ?? "The field on the Mac is gone. Your text is kept here.")
            arrived = whole && error == nil ? field.text : nil
        } else if !whole {
            keep(field, Self.notAllArrived)
        }
        forget()
    }

    private func forget() {
        join?.cancel()
        join = nil
        (field, isOpen, error, done) = (nil, false, nil, nil)
    }

    // MARK: Sending

    private func send() {
        guard !composing, let hub, let (ticket, ask) = field?.next() else { return }
        join?.cancel()
        join = nil
        let mine = openings
        Task {
            let answer: Result<FieldEditResult, Error>
            do { answer = .success(try await hub.edit(ask)) } catch { answer = .failure(error) }
            if mine == openings { take(.answer(ticket, answer)) }
        }
    }

    /// Sends what waits, and returns once the Mac has all of it, it can't get it, or the time is up.
    private func settle(within limit: Duration) async {
        send()
        let end = ContinuousClock.now + limit
        while let field, isOnline, field.gone ? field.underWay && !field.unsure : !field.settled, .now < end {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
