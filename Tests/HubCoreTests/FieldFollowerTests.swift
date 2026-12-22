import ApplicationServices
import Foundation
import Testing

/// The live field on made-up apps and a clock moved by hand: nothing here asks a real app or posts a key.
@Suite("Live field")
struct FieldFollowerTests {
    /// Time, moved by hand. The hub's waits move it too, and what is planned for a moment happens when it gets there.
    final class Time: @unchecked Sendable {
        private let lock = NSLock()
        private var clock = Duration.zero
        private var plans: [(due: Duration, work: () -> Void)] = []
        /// What `FieldFollower` wants done later, on its queue.
        private var later: [(due: Duration, work: () -> Void)] = []
        var now: Duration { lock.withLock { clock } }

        func sleep(_ time: Duration) {
            let due = lock.withLock {
                clock += time
                let due = plans.filter { $0.due <= clock }
                plans.removeAll { $0.due <= clock }
                return due
            }
            due.forEach { $0.work() }
        }
        func plan(in time: Duration, _ work: @escaping () -> Void) { lock.withLock { plans.append((clock + time, work)) } }
        func after(_ time: Duration, _ work: @escaping () -> Void) { lock.withLock { later.append((clock + time, work)) } }
        var waiting: Int { lock.withLock { later.count } }

        func next(by end: Duration) -> (() -> Void)? {
            lock.withLock {
                guard let index = later.indices.min(by: { later[$0].due < later[$1].due }), later[index].due <= end else {
                    clock = max(clock, end)
                    return nil
                }
                clock = max(clock, later[index].due)
                return later.remove(at: index).work
            }
        }
    }

    class Field: MacTextField, @unchecked Sendable {
        let pid: pid_t
        let appName = "Editor"
        var known: FieldFacts?
        var text: String
        var selection = TextRange(start: 0)
        let time: Time
        /// How long a write takes to show.
        var lag = Duration.zero
        /// Writes do nothing, whatever the app says.
        var deaf = false
        /// A page whose lines are blocks: positions don't count the new lines.
        var blocks = false
        /// What the app makes of a text.
        var remake: (String) -> String = { $0 }
        var answers = FieldLook.text(FieldText(text: "", selection: TextRange(start: 0)))
        var focused: Bool? = true
        var looks = 0, writes = 0
        var signal: ((FieldSignal) -> Void)?
        /// After each key.
        var pressed: () -> Void = {}

        init(_ text: String, _ engine: FieldFacts.Engine = .native, role: String = "AXTextArea", pid: pid_t = 7, time: Time) {
            self.text = text
            self.time = time
            self.pid = pid
            known = FieldFacts(role: role, engine: engine, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        }

        func isSame(as other: MacTextField) -> Bool { other === self }
        func facts() -> FieldFacts? { known }
        func look() -> FieldLook {
            looks += 1
            guard case .text = answers else { return answers }
            return .text(FieldText(text: text, selection: selection))
        }
        func isFocused() -> Bool? { focused }

        /// Where a position is in the text: the n-th letter, or the end.
        private func place(_ position: Int) -> Int? {
            guard blocks else { return position <= text.utf16.count ? position : nil }
            let letters = Array(text.utf16).enumerated().filter { $0.element != 10 }.map(\.offset)
            return position < letters.count ? letters[position] : position == letters.count ? text.utf16.count : nil
        }
        func select(_ range: TextRange) {
            guard let start = place(range.start), let end = place(range.end) else { return }
            selection = TextRange(start: start, length: end - start)
        }
        func selectedText() -> String? {
            let selected = part(selection)
            return blocks ? selected.replacingOccurrences(of: "\n", with: "") : selected
        }
        func text(in range: TextRange) -> String? { range.end <= text.utf16.count ? part(range) : nil }
        private func part(_ range: TextRange) -> String {
            (text as NSString).substring(with: NSRange(location: range.start, length: range.length))
        }

        func replaceSelection(with new: String) { if known?.engine == .native { write(new) } }
        func replace(_ range: TextRange, with new: String) -> Bool {
            guard known?.engine == .webKit else { return false }
            selection = range
            write(new)
            return true
        }
        func write(_ new: String) {
            writes += 1
            guard !deaf else { return }
            let now = { [self] in
                text = remake((text as NSString).replacingCharacters(in: NSRange(location: selection.start, length: selection.length), with: new))
                selection = TextRange(start: min(selection.start + new.utf16.count, text.utf16.count))
            }
            if lag > .zero { time.plan(in: lag, now) } else { now() }
        }
        /// A key posted while its app has the front.
        func press(_ event: InputEvent) {
            switch event {
            case let .text(typed, true): write(typed)
            case .key(36, true, _, .maskShift): write("\n")
            case .key(51, true, _, _): write("")
            case .key(124, true, _, .maskShift): selection.length += 1
            case .key(124, true, _, _): selection = TextRange(start: selection.end)
            default: break
            }
            pressed()
        }
    }

    final class Mac: MacFields, @unchecked Sendable {
        final class Watch: FieldWatch, @unchecked Sendable {
            let field: Field
            var stops = 0
            init(_ field: Field) { self.field = field }
            func stop() {
                stops += 1
                field.signal = nil
            }
        }
        /// Nil: the hub is in front.
        var front: pid_t? = 7
        /// What has the keyboard; nil: the app says nothing has.
        var field: Field?
        var watches: [Watch] = []
        var refusesWatch = false
        var frontHandler: (() -> Void)?
        var awake: [pid_t] = [], electron: Set<pid_t> = []
        var asked = 0
        var onAsk: (Int) -> Void = { _ in }

        func focused() -> FocusedField {
            asked += 1
            onAsk(asked)
            guard let front else { return .hub }
            return field.map { .field($0) } ?? .none(front)
        }
        func watch(_ field: MacTextField, signal: @escaping (FieldSignal) -> Void) -> FieldWatch? {
            guard !refusesWatch, let field = field as? Field else { return nil }
            field.signal = signal
            watches.append(Watch(field))
            return watches.last
        }
        func watchFront(_ handler: (() -> Void)?) { frontHandler = handler }
        func sleepsUntilAsked(_ pid: pid_t) -> Bool { electron.contains(pid) }
        func wake(_ pid: pid_t, _ on: Bool) -> Bool {
            guard electron.contains(pid) else { return false }
            if on { awake.append(pid) } else { awake.removeAll { $0 == pid } }
            return true
        }
        var watching: Int { watches.filter { $0.stops == 0 }.count }
    }

    /// The hub's part, two phones, and all that was sent to them in order.
    final class Rig: @unchecked Sendable {
        enum Sent: Equatable {
            case event(FieldEvent)
            case done(Int)
            case failed(String)
        }
        let time = Time(), mac = Mac(), phone = UUID(), other = UUID()
        let posted = MacInputTests.Posted(), holds = MacInputTests.Holds()
        let queue = DispatchQueue(label: "test.field")
        private(set) var input: MacInput!
        private(set) var follower: FieldFollower!
        private var sent: [(UUID, Sent)] = []
        private(set) var log: [String] = []

        init() {
            input = MacInput(poster: { [weak self] event in
                guard let self else { return }
                posted.post(event)
                if let field = mac.field, field.pid == mac.front, field.focused == true { field.press(event) }
            }, queue: DispatchQueue(label: "test.input"), after: holds.after, trusted: { true }, times: nil, log: { _ in })
            follower = FieldFollower(fields: mac, input: input, queue: queue, after: time.after,
                                     clock: FieldClock(now: { [time] in time.now }, sleep: { [time] in time.sleep($0) }),
                                     log: { [weak self] in self?.log.append($0) }, tell: { [weak self] in self?.sent.append(($0, .event($1))) })
        }

        func settle() { for _ in 0..<4 { input.sync(); follower.sync() } }

        /// Lets time pass, with what the follower planned for it.
        func pass(_ time: Duration) {
            settle()
            let end = self.time.now + time
            while let work = self.time.next(by: end) {
                queue.sync(execute: work)
                settle()
            }
        }

        /// What a phone got since it was last asked.
        func took(_ phone: UUID) -> [Sent] {
            settle()
            return queue.sync {
                defer { sent.removeAll { $0.0 == phone } }
                return sent.filter { $0.0 == phone }.map(\.1)
            }
        }

        func click(_ phone: UUID, at point: CGPoint = CGPoint(x: 50, y: 50)) {
            follower.clicked(phone, at: point)
            pass(.seconds(3))
        }

        /// Follows, clicks and gives what the phone's box opened with.
        func open(_ field: Field, on phone: UUID? = nil) -> FieldEvent? {
            mac.field = field
            follower.follow(phone ?? self.phone, true)
            click(phone ?? self.phone)
            if case let .event(event)? = took(phone ?? self.phone).last { return event }
            return nil
        }

        func edit(_ id: Int, _ base: Int, _ start: Int, _ length: Int, _ text: String, by phone: UUID? = nil) {
            let phone = phone ?? self.phone
            follower.edit(FieldEditParams(id: id, base: base, edit: TextEdit(start: start, length: length, text: text)), by: phone) {
                [weak self] result in
                switch result {
                case let .success(done): self?.sent.append((phone, .done(done.revision)))
                case let .failure(error): self?.sent.append((phone, .failed(error.code)))
                }
            }
        }
    }

    // MARK: Offering

    @Test func aClickInAFieldOpensItOnThatPhoneOnly() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        field.selection = TextRange(start: 2, length: 1)
        rig.follower.follow(rig.other, true)
        let event = rig.open(field)
        #expect(event?.text == "hello" && event?.selection == TextRange(start: 2, length: 1))
        #expect(event?.app == "Editor" && event?.multiline == true && event?.edit == nil && event?.gone == nil)
        #expect(rig.took(rig.other).isEmpty)
    }

    @Test func itOpensAgainWithASecondClickAndWithTheSameNumber() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        let first = rig.open(field), second = rig.open(field), others = rig.open(field, on: rig.other)
        #expect(first != nil && first == second && first == others)
        #expect(rig.mac.watching == 1)
    }

    @Test func aClickElsewhereOpensNothing() {
        let rig = Rig()
        rig.mac.field = Field("hello", time: rig.time)
        rig.follower.follow(rig.phone, true)
        rig.click(rig.phone, at: CGPoint(x: 150, y: 50))
        #expect(rig.took(rig.phone).isEmpty && rig.mac.watches.isEmpty)
        #expect(rig.mac.field?.looks == 0, "not even read")
    }

    @Test func aPhoneThatDoesNotFollowMakesTheHubLookAtNothing() {
        let rig = Rig()
        rig.mac.field = Field("hello", time: rig.time)
        rig.click(rig.phone)
        #expect(rig.mac.asked == 0 && rig.time.waiting == 0 && rig.mac.frontHandler == nil)
    }

    @Test func aFieldThatGetsTheKeyboardALittleLaterIsFound() {
        let rig = Rig(), old = Field("old", time: rig.time), new = Field("new", time: rig.time)
        old.known?.frame = CGRect(x: 200, y: 200, width: 10, height: 10)
        rig.mac.onAsk = { [mac = rig.mac] in if $0 == 3 { mac.field = new } }
        #expect(rig.open(old)?.text == "new")
    }

    @Test func anAppStillBuildingItsTreeIsAskedForTwoAndAHalfSecondsAtTheLongest() {
        let rig = Rig()
        rig.mac.electron = [7]
        let field = Field("late", .chromium, time: rig.time)
        rig.follower.follow(rig.phone, true)
        rig.mac.onAsk = { [mac = rig.mac, time = rig.time] _ in if time.now >= .seconds(2) { mac.field = field } }
        rig.click(rig.phone)
        guard case let .event(event)? = rig.took(rig.phone).first else { return #expect(Bool(false), "never offered") }
        #expect(event.text == "late")

        let never = Rig()
        never.follower.follow(never.phone, true)
        never.click(never.phone)
        never.pass(.seconds(60))
        #expect(never.mac.asked == FieldFollower.looks.count + FieldFollower.patientLooks.count && never.time.waiting == 0)
    }

    @Test(arguments: [("AXSecureTextField", "AXTextField", [String](), true), (nil, "AXTextArea", ["native-edit-context"], true),
                      (nil, "AXTextArea", ["inputarea", "monaco-mouse-cursor-text"], true),
                      (nil, "AXTextField", ["xterm-helper-textarea"], true), (nil, "AXTextArea", ["cm-content"], true),
                      (nil, "AXTextArea", [], false), (nil, "AXComboBox", [], true), (nil, "AXWebArea", [], true)])
    func whatCannotBeFollowedIsNeverRead(_ kind: (subrole: String?, role: String, classes: [String], settable: Bool)) {
        let rig = Rig(), field = Field("secret", .chromium, role: kind.role, time: rig.time)
        field.known?.subrole = kind.subrole
        field.known?.classes = kind.classes
        field.known?.settable = kind.settable
        #expect(rig.open(field) == nil)
        #expect(field.looks == 0 && rig.mac.watches.isEmpty)
    }

    @Test func aTextTooLongOrMaybeCutIsNotOffered() {
        for (count, engine, offered) in [(100 * 1024, FieldFacts.Engine.native, true), (100 * 1024 + 1, .native, false),
                                         (10_000, .chromium, false), (9_999, .chromium, false), (9_998, .chromium, true),
                                         (10_001, .chromium, true), (10_000, .webKit, true), (10_000, .native, true)] {
            let rig = Rig()
            #expect((rig.open(Field(String(repeating: "a", count: count), engine, time: rig.time)) != nil) == offered, "\(count) \(engine)")
            #expect(rig.mac.watching == (offered ? 1 : 0))
        }
    }

    @Test func nothingIsOfferedWhileTheHubIsInFrontOrTheAppIsSilent() {
        let rig = Rig()
        rig.mac.front = nil
        #expect(rig.open(Field("hello", time: rig.time)) == nil)
        #expect(rig.mac.asked == 1)
        rig.mac.front = 7
        rig.mac.refusesWatch = true
        #expect(rig.open(Field("hello", time: rig.time)) == nil)
    }

    // MARK: Edits

    @Test(arguments: [FieldFacts.Engine.native, .webKit, .chromium])
    func anEditIsTypedAndOnlyTheOtherPhoneIsToldOfIt(_ engine: FieldFacts.Engine) {
        let rig = Rig(), field = Field("one two\nthree", engine, time: rig.time)
        field.lag = .milliseconds(20)
        guard let at = rig.open(field), rig.open(field, on: rig.other) != nil else { return #expect(Bool(false)) }
        rig.edit(at.id, at.revision, 4, 3, "2\n2")
        #expect(rig.took(rig.phone) == [.done(at.revision + 1)])
        #expect(field.text == "one 2\n2\nthree")
        #expect(rig.took(rig.other) == [.event(FieldEvent(id: at.id, revision: at.revision + 1, edit: TextEdit(start: 4, length: 3, text: "2\n2")))])
        // The field's own signals for it bring no news.
        field.signal?(.changed)
        rig.pass(.seconds(1))
        #expect(rig.took(rig.phone).isEmpty && rig.took(rig.other).isEmpty)
        rig.edit(at.id, at.revision + 1, 0, field.text.utf16.count, "")
        #expect(rig.took(rig.phone) == [.done(at.revision + 2)] && field.text.isEmpty)
    }

    @Test(arguments: [FieldFacts.Engine.native, .webKit, .chromium])
    func charactersOfManyPartsStayWhole(_ engine: FieldFacts.Engine) {
        let rig = Rig(), field = Field("a👨‍👩‍👧‍👦b🇧🇩e\u{301}c", engine, time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.edit(at.id, at.revision, 1, 11, "👍🏽")
        rig.edit(at.id, at.revision + 1, 12, 0, "বাংলা")
        rig.edit(at.id, at.revision + 2, 10, 2, "")
        #expect(rig.took(rig.phone) == [.done(at.revision + 1), .done(at.revision + 2), .done(at.revision + 3)])
        #expect(Array(field.text.utf16) == Array("a👍🏽b🇧🇩বাংলাc".utf16))
    }

    @Test func aTextThatChangedFirstGoesOutBeforeTheRefusal() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        // The app changed it, and no signal has come yet.
        field.text = "hello there"
        rig.edit(at.id, at.revision, 0, 5, "bye")
        #expect(rig.took(rig.phone) == [.event(FieldEvent(id: at.id, revision: at.revision + 1, edit: TextEdit(start: 5, length: 0, text: " there"))),
                                        .failed("changed")])
        #expect(field.writes == 0 && field.text == "hello there")
        // An old base, also after the news.
        rig.edit(at.id, at.revision, 0, 5, "bye")
        #expect(rig.took(rig.phone) == [.failed("changed")] && field.writes == 0)
        rig.edit(at.id, at.revision + 1, 0, 5, "bye")
        #expect(rig.took(rig.phone) == [.done(at.revision + 2)] && field.text == "bye there")
    }

    @Test(arguments: [FieldFacts.Engine.native, .webKit, .chromium])
    func whatTheAppMakesOfItFollowsAsTheNextChange(_ engine: FieldFacts.Engine) {
        let rig = Rig(), field = Field("555", engine, role: "AXTextField", time: rig.time)
        field.remake = { "(" + $0.filter(\.isNumber) + ")" }
        guard let at = rig.open(field), rig.open(field, on: rig.other) != nil else { return #expect(Bool(false)) }
        rig.edit(at.id, at.revision, 3, 0, "1")
        let sent = rig.took(rig.phone)
        #expect(sent.first == .done(at.revision + 1))
        guard case let .event(next)? = sent.last, sent.count == 2 else { return #expect(Bool(false), "\(sent)") }
        #expect(next.revision == at.revision + 2 && next.edit?.applied(to: "5551") == "(5551)")
        #expect(rig.took(rig.other).count == 2)
        // A letter it doesn't take: the field is still good.
        rig.edit(at.id, at.revision + 2, 6, 0, "x")
        #expect(rig.took(rig.phone) == [.done(at.revision + 3), .event(FieldEvent(id: at.id, revision: at.revision + 4, edit: TextEdit(start: 6, length: 1, text: "")))])
    }

    @Test(arguments: [FieldFacts.Engine.native, .webKit, .chromium])
    func aFieldThatTakesNothingIsGivenUp(_ engine: FieldFacts.Engine) {
        let rig = Rig(), field = Field("hello", engine, time: rig.time)
        field.deaf = true
        guard let at = rig.open(field), rig.open(field, on: rig.other) != nil else { return #expect(Bool(false)) }
        let before = rig.time.now
        rig.edit(at.id, at.revision, 0, 0, "x")
        let gone = Rig.Sent.event(FieldEvent(id: at.id, revision: at.revision, gone: true))
        #expect(rig.took(rig.phone) == [gone, .failed("unsupported")] && rig.took(rig.other) == [gone])
        #expect(rig.time.now - before < .seconds(1) && field.text == "hello" && rig.mac.watching == 0)
    }

    @Test func aFieldThatGoesAwayDuringAWrite() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        field.lag = .milliseconds(50)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.time.plan(in: .milliseconds(20)) { field.answers = .gone }
        rig.edit(at.id, at.revision, 0, 0, "x")
        #expect(rig.took(rig.phone) == [.event(FieldEvent(id: at.id, revision: at.revision, gone: true)), .failed("unsupported")])
        rig.edit(at.id, at.revision, 0, 0, "x")
        #expect(rig.took(rig.phone) == [.failed("unsupported")])
    }

    @Test func aRangeThatCannotBeConfirmedIsNotWrittenTo() {
        for engine in [FieldFacts.Engine.native, .chromium] {
            final class Elsewhere: Field, @unchecked Sendable {
                override func select(_ range: TextRange) { super.select(TextRange(start: 0, length: range.length)) }
            }
            let rig = Rig(), field = Elsewhere("one two three", engine, time: rig.time)
            guard let at = rig.open(field) else { return #expect(Bool(false)) }
            rig.edit(at.id, at.revision, 4, 3, "2")
            #expect(rig.took(rig.phone).last == .failed("unsupported"))
            #expect(field.writes == 0 && rig.posted.events.isEmpty, "\(engine)")
        }
    }

    @Test func keysGoOnlyToTheFieldInFront() {
        for spoil in [{ (rig: Rig, _: Field) in rig.mac.front = 8 }, { rig, _ in rig.mac.front = nil }, { _, field in field.focused = false }] {
            let rig = Rig(), field = Field("hello", .chromium, time: rig.time)
            guard let at = rig.open(field) else { return #expect(Bool(false)) }
            spoil(rig, field)
            rig.edit(at.id, at.revision, 0, 0, "x")
            #expect(rig.took(rig.phone).last == .failed("unsupported") && rig.posted.events.isEmpty)
        }
    }

    @Test func nothingIsWrittenWhileSomeoneUnlocks() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.mac.front = nil
        rig.edit(at.id, at.revision, 0, 0, "x")
        #expect(rig.took(rig.phone).last == .failed("unsupported") && field.writes == 0)
    }

    @Test func badEditsAreRefusedAndTheFieldStays() {
        let rig = Rig(), field = Field("a👍", time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.edit(at.id, at.revision, 4, 0, "x")
        rig.edit(at.id, at.revision, 2, 0, "x")
        rig.edit(at.id, at.revision, -1, 1, "x")
        rig.edit(at.id, at.revision, 0, 0, String(repeating: "x", count: LiveFieldLimits.longestEdit + 1))
        rig.edit(at.id + 1, at.revision, 0, 0, "x")
        rig.edit(at.id, at.revision, 0, 0, "x", by: rig.other)
        let sent = rig.took(rig.phone)
        #expect(sent.filter { $0 == .failed("bad_request") }.count == 4 && sent.contains(.failed("unsupported")) && sent.count == 5)
        #expect(rig.took(rig.other) == [.failed("unsupported")])
        rig.edit(at.id, at.revision, 3, 0, "!")
        #expect(rig.took(rig.phone) == [.done(at.revision + 1)] && field.text == "a👍!")
    }

    // MARK: Chromium's keys

    @Test func aHeldModifierIsNotInTheKeys() throws {
        let rig = Rig(), field = Field("one\ntwo", .chromium, time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        try rig.input.handle(ScreenInputParams(displayId: 1, action: .keyDown, keyCode: 55), from: rig.phone)
        rig.edit(at.id, at.revision, 7, 0, "a\nb")
        #expect(rig.took(rig.phone) == [.done(at.revision + 1)])
        #expect(rig.posted.events.dropFirst() == [
            .text("a", down: true), .text("a", down: false), .key(36, down: true, isRepeat: false, flags: .maskShift),
            .key(36, down: false, isRepeat: false, flags: .maskShift), .text("b", down: true), .text("b", down: false),
        ])
        // And as real events: nothing but what the key itself has.
        for event in rig.posted.events.dropFirst().flatMap(InputInjector.events) {
            #expect(event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty)
        }
    }

    @Test func aNewLineInAnInputIsASpace() {
        for engine in [FieldFacts.Engine.webKit, .chromium] {
            let rig = Rig(), field = Field("ab", engine, role: "AXTextField", time: rig.time)
            guard let at = rig.open(field) else { return #expect(Bool(false)) }
            rig.edit(at.id, at.revision, 1, 0, "1\r\n2\n")
            rig.settle()
            #expect(field.text == "a1 2 b", "Return would send its form")
            #expect(!rig.posted.events.contains { if case .key(36, _, _, _) = $0 { true } else { false } })
        }
    }

    @Test func piecesAreSmallWholeAndNeverStartWithASpace() {
        let text = String(repeating: "word and more, 👨‍👩‍👧‍👦 ", count: 40) + "\u{7}\tend"
        let pieces = FieldWriter.pieces(of: text)
        var typed = ""
        for piece in pieces {
            guard case let .text(part, true)? = piece.keys.first else { continue }
            typed += part
            #expect(part.utf16.count <= FieldWriter.unitsPerKey && part.first != " ")
        }
        #expect(typed == text.filter { $0 != "\u{7}" && $0 != "\t" })
    }

    @Test func aSpaceIsTypedWithTheLetterBeforeIt() {
        let rig = Rig(), field = Field("one two", .chromium, time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.edit(at.id, at.revision, 7, 0, " end")
        #expect(rig.took(rig.phone) == [.done(at.revision + 1)] && field.text == "one two end")
        #expect(rig.posted.events.first == .text("o end", down: true))
    }

    /// The keyboard leaves between two blocks, or during the last one; or the edit's turn ends.
    @Test(arguments: [(2_000, 400, false), (300, 100, false), (2_000, 400, true), (300, 100, true)])
    func anEditCutShortTakesNothingFromThePhone(_ length: Int, _ at: Int, _ turnEnds: Bool) {
        let rig = Rig(), field = Field("", .chromium, time: rig.time)
        guard let open = rig.open(field), rig.open(field, on: rig.other) != nil else { return #expect(Bool(false)) }
        var stopped = false
        field.pressed = { [unowned field] in
            guard !stopped, field.text.utf16.count >= at else { return }
            stopped = true
            if turnEnds { rig.time.plan(in: .zero) { rig.holds.end(on: rig.input) } } else { field.focused = false }
        }
        let text = String((0..<length).map { Character(UnicodeScalar(UInt8(97 + $0 % 26))) })
        rig.edit(open.id, open.revision, 0, 0, text)
        let gone = Rig.Sent.event(FieldEvent(id: open.id, revision: open.revision, gone: true))
        #expect(rig.took(rig.phone) == [gone, .failed("unsupported")] && rig.took(rig.other) == [gone])
        #expect(!field.text.isEmpty && field.text.count < length && text.hasPrefix(field.text))
        #expect(field.selection == TextRange(start: field.text.utf16.count), "the Mac's cursor stays")
        #expect(rig.mac.watching == 0)
    }

    @Test func charactersLeftOutAreNotACut() {
        let rig = Rig(), field = Field("", .chromium, time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.edit(at.id, at.revision, 0, 0, "a\u{7}b")
        #expect(rig.took(rig.phone).first == .done(at.revision + 1) && field.text == "ab" && rig.mac.watching == 1)
    }

    @Test func onlyAnAnswerSaysWhatAFieldIs() {
        for error in [AXError.success, .attributeUnsupported, .noValue] { #expect(FieldFacts.isAnswer(error)) }
        for error in [AXError.cannotComplete, .failure, .invalidUIElement, .apiDisabled, .notImplemented] { #expect(!FieldFacts.isAnswer(error)) }
    }

    @Test func aFieldWhoseAppDoesNotSayWhatItIsIsNotRead() {
        let rig = Rig(), field = Field("secret", time: rig.time)
        field.known = nil
        #expect(rig.open(field) == nil && field.looks == 0)
    }

    @Test func anEditPastWhereChromiumCutsIsNotTyped() {
        let rig = Rig(), field = Field(String(repeating: "a", count: 9_990), .chromium, time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.edit(at.id, at.revision, 0, 0, "0123456789")
        #expect(rig.took(rig.phone).last == .failed("unsupported") && rig.posted.events.isEmpty)
    }

    /// Rich text on a page, whose positions don't count the new lines: every place in a text, every short range.
    @Test func inBlocksEveryEditLandsWhereItWasMeantOrNotAtAll() {
        let text = "ab cd\nefg\nhi\n\njkl"
        var landed = 0, refused = 0
        for start in 0...text.utf16.count {
            for length in 0...min(6, text.utf16.count - start) {
                let rig = Rig(), field = Field(text, .chromium, time: rig.time)
                field.blocks = true
                guard let at = rig.open(field) else { return #expect(Bool(false)) }
                rig.edit(at.id, at.revision, start, length, "XY")
                let want = TextEdit(start: start, length: length, text: "XY").applied(to: text)
                switch rig.took(rig.phone).last {
                case .done?:
                    landed += 1
                    #expect(field.text == want, "\(start) + \(length)")
                default:
                    refused += 1
                    #expect(field.text == text && field.writes == 0, "\(start) + \(length)")
                }
            }
        }
        // Only what touches the empty line can't be placed.
        #expect(landed > 4 * refused, "\(landed) landed, \(refused) refused")
    }

    // MARK: Turns

    @Test func otherPhonesInputWaitsForAnEditButNotForever() {
        let rig = Rig()
        var turn: InputTurn?
        rig.input.turn(for: rig.phone, limit: .seconds(1)) { turn = $0 }
        try? rig.input.handle(ScreenInputParams(displayId: 1, action: .keyDown, keyCode: 0), from: rig.other)
        rig.settle()
        #expect(turn?.post([.text("a", down: true)]) == true)
        #expect(rig.posted.events == [.text("a", down: true)])
        #expect(rig.holds.waiting == [.seconds(1)])
        rig.holds.end(on: rig.input)
        #expect(rig.posted.events.count == 2, "the limit let the other phone's key go")
        #expect(turn?.post([.text("b", down: true)]) == false && rig.posted.events.count == 2, "and nothing more is typed")
        turn?.end()
        rig.settle()
        #expect(rig.posted.events.count == 2)
    }

    @Test func returnComesAfterTheEditBeforeIt() throws {
        let rig = Rig(), field = Field("hello", .chromium, time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.edit(at.id, at.revision, 5, 0, "!")
        try rig.input.handle(ScreenInputParams(displayId: 1, action: .key, key: "return"), from: rig.phone)
        rig.settle()
        #expect(rig.posted.events.count == 3)
        guard case .key(36, true, _, _)? = rig.posted.events.last else { return #expect(Bool(false)) }
        #expect(rig.posted.events.first == .text("!", down: true))
    }

    @Test func onlyAPhonesOwnClicksAreTold() throws {
        let rig = Rig()
        var clicks: [UUID] = []
        rig.input.watchClicks { phone, _ in clicks.append(phone) }
        func send(_ action: ScreenInputParams.Action) throws {
            try rig.input.handle(ScreenInputParams(displayId: 1, action: action, x: 0.5, y: 0.5), from: rig.phone)
            rig.settle()
            rig.holds.endAll(on: rig.input)
        }
        for action in [ScreenInputParams.Action.move, .rightClick, .dragStart, .dragMove, .dragEnd, .scroll] { try send(action) }
        rig.input.post(InputInjector.click(at: .zero, button: .left, count: 1, flags: []))
        rig.settle()
        rig.holds.endAll(on: rig.input)
        #expect(clicks.isEmpty)
        try rig.input.handle(ScreenInputParams(displayId: 1, action: .click, x: 0.5, y: 0.5), from: rig.phone)
        rig.settle()
        #expect(clicks.isEmpty, "not before the button is up")
        rig.holds.endAll(on: rig.input)
        #expect(clicks == [rig.phone])
    }

    // MARK: Changes on the Mac

    @Test func aBurstOfSignalsIsOneLookAndOneChange() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        let looks = field.looks
        field.text = "hello you"
        for _ in 0..<78 { field.signal?(.changed) }
        rig.pass(.seconds(1))
        #expect(field.looks == looks + 1)
        #expect(rig.took(rig.phone) == [.event(FieldEvent(id: at.id, revision: at.revision + 1, edit: TextEdit(start: 5, length: 0, text: " you")))])
        #expect(rig.time.waiting == 0, "nothing goes on looking")
    }

    @Test func theFieldIsGoneWhenTheKeyboardStaysAway() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        // Away for a moment while the app draws it again.
        field.focused = false
        rig.time.after(.milliseconds(100)) { field.focused = true }
        field.signal?(.focus)
        rig.pass(.seconds(1))
        #expect(rig.took(rig.phone).isEmpty)
        field.focused = false
        field.signal?(.focus)
        rig.pass(.seconds(1))
        #expect(rig.took(rig.phone) == [.event(FieldEvent(id: at.id, revision: at.revision, gone: true))])
        #expect(rig.mac.watching == 0)
    }

    @Test func anAppThatDoesNotAnswerIsGivenUpAfterAFewTries() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        guard rig.open(field) != nil else { return #expect(Bool(false)) }
        field.answers = .busy
        let looks = field.looks
        field.signal?(.changed)
        rig.pass(.seconds(60))
        #expect(field.looks == looks + 5 && rig.took(rig.phone).count == 1 && rig.mac.watching == 0)
    }

    @Test func aFieldThatGrowsTooLongIsGone() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        guard rig.open(field) != nil else { return #expect(Bool(false)) }
        field.text = String(repeating: "a", count: LiveFieldLimits.longestText + 1)
        field.signal?(.changed)
        rig.pass(.seconds(1))
        guard case let .event(last)? = rig.took(rig.phone).last else { return #expect(Bool(false)) }
        #expect(last.gone == true)
    }

    // MARK: Ending

    @Test func aTreeSomeoneElseUsesIsLeftOn() {
        let rig = Rig()
        rig.mac.electron = [7]
        rig.mac.field = Field("there already", .chromium, time: rig.time)
        rig.follower.follow(rig.phone, true)
        rig.click(rig.phone)
        #expect(rig.mac.awake.isEmpty && !rig.took(rig.phone).isEmpty)
    }

    @Test(arguments: ["close", "follow false", "phone left", "quit"])
    func everythingIsUndone(_ how: String) {
        let rig = Rig(), field = Field("hello", .chromium, time: rig.time)
        rig.mac.electron = [7]
        rig.follower.follow(rig.phone, true)
        rig.settle()
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        #expect(rig.mac.awake == [7] && rig.mac.watching == 1 && rig.mac.frontHandler != nil)
        let signal = field.signal
        switch how {
        case "close": rig.follower.close(at.id, by: rig.phone)
        case "follow false": rig.follower.follow(rig.phone, false)
        case "phone left": rig.follower.phoneLeft(rig.phone)
        default: rig.follower.letGo()
        }
        rig.settle()
        #expect(rig.mac.watching == 0 && field.signal == nil)
        if how != "close" { #expect(rig.mac.awake.isEmpty && rig.mac.frontHandler == nil) }
        // A signal already on its way when it ended.
        let looks = field.looks
        field.text = "other"
        signal?(.changed)
        rig.pass(.seconds(1))
        #expect(field.looks == looks && rig.took(rig.phone).isEmpty)
    }

    @Test func onePhoneLeavingLeavesTheOthersField() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        guard let at = rig.open(field), rig.open(field, on: rig.other) != nil else { return #expect(Bool(false)) }
        rig.follower.phoneLeft(rig.phone)
        rig.settle()
        #expect(rig.mac.watching == 1 && rig.mac.frontHandler != nil)
        rig.edit(at.id, at.revision, 0, 0, "x", by: rig.other)
        #expect(rig.took(rig.other) == [.done(at.revision + 1)] && rig.took(rig.phone).isEmpty)
    }

    @Test func anEditOfAPhoneThatLeftBeforeItsTurnIsDropped() {
        let rig = Rig(), field = Field("hello", time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.input.turn(for: rig.other, limit: .seconds(1)) { _ in }
        rig.edit(at.id, at.revision, 0, 0, "x")
        rig.input.phoneLeft(rig.phone)
        rig.follower.phoneLeft(rig.phone)
        rig.settle()
        rig.holds.endAll(on: rig.input)
        #expect(field.writes == 0 && rig.took(rig.phone).isEmpty)
    }

    @Test func aPhoneThatComesBackGetsItsFieldAgain() {
        let rig = Rig(), field = Field("hello", time: rig.time), again = UUID()
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.follower.phoneLeft(rig.phone)
        field.text = "hello you"
        rig.follower.follow(again, true, field: at.id)
        guard case let .event(event)? = rig.took(again).first else { return #expect(Bool(false)) }
        #expect(event.id == at.id && event.revision > at.revision && event.text == "hello you" && rig.mac.watching == 1)
        rig.edit(event.id, event.revision, 0, 0, "x", by: again)
        #expect(rig.took(again) == [.done(event.revision + 1)])
    }

    @Test func orHearsThatItIsGone() {
        for spoil in [{ (rig: Rig, _: Field) in rig.mac.front = nil }, { _, field in field.focused = false }, { _, field in field.answers = .gone },
                      { _, field in field.known = nil }, { _, field in field.known?.subrole = "AXSecureTextField" }] {
            let rig = Rig(), field = Field("hello", time: rig.time), again = UUID()
            guard let at = rig.open(field) else { return #expect(Bool(false)) }
            rig.follower.phoneLeft(rig.phone)
            rig.settle()
            spoil(rig, field)
            rig.follower.follow(again, true, field: at.id)
            #expect(rig.took(again) == [.event(FieldEvent(id: at.id, revision: at.revision, gone: true))])
            #expect(rig.mac.watching == 0)
        }
        let rig = Rig()
        rig.follower.follow(rig.phone, true, field: 5)
        #expect(rig.took(rig.phone) == [.event(FieldEvent(id: 5, revision: 0, gone: true))])
    }

    @Test func noTextGoesToTheLog() {
        let rig = Rig(), field = Field("hush secret", time: rig.time)
        guard let at = rig.open(field) else { return #expect(Bool(false)) }
        rig.edit(at.id, at.revision, 0, 4, "whisper")
        rig.follower.phoneLeft(rig.phone)
        rig.settle()
        #expect(rig.log == ["field: a field in Editor opened", "field: a field in Editor closed"])
    }
}
