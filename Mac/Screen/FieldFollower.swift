import Foundation

/// The live field: when a phone's click lands in a text field on the Mac, it sends that phone the field's text, keeps
/// it up to date, and types the phone's edits into the field.
///
/// Everything here runs on a queue of its own, as every look at a field waits for another app. An edit first gets its
/// turn on `MacInput`'s queue, so no phone's click or key comes in between; that turn has a limit. Nothing is observed,
/// or switched on in any app, while no phone follows. No text goes to the log.
final class FieldFollower: @unchecked Sendable {
    private let fields: MacFields
    private let input: MacInput
    private let queue: DispatchQueue
    private let after: (Duration, @escaping () -> Void) -> Void
    private let clock: FieldClock
    private let tell: (UUID, FieldEvent) -> Void
    private let log: (String) -> Void

    /// A field some phone's box has open.
    private final class Open {
        let id: Int
        let field: MacTextField
        let facts: FieldFacts
        let app: String
        /// What the phones were last told it holds.
        var text: String
        var revision: Int
        var caret: FieldCaret?
        /// An edit has landed before: one that changes nothing is the app's own answer, not a field that can't be written.
        var takesEdits = false
        var watch: FieldWatch?
        /// A look is due already: more signals add nothing.
        var lookDue = false, focusDue = false

        init(id: Int, field: MacTextField, facts: FieldFacts, app: String, text: String, revision: Int) {
            (self.id, self.field, self.facts, self.app, self.text, self.revision) = (id, field, facts, app, text, revision)
        }
    }

    // On `queue`:
    private var following: Set<UUID> = []
    private var open: [Int: Open] = [:]
    /// The field each phone's box has open.
    private var boxes: [UUID: Int] = [:]
    /// The last few fields that were open, for a phone that reconnects: which element had which number. Not their text.
    private var known: [(id: Int, field: MacTextField, revision: Int)] = []
    private static let remembered = 4
    /// Each phone's newest click; an older one is no longer looked into.
    private var clicks: [UUID: Int] = [:]
    private var clickCount = 0
    /// Not from 1 each time the hub starts, or a phone's old number could name another field.
    private var nextID = Int.random(in: 1...1_000_000_000)
    /// The apps that were asked for their accessibility tree.
    private var awake: Set<pid_t> = []

    /// When to look for the clicked field, counted from the click's release. The app needs a moment to move the
    /// keyboard and the cursor.
    static let looks: [Duration] = [40, 80, 150, 250, 400].map { .milliseconds($0) }
    /// And further, while the app says nothing has the keyboard: it may be building its tree (about 2 s in Electron).
    static let patientLooks: [Duration] = [700, 1000, 1500, 2000, 2500].map { .milliseconds($0) }
    /// Signals come in bursts; one look answers them all.
    static let joining: Duration = .milliseconds(15)

    /// `tell` sends a phone an event. It and an edit's `reply` are called on this object's queue, in the order they
    /// have to reach the phone. `after` runs work on `queue` after a while.
    init(fields: MacFields, input: MacInput, queue: DispatchQueue = DispatchQueue(label: "blackhole.field", qos: .userInteractive),
         after: ((Duration, @escaping () -> Void) -> Void)? = nil, clock: FieldClock = .real,
         log: @escaping (String) -> Void = { Log.info($0) }, tell: @escaping (UUID, FieldEvent) -> Void) {
        self.fields = fields
        self.input = input
        self.queue = queue
        self.after = after ?? { delay, work in queue.asyncAfter(deadline: .now() + delay / .seconds(1), execute: work) }
        self.clock = clock
        self.log = log
        self.tell = tell
    }

    // MARK: From the phones

    /// `field.follow`. `field`: the one its box still has open, after a reconnect.
    func follow(_ phone: UUID, _ enabled: Bool, field id: Int? = nil) {
        queue.async { [self] in
            guard enabled else { return leave(phone) }
            following.insert(phone)
            if following.count == 1 {
                fields.watchFront { [weak self, queue] in queue.async { self?.frontChanged() } }
                wakeFront()
            }
            if let id { reopen(id, for: phone) }
        }
    }

    /// The connection closed.
    func phoneLeft(_ phone: UUID) {
        queue.async { self.leave(phone) }
    }

    /// `field.close`.
    func close(_ id: Int, by phone: UUID) {
        queue.async {
            guard self.boxes[phone] == id else { return }
            self.boxes[phone] = nil
            self.closeUnused()
        }
    }

    /// A phone's click has been posted.
    func clicked(_ phone: UUID, at point: CGPoint) {
        queue.async {
            guard self.following.contains(phone) else { return }
            self.clickCount += 1
            self.clicks[phone] = self.clickCount
            self.look(for: phone, click: self.clickCount, at: point, try: 0)
        }
    }

    /// `field.edit`, in turn with everything the phones send. Not answered if the phone leaves before.
    func edit(_ ask: FieldEditParams, by phone: UUID, reply: @escaping (Result<FieldEditResult, WireError>) -> Void) {
        guard ask.edit.text.utf8.count <= LiveFieldLimits.longestEdit else {
            queue.async { reply(.failure(.badRequest("field.edit takes at most \(LiveFieldLimits.longestEdit) bytes at a time."))) }
            return
        }
        input.turn(for: phone, limit: FieldWriter.limit(for: ask.edit)) { turn in
            self.queue.async {
                self.apply(ask, by: phone, in: turn, reply: reply)
                turn.end()
            }
        }
    }

    /// The hub is quitting: everything is taken down before it returns.
    func letGo() {
        queue.sync { Array(following).forEach(leave) }
    }

    /// Waits until everything handed in so far is done (the tests).
    func sync() {
        queue.sync {}
    }

    // MARK: Offering a field

    private func look(for phone: UUID, click: Int, at point: CGPoint, try count: Int) {
        let times = Self.looks + Self.patientLooks
        guard count < times.count else { return }
        after(times[count] - (count > 0 ? times[count - 1] : .zero)) { [weak self] in
            guard let self, self.clicks[phone] == click, self.following.contains(phone) else { return }
            var again = count + 1 < Self.looks.count
            switch self.fields.focused() {
            case .hub:
                return
            case let .none(pid):
                self.wake(pid)
                again = true
            case let .field(field):
                if self.offer(field, to: phone, clickedAt: point) { return }
            }
            if again { self.look(for: phone, click: click, at: point, try: count + 1) }
        }
    }

    /// Opens the field on the phone if it is the clicked one. False: not that one, or not yet.
    private func offer(_ field: MacTextField, to phone: UUID, clickedAt point: CGPoint) -> Bool {
        guard let facts = field.facts(), facts.frame.contains(point), Self.roles.contains(facts.role) else { return false }
        if let why = Self.refusal(facts) {
            log("field: a field in \(field.appName) not offered (\(why))")
            return true
        }
        return show(field, facts, to: phone, as: known.first { $0.field.isSame(as: field) }.map { ($0.id, $0.revision) })
    }

    private static let roles = ["AXTextField", "AXTextArea"]

    /// Why a field isn't followed, by what it is; its text hasn't been read. Nil: nothing speaks against it.
    static func refusal(_ facts: FieldFacts) -> String? {
        if !roles.contains(facts.role) { return "not a text field" }
        if facts.subrole == "AXSecureTextField" { return "a password" }
        if !facts.settable { return "it can't be changed" }
        let editors = ["native-edit-context", "inputarea", "monaco-mouse-cursor-text", "xterm-helper-textarea", "cm-content"]
        if facts.classes.contains(where: editors.contains) { return "a code editor or terminal" }
        return nil
    }

    /// Why a text can't be followed.
    static func refusal(of text: String, _ facts: FieldFacts) -> String? {
        if text.utf8.count > LiveFieldLimits.longestText { return "too long" }
        // A cut that would halve a character stops one short.
        if facts.engine == .chromium, (FieldWriter.chromiumCut - 1...FieldWriter.chromiumCut).contains(text.utf16.count) {
            return "maybe longer than the app says"
        }
        return nil
    }

    /// Opens a field's box on a phone. False when its app doesn't answer.
    private func show(_ field: MacTextField, _ facts: FieldFacts, to phone: UUID, as before: (id: Int, revision: Int)?) -> Bool {
        if let one = open.values.first(where: { $0.field.isSame(as: field) }) {
            // Another phone has it, or this one clicked again: first what changed meanwhile, to everyone.
            guard case let .text(now) = refresh(one) else { return false }
            show(one, now, to: phone)
            return true
        }
        let app = field.appName
        let one = Open(id: before?.id ?? nextID, field: field, facts: facts, app: app, text: "", revision: (before?.revision ?? 0) + 1)
        // Watched first, so no change is lost between the look and the watch.
        one.watch = fields.watch(field) { [weak self, weak one] signal in
            self?.queue.async { if let self, let one { self.signalled(one, signal) } }
        }
        guard one.watch != nil else {
            log("field: a field in \(app) not offered (its app doesn't tell of changes)")
            return true
        }
        guard case let .text(now) = field.look() else {
            one.watch?.stop()
            return false
        }
        if let why = Self.refusal(of: now.text, facts) {
            one.watch?.stop()
            log("field: a field in \(app) not offered (\(why))")
            return true
        }
        if before == nil { nextID += 1 }
        known.removeAll { $0.id == one.id }
        one.text = now.text
        open[one.id] = one
        log("field: a field in \(app) opened")
        show(one, now, to: phone)
        return true
    }

    private func show(_ one: Open, _ now: FieldText, to phone: UUID) {
        boxes[phone] = one.id
        closeUnused()
        tell(phone, FieldEvent(id: one.id, revision: one.revision, text: now.text, selection: now.selection, app: one.app,
                               multiline: one.facts.multiline))
    }

    /// A phone is back on a new connection and its box still has this field open.
    private func reopen(_ id: Int, for phone: UUID) {
        let before = known.first { $0.id == id }
        if fields.front != nil, let field = open[id]?.field ?? before?.field, field.isFocused() == true,
           let facts = field.facts(), Self.refusal(facts) == nil,
           show(field, facts, to: phone, as: before.map { ($0.id, $0.revision) }), boxes[phone] == id { return }
        tell(phone, FieldEvent(id: id, revision: open[id]?.revision ?? before?.revision ?? 0, gone: true))
    }

    // MARK: What changes on the Mac

    private func signalled(_ one: Open, _ signal: FieldSignal) {
        guard open[one.id] === one else { return }
        switch signal {
        case .changed: lookSoon(one)
        case .focus: checkFocusSoon(one)
        }
    }

    /// One look for all the signals of the next moment. An app that doesn't answer is asked a few times more.
    private func lookSoon(_ one: Open, in delay: Duration = joining, tries: Int = 5) {
        guard !one.lookDue else { return }
        one.lookDue = true
        after(delay) { [weak self, weak one] in
            guard let self, let one, self.open[one.id] === one else { return }
            one.lookDue = false
            guard self.refresh(one) == .busy else { return }
            if tries > 1 { self.lookSoon(one, in: .milliseconds(200), tries: tries - 1) } else { self.gone(one) }
        }
    }

    /// The keyboard may leave a field for a moment while its app draws it again: it is gone when it isn't back soon.
    private func checkFocusSoon(_ one: Open, in delay: Duration = .milliseconds(30), last: Bool = false) {
        guard !one.focusDue else { return }
        one.focusDue = true
        after(delay) { [weak self, weak one] in
            guard let self, let one, self.open[one.id] === one else { return }
            one.focusDue = false
            switch one.field.isFocused() {
            case true?: self.lookSoon(one)
            case nil where !last, false? where !last: self.checkFocusSoon(one, in: .milliseconds(200), last: true)
            default: self.gone(one)
            }
        }
    }

    /// Reads the field and tells its phones what changed.
    @discardableResult
    private func refresh(_ one: Open) -> FieldLook {
        let look = one.field.look()
        switch look {
        case .busy: break
        case .gone: gone(one)
        case let .text(now):
            changed(one, to: now.text)
            if Self.refusal(of: now.text, one.facts) != nil {
                gone(one)
                return .gone
            }
        }
        return look
    }

    /// The next revision, if the text is another one; `except` knows already.
    private func changed(_ one: Open, to text: String, except: UUID? = nil) {
        guard let edit = TextEdit.between(one.text, text) else { return }
        one.text = text
        one.revision += 1
        for phone in phones(of: one) where phone != except {
            tell(phone, FieldEvent(id: one.id, revision: one.revision, edit: edit))
        }
    }

    private func phones(of one: Open) -> [UUID] { boxes.filter { $0.value == one.id }.map(\.key) }

    // MARK: Edits

    private func apply(_ ask: FieldEditParams, by phone: UUID, in turn: InputTurn,
                       reply: (Result<FieldEditResult, WireError>) -> Void) {
        guard let one = open[ask.id], boxes[phone] == ask.id else { return reply(.failure(.unsupported)) }
        func refuse() {
            gone(one)
            reply(.failure(.unsupported))
        }
        // The hub is in front: someone at the Mac is unlocking.
        guard fields.front != nil else { return refuse() }
        guard case let .text(now) = refresh(one) else { return refuse() }
        guard ask.base == one.revision else { return reply(.failure(.changed)) }
        guard let expected = ask.edit.applied(to: now.text) else {
            return reply(.failure(.badRequest("field.edit: the range isn't in the text.")))
        }
        guard !expected.isExactly(now.text) else { return reply(.success(FieldEditResult(revision: one.revision))) }
        var writer = FieldWriter(field: one.field, facts: one.facts, inFront: { [fields] in
            fields.front == one.field.pid && one.field.isFocused() == true
        }, post: turn.post, clock: clock, caret: one.caret)
        let outcome = writer.write(ask.edit, on: now, expected: expected)
        one.caret = writer.caret
        switch outcome {
        // Cut short: the phone keeps its whole text, as an event with what the field holds would take the rest away.
        case .refused, .cut, .gone:
            refuse()
        case .nothing where !one.takesEdits:
            refuse()
        case .landed, .became, .nothing:
            one.takesEdits = true
            changed(one, to: expected, except: phone)
            reply(.success(FieldEditResult(revision: one.revision)))
            // What the app made of it: nothing, for a letter in a phone number.
            switch outcome {
            case .landed: break
            case let .became(text): changed(one, to: text)
            default: changed(one, to: now.text)
            }
            if Self.refusal(of: one.text, one.facts) != nil { gone(one) }
        }
    }

    // MARK: Ending

    /// The field can't be followed any more: its phones are told, and it is forgotten.
    private func gone(_ one: Open) {
        guard open[one.id] === one else { return }
        let phones = phones(of: one)
        phones.forEach { boxes[$0] = nil }
        closeUnused()
        known.removeAll { $0.id == one.id }
        for phone in phones { tell(phone, FieldEvent(id: one.id, revision: one.revision, gone: true)) }
    }

    private func leave(_ phone: UUID) {
        guard following.remove(phone) != nil else { return }
        clicks[phone] = nil
        boxes[phone] = nil
        closeUnused()
        guard following.isEmpty else { return }
        fields.watchFront(nil)
        for pid in awake { _ = fields.wake(pid, false) }
        awake = []
    }

    /// Stops watching the fields no phone's box has open.
    private func closeUnused() {
        for one in open.values where !boxes.values.contains(one.id) {
            one.watch?.stop()
            open[one.id] = nil
            known.insert((one.id, one.field, one.revision), at: 0)
            log("field: a field in \(one.app) closed")
        }
        known = Array(known.prefix(Self.remembered))
    }

    // MARK: The app in front

    /// Another app came to the front. One that quit says nothing of its fields: they are looked at.
    private func frontChanged() {
        guard !following.isEmpty else { return }
        wakeFront()
        open.values.forEach { checkFocusSoon($0) }
    }

    /// An Electron app builds its tree in about two seconds: asked for as soon as it is in front, it is there by the click.
    /// One that has its tree already isn't asked: another program (an agent) uses it, and must not lose it when we let go.
    private func wakeFront() {
        if let pid = fields.front, fields.sleepsUntilAsked(pid), case .none = fields.focused() { wake(pid) }
    }

    private func wake(_ pid: pid_t) {
        guard !awake.contains(pid), fields.wake(pid, true) else { return }
        awake.insert(pid)
    }
}
