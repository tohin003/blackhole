import AppKit
import CoreGraphics

/// The phones' input on this Mac, posted on a serial queue of its own at the highest priority, in exactly the order it
/// came, whatever its kind: nothing waits on the main thread, and nothing an action sends can overtake what came
/// before it. The gaps real hardware leaves inside an action (a click's press and release) are scheduled on the queue,
/// and what comes next waits its turn; nothing waits after an action's last event. The keys each phone holds
/// (`HeldKeys`) and the live drag (`MouseDragSession`) live on the queue too.
final class MacInput: @unchecked Sendable {
    /// The Mac's own.
    static let mac = MacInput()

    let queue: DispatchQueue
    private let poster: (InputEvent) -> Void
    private let after: (Duration, @escaping () -> Void) -> Void
    private let trusted: () -> Bool
    private let times: StageTimes?
    // On `queue`:
    private var keys = HeldKeys()
    private var drag: MouseDragSession!
    /// Each step waiting to be posted, with the phone it came from (nil: the hub's own).
    private var backlog: [(step: InputStep, received: UInt64?, phone: UUID?)] = []
    /// An event's hold is running: the backlog waits for it.
    private var holding = false
    /// When the input being applied arrived, for the first event it posts.
    private var arrival: UInt64?
    /// The phone whose input is being applied.
    private var source: UUID?
    /// Told when a phone starts or stops holding keys (`watchHolding`).
    private var onHolding: ((UUID, Bool) -> Void)?

    /// The most text one `type` may carry, in Unicode scalars: at 4 ms a character it takes four seconds, and every
    /// phone's input waits behind it.
    static let longestText = 1_000

    /// `poster` posts one event; `after` runs work on `queue` after a while. Their defaults are the real Mac's; the tests
    /// pass a fake poster and a scheduler they move by hand.
    init(poster: @escaping (InputEvent) -> Void = InputInjector.post,
         queue: DispatchQueue = DispatchQueue(label: "blackhole.input", qos: .userInteractive),
         after: ((Duration, @escaping () -> Void) -> Void)? = nil, trusted: @escaping () -> Bool = { InputInjector.trusted },
         times: StageTimes? = .shared, log: @escaping (String) -> Void = { Log.info($0) }) {
        self.poster = poster
        self.queue = queue
        self.after = after ?? { delay, work in queue.asyncAfter(deadline: .now() + delay / .seconds(1), execute: work) }
        self.trusted = trusted
        self.times = times
        drag = MouseDragSession(poster: QueuedMouse(input: self), queue: queue, log: log)
    }

    /// A phone's input: queued now, posted in turn. Throws at once what can't be done (no Accessibility permission, a
    /// key it doesn't know), and then nothing of it is posted.
    func handle(_ input: ScreenInputParams, from phone: UUID,
                received: UInt64 = DispatchTime.now().uptimeNanoseconds) throws {
        guard trusted() else {
            throw WireError(code: "accessibility", message: "Allow Blackhole in System Settings › Privacy & Security › Accessibility to control the Mac.")
        }
        switch input.action {
        case .key:
            guard let name = input.key, InputInjector.keyCode(name) != nil else {
                throw WireError.badRequest("Unknown key \(input.key ?? "")")
            }
        case .keyDown, .keyUp:
            guard input.keyCode != nil else { throw WireError.badRequest("\(input.action.rawValue) needs a keyCode.") }
        case .systemKey:
            guard let name = input.systemKey, InputInjector.systemKey(name) != nil else {
                throw WireError.badRequest("Unknown system key \(input.systemKey ?? "")")
            }
        case .type:
            guard (input.text?.unicodeScalars.count ?? 0) <= Self.longestText else {
                throw WireError.badRequest("Blackhole types at most \(Self.longestText) characters at a time. "
                    + "Put longer text on the Mac's clipboard and paste it.")
            }
        default:
            break
        }
        queue.async { self.apply(input, from: phone, received: received) }
    }

    /// The phone went: what it sent that isn't posted yet is dropped, and what it pressed comes up (its drag ends,
    /// every key it holds comes up, a click's button that is down comes up).
    func phoneLeft(_ phone: UUID) {
        queue.async {
            let wasHolding = self.keys.held[phone] != nil
            self.source = phone
            self.drag.clientLeft(phone)
            self.enqueue(self.keys.left(phone).map { InputStep(event: $0) })
            self.source = nil
            self.dropWaiting { $0 == phone }
            if wasHolding { self.onHolding?(phone, false) }
        }
    }

    /// `handler` is told, on the queue, whenever a phone starts (true) or stops (false) holding keys.
    func watchHolding(_ handler: @escaping (UUID, Bool) -> Void) {
        queue.sync { onHolding = handler }
    }

    /// The hub is quitting: what is pressed comes up now, before the process ends, and nothing else waiting is posted.
    func letGo() {
        queue.sync {
            drag.interrupt()
            for phone in Array(keys.held.keys) { enqueue(keys.left(phone).map { InputStep(event: $0) }) }
            dropWaiting { _ in true }
            // What's left are releases: they go now, without the gaps a hold would leave.
            for entry in backlog { poster(entry.step.event) }
            backlog = []
        }
    }

    /// Events of the hub's own (a Space switch's keys, a click to bring the lock forward), in turn with the phones'.
    func post(_ steps: [InputStep]) {
        queue.async { self.enqueue(steps) }
    }

    /// Waits until everything handed in so far is applied (the tests).
    func sync() {
        queue.sync {}
    }

    // MARK: On the queue

    private func apply(_ input: ScreenInputParams, from phone: UUID, received: UInt64) {
        arrival = received
        source = phone
        let wasHolding = keys.held[phone] != nil
        defer {
            arrival = nil
            source = nil
            if (keys.held[phone] != nil) != wasHolding { onHolding?(phone, !wasHolding) }
        }
        let flags = keys.flags(of: phone)
        switch input.action {
        case .dragStart, .dragMove, .dragEnd:
            let point = InputInjector.point(display: CGDirectDisplayID(input.displayId), x: input.x ?? 0.5, y: input.y ?? 0.5)
            switch input.action {
            case .dragStart:
                // A pick-up's press waits for the finger to move, so Finder sees a press and a drag together.
                let how = input.pickedUp.map { $0 ? "picked up by a hold" : "moving" } ?? "an older phone"
                drag.start(at: point, by: phone, how: how, pressOnMove: input.pickedUp == true, flags: flags)
            case .dragMove: drag.move(to: point, by: phone, flags: flags)
            default: drag.end(at: point, by: phone, flags: flags)
            }
        // Keys don't end a drag: a modifier pressed during one (option to copy) belongs to it.
        case .keyDown:
            enqueue(keys.down(input.keyCode ?? 0, by: phone, isRepeat: input.isRepeat == true).map { InputStep(event: $0) })
        case .keyUp:
            enqueue(keys.up(input.keyCode ?? 0, by: phone).map { InputStep(event: $0) })
        case .systemKey:
            enqueue(InputInjector.systemKey(input.systemKey ?? "") ?? [])
        default:
            // A drag still under way (its end got lost) ends before anything else happens.
            drag.interrupt()
            enqueue(InputInjector.steps(for: input, held: flags))
        }
    }

    fileprivate func enqueue(_ steps: [InputStep]) {
        for step in steps {
            backlog.append((step, arrival, source))
            arrival = nil
        }
        drain()
    }

    /// Drops the waiting steps of the phones `drop` picks, except the releases of what is already pressed on the Mac:
    /// those still go, so nothing stays down. A press that is dropped takes the next release of the same with it.
    private func dropWaiting(_ drop: (UUID?) -> Bool) {
        var unpressed: [Pressed: Int] = [:]
        backlog = backlog.filter { entry in
            guard drop(entry.phone) else { return true }
            guard let press = entry.step.event.press else { return false }
            if press.down {
                unpressed[press.pressed, default: 0] += 1
                return false
            }
            guard let count = unpressed[press.pressed] else { return true }
            unpressed[press.pressed] = count > 1 ? count - 1 : nil
            return false
        }
    }

    private func drain() {
        while !holding, !backlog.isEmpty {
            let (step, received, _) = backlog.removeFirst()
            poster(step.event)
            if let received { times?.record(.input, since: received) }
            guard step.hold > .zero else { continue }
            holding = true
            after(step.hold) { [self] in
                holding = false
                drain()
            }
        }
    }
}

/// What a press and its release have in common.
private enum Pressed: Hashable {
    case key(CGKeyCode), button(CGMouseButton), media(Int32), text(String)
}

private extension InputEvent {
    /// What it presses (true) or releases (false); nil for the rest: moves, drags, scrolls, a key's repeat.
    var press: (pressed: Pressed, down: Bool)? {
        switch self {
        case let .key(code, down, isRepeat, _):
            return down && isRepeat ? nil : (.key(code), down)
        case let .modifier(code, flags):
            return (.key(code), flags.isSuperset(of: HeldKeys.modifiers[code] ?? []))
        case let .mouse(type, _, button, _, _):
            switch type {
            case .leftMouseDown, .rightMouseDown: return (.button(button), true)
            case .leftMouseUp, .rightMouseUp: return (.button(button), false)
            default: return nil
            }
        case let .media(type, down):
            return (.media(type), down)
        case let .text(text, down):
            return (.text(text), down)
        case .scroll, .open:
            return nil
        }
    }
}

/// The live drag's events, on `MacInput`'s queue (where its session runs): the press waits a moment (10 ms, about a
/// mouse's report interval) before the drag's first step, which for a pick-up follows at once: the drag that Finder
/// lifted a folder on came 11 ms after its press.
private struct QueuedMouse: MouseEventPoster {
    unowned let input: MacInput

    func down(at point: CGPoint, flags: CGEventFlags) {
        input.enqueue([InputStep(event: InputInjector.move(to: point, flags: flags)),
                       InputStep(event: .mouse(.leftMouseDown, point, .left, clicks: 1, flags: flags), hold: .milliseconds(10))])
    }

    func dragged(to point: CGPoint, flags: CGEventFlags) {
        input.enqueue([InputStep(event: .mouse(.leftMouseDragged, point, .left, clicks: 1, flags: flags))])
    }

    func up(at point: CGPoint, flags: CGEventFlags) {
        input.enqueue([InputStep(event: .mouse(.leftMouseUp, point, .left, clicks: 1, flags: flags))])
    }
}
