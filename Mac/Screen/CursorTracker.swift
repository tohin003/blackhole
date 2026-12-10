import AppKit
import CoreGraphics

/// The Mac's pointer for the phones that draw it themselves (`ScreenStartParams.cursor`): where it is on each display
/// they watch and what it looks like, while one of them watches. Their pictures leave the pointer out. The privacy
/// screen hiding it at the Mac changes nothing here: the phone still draws it, where the phone's own taps and drags put
/// it.
///
/// It follows the pointer's own events (`PointerTap`, a listen-only event tap on a thread of its own), so a still
/// pointer costs nothing; with no phone watching there's no tap. Each event comes to the main thread at most once at a
/// time, the newest winning. The shape is read when it can have changed: on an event, at most every `shapeWhileMoving`
/// and once more after the last; and every `shapeWhileResting` (with the position again, which a warp moves without an
/// event), since an app changes it in place (a busy pointer animates).
@MainActor
final class CursorTracker {
    /// The pointer moved, appeared, disappeared or changed shape on a display.
    var onChange: ((CGDirectDisplayID, CursorPositionMessage) -> Void)?

    /// Reading the shape costs the window server about 0.6 ms.
    static let shapeWhileMoving: Duration = .milliseconds(66)
    static let shapeWhileResting: Duration = .milliseconds(500)
    /// Shapes kept; a new one past this many starts over (ids keep counting, so a phone never mixes two up).
    static let keptShapes = 64

    private var displays: Set<CGDirectDisplayID> = []
    private var tap: PointerTap?
    private var resting: DispatchSourceTimer?
    private var lateShape: DispatchWorkItem?
    private var positions: [CGDirectDisplayID: CursorPositionMessage] = [:]
    private var location: CGPoint?
    private var lastShapeRead: ContinuousClock.Instant?
    private var shapeID: UInt32 = 0
    /// Each shape's message, encoded, by id.
    private var shapes: [UInt32: Data] = [:]
    /// Shape ids by what the shape looks like (its image, size and hot spot).
    private var fingerprints: [Int: UInt32] = [:]
    private var lastShapeID: UInt32 = 0

    /// Follows the pointer on these displays; none stops following it.
    func track(_ displays: Set<CGDirectDisplayID>) {
        self.displays = displays
        positions = positions.filter { displays.contains($0.key) }
        guard !displays.isEmpty else {
            stop()
            return
        }
        if tap == nil { start() }
        rest()
    }

    private func start() {
        let tap = PointerTap { [weak self] point in self?.moved(to: point) }
        if !tap.start() {
            Log.warn("screen: macOS refused the pointer's event tap: the phones' pointer follows it twice a second")
        }
        self.tap = tap
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.rest() }
        }
        let every = Self.shapeWhileResting / .seconds(1)
        timer.schedule(deadline: .now() + every, repeating: every, leeway: .milliseconds(50))
        timer.resume()
        resting = timer
    }

    private func stop() {
        tap?.stop()
        tap = nil
        resting?.cancel()
        resting = nil
        lateShape?.cancel()
        lateShape = nil
    }

    /// Where the pointer is on a display now, for a phone that just started watching.
    func position(on display: CGDirectDisplayID) -> CursorPositionMessage? {
        positions[display]
    }

    /// A shape's message (`CursorShapeMessage`, encoded), to send before the first position that uses it.
    func shapeMessage(_ id: UInt32) -> Data? {
        shapes[id]
    }

    /// The pointer's event: the position at once, the shape if it's due, else soon after.
    private func moved(to point: CGPoint) {
        guard !displays.isEmpty else { return }
        location = point
        let now = ContinuousClock.now
        if let last = lastShapeRead, now - last < Self.shapeWhileMoving {
            if lateShape == nil {
                let late = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.lateShape = nil
                        self.readShape()
                        self.publish()
                    }
                }
                lateShape = late
                let wait = (last + Self.shapeWhileMoving - now) / .seconds(1)
                DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: late)
            }
        } else {
            readShape()
        }
        publish()
    }

    /// The position read again, and the shape if it wasn't read for a while.
    private func rest() {
        guard let point = CGEvent(source: nil)?.location else { return }
        location = point
        if lastShapeRead.map({ ContinuousClock.now - $0 >= Self.shapeWhileResting }) ?? true { readShape() }
        publish()
    }

    private func publish() {
        // A position always refers to a shape the phone can be sent first.
        guard let point = location, shapeID != 0 else { return }
        for display in displays {
            let position = Self.position(of: point, on: display, shapeID: shapeID)
            let previous = positions[display]
            let changed = previous.map { old in
                old.visible != position.visible
                    || position.visible && (Float(old.x) != Float(position.x) || Float(old.y) != Float(position.y)
                        || old.shapeID != position.shapeID)
            } ?? true
            guard changed else { continue }
            positions[display] = position
            onChange?(display, position)
        }
    }

    /// The pointer as a phone draws it on a display: as fractions of the display from its top-left corner (the inverse
    /// of how a tap's position becomes a click), visible while it's on that display.
    static func position(of point: CGPoint, on display: CGDirectDisplayID, shapeID: UInt32) -> CursorPositionMessage {
        let bounds = CGDisplayBounds(display)
        let x = (point.x - bounds.minX) / max(bounds.width - 1, 1)
        let y = (point.y - bounds.minY) / max(bounds.height - 1, 1)
        return CursorPositionMessage(displayID: display, x: min(max(x, 0), 1), y: min(max(y, 0), 1),
                                     visible: bounds.contains(point), shapeID: shapeID)
    }

    /// The pointer's current shape (the arrow until one is read; the last one while macOS shows none).
    private func readShape() {
        lastShapeRead = .now
        guard let cursor = NSCursor.currentSystem ?? (shapeID == 0 ? NSCursor.arrow : nil) else { return }
        let image = cursor.image
        // The representation nearest the sharpest display's scale.
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        let wanted = Double(image.size.width * scale)
        guard let representation = image.representations.min(by: {
                  abs(Double($0.pixelsWide) - wanted) < abs(Double($1.pixelsWide) - wanted)
              }),
              let picture = representation.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        var hasher = Hasher()
        hasher.combine(Double(cursor.hotSpot.x))
        hasher.combine(Double(cursor.hotSpot.y))
        hasher.combine(Double(image.size.width))
        hasher.combine(Double(image.size.height))
        hasher.combine(picture.width)
        hasher.combine(picture.height)
        if let pixels = picture.dataProvider?.data, let bytes = CFDataGetBytePtr(pixels) {
            hasher.combine(bytes: UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(pixels)))
        }
        let fingerprint = hasher.finalize()
        if let known = fingerprints[fingerprint] {
            shapeID = known
            return
        }
        guard let png = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) else { return }
        if shapes.count >= Self.keptShapes {
            // The current shape stays: a phone that starts watching now still gets it.
            shapes = shapes.filter { $0.key == shapeID }
            fingerprints = fingerprints.filter { $0.value == shapeID }
        }
        lastShapeID = lastShapeID == UInt32.max ? 1 : lastShapeID + 1
        let message = CursorShapeMessage(shapeID: lastShapeID, width: Double(image.size.width),
                                         height: Double(image.size.height), hotSpotX: Double(cursor.hotSpot.x),
                                         hotSpotY: Double(cursor.hotSpot.y), png: png)
        shapes[lastShapeID] = message.encoded()
        fingerprints[fingerprint] = lastShapeID
        shapeID = lastShapeID
    }
}

/// The pointer's own events, from a listen-only event tap on a thread of its own: moves, drags, presses and scrolls (a
/// press or a scroll can change the shape under a still pointer). Each reaches the main thread once at a time, the
/// newest winning while one waits.
final class PointerTap: @unchecked Sendable {
    static let mask: CGEventMask = {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseDown,
                                    .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    }()

    private let lock = NSLock()
    private var port: CFMachPort?
    private var loop: CFRunLoop?
    /// The newest point not yet taken by the main thread.
    private var newest: CGPoint?
    private let onMove: @MainActor (CGPoint) -> Void

    init(onMove: @escaping @MainActor (CGPoint) -> Void) {
        self.onMove = onMove
    }

    /// False if macOS refuses the tap.
    func start() -> Bool {
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: Self.mask, callback: pointerTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        lock.withLock { self.port = port }
        let ready = DispatchSemaphore(value: 0)
        // The thread keeps this object alive until its run loop stops.
        let thread = Thread { [self] in
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            lock.withLock { loop = CFRunLoopGetCurrent() }
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "Blackhole pointer"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    func stop() {
        let (port, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer {
                self.port = nil
                self.loop = nil
            }
            return (self.port, self.loop)
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop { CFRunLoopStop(loop) }
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        // macOS turns off a tap that was slow or interrupted: turn it back on.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = lock.withLock({ self.port }) { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        let point = event.location
        let waiting = lock.withLock { () -> Bool in
            defer { newest = point }
            return newest != nil
        }
        guard !waiting else { return }
        DispatchQueue.main.async { [self] in
            guard let point = lock.withLock({ () -> CGPoint? in
                defer { newest = nil }
                return newest
            }) else { return }
            MainActor.assumeIsolated { onMove(point) }
        }
    }
}

private func pointerTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let userInfo { Unmanaged<PointerTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type, event) }
    return Unmanaged.passUnretained(event)
}
