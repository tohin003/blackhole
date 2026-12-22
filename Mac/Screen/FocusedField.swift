import AppKit
import ApplicationServices

/// A text field as it is at one moment.
struct FieldText: Equatable {
    var text: String
    var selection: TextRange
}

/// What tells whether a field can be followed, and how it is written to. Never its text.
struct FieldFacts: Equatable {
    /// What draws the field: AppKit and SwiftUI, or a page in WebKit or Chromium (Chrome, Electron). Each takes text its
    /// own way.
    enum Engine { case native, webKit, chromium }

    var role: String
    var subrole: String?
    var engine = Engine.native
    var classes: [String] = []
    var settable = true
    /// On the screen, from its top-left corner; only the part its scroll view shows.
    var frame: CGRect

    /// A text area takes more than one line.
    var multiline: Bool { role == kAXTextAreaRole }

    /// Whether the app answered, if only that it has no such thing. After a timeout a password would pass for any field.
    static func isAnswer(_ error: AXError) -> Bool { [.success, .attributeUnsupported, .noValue].contains(error) }
}

/// What a look at a field gives.
enum FieldLook: Equatable {
    case text(FieldText)
    /// Its app didn't answer in time.
    case busy
    /// The app has no such field any more.
    case gone
}

/// Another app's text field. The calls wait for that app, `SystemFields.patience` at the longest.
protocol MacTextField: AnyObject {
    var appName: String { get }
    var pid: pid_t { get }
    func isSame(as other: MacTextField) -> Bool
    /// Nil unless the app answered all of it.
    func facts() -> FieldFacts?
    /// Reads the text. Not to be asked of a field whose `facts` say it is a password's.
    func look() -> FieldLook
    /// Whether it has the keyboard in its app; nil when the app doesn't answer.
    func isFocused() -> Bool?
    func select(_ range: TextRange)
    /// The text the app has selected, whatever range was asked for.
    func selectedText() -> String?
    /// The text in a range, as the app counts; nil when it doesn't say.
    func text(in range: TextRange) -> String?
    /// Types over the selection (AppKit, SwiftUI). A web page says yes and does nothing: look at the text after.
    func replaceSelection(with text: String)
    /// Types over a range (WebKit); false from everything else, and then nothing changed.
    func replace(_ range: TextRange, with text: String) -> Bool
}

enum FocusedField {
    case field(MacTextField)
    /// The app in front says nothing has the keyboard: it may still be building its tree.
    case none(pid_t)
    /// The hub itself is in front: someone at the Mac is unlocking.
    case hub
}

/// The Mac's text fields, as `FieldFollower` uses them; the tests have their own.
protocol MacFields: AnyObject {
    /// The app in front; nil while it is the hub itself.
    var front: pid_t? { get }
    func focused() -> FocusedField
    /// Follows one field until the result is stopped. Nil when the app won't say what happens in it. `signal` comes on
    /// any thread.
    func watch(_ field: MacTextField, signal: @escaping (FieldSignal) -> Void) -> FieldWatch?
    /// Tells of each app that comes to the front, until nil is given.
    func watchFront(_ handler: (() -> Void)?)
    /// Whether the app is one that builds its accessibility tree only when asked (Electron). Doesn't ask the app.
    func sleepsUntilAsked(_ pid: pid_t) -> Bool
    /// Asks such an app for its tree, or lets go of it; false if it isn't one.
    func wake(_ pid: pid_t, _ on: Bool) -> Bool
}

enum FieldSignal {
    /// The text or the cursor changed.
    case changed
    /// The keyboard went elsewhere in its app, or the field was taken away.
    case focus
}

protocol FieldWatch: AnyObject {
    func stop()
}

// MARK: The real ones

/// Accessibility, thin: nothing here decides anything.
final class SystemFields: MacFields {
    /// How long one call waits for an app.
    static let patience: Float = 0.25
    private var activation: NSObjectProtocol?

    var front: pid_t? {
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return pid == getpid() ? nil : pid
    }

    func focused() -> FocusedField {
        guard let pid = front else { return .hub }
        guard let element = AX.app(pid).element(kAXFocusedUIElementAttribute) else { return .none(pid) }
        return .field(SystemField(element, pid: pid, fields: self))
    }

    func watch(_ field: MacTextField, signal: @escaping (FieldSignal) -> Void) -> FieldWatch? {
        (field as? SystemField).flatMap { SystemWatch($0, signal: signal) }
    }

    func watchFront(_ handler: (() -> Void)?) {
        let center = NSWorkspace.shared.notificationCenter
        if let activation { center.removeObserver(activation) }
        activation = handler.map { handler in
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { _ in handler() }
        }
    }

    func sleepsUntilAsked(_ pid: pid_t) -> Bool {
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return false }
        return FileManager.default.fileExists(atPath: bundle.appending(path: "Contents/Frameworks/Electron Framework.framework").path)
    }

    func wake(_ pid: pid_t, _ on: Bool) -> Bool {
        let app = AX.app(pid), name = "AXManualAccessibility"
        if on, !app.names.contains(name) { return false }
        return AXUIElementSetAttributeValue(app, name as CFString, on as CFBoolean) == .success
    }
}

private final class SystemField: MacTextField {
    let element: AXUIElement
    let pid: pid_t
    private unowned let fields: SystemFields
    private var isWeb = false
    private var isWebArea = false

    init(_ element: AXUIElement, pid: pid_t, fields: SystemFields) {
        self.element = element
        self.pid = pid
        self.fields = fields
        AXUIElementSetMessagingTimeout(element, SystemFields.patience)
    }

    var appName: String { NSRunningApplication(processIdentifier: pid)?.localizedName ?? "an app" }

    func isSame(as other: MacTextField) -> Bool {
        (other as? SystemField).map { CFEqual($0.element, element) } ?? false
    }

    func facts() -> FieldFacts? {
        guard let role = element.value(kAXRoleAttribute) as? String, var frame = element.frame,
              let subrole = element.answer(kAXSubroleAttribute), let classes = element.answer("AXDOMClassList") else { return nil }
        var parent = element.element(kAXParentAttribute)
        for _ in 0..<3 {
            guard let view = parent else { break }
            if view.value(kAXRoleAttribute) as? String == kAXScrollAreaRole {
                if let shown = view.frame { frame = frame.intersection(shown) }
                break
            }
            parent = view.element(kAXParentAttribute)
        }
        var settable: DarwinBoolean = false
        guard FieldFacts.isAnswer(AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable)) else { return nil }
        // Every element has some: none is no answer.
        let names = element.names
        guard !names.isEmpty else { return nil }
        let engine: FieldFacts.Engine = names.contains("ChromeAXNodeId") ? .chromium
            : names.contains("AXDOMIdentifier") ? .webKit : .native
        isWeb = engine != .native
        isWebArea = isWeb && role == kAXTextAreaRole
        return FieldFacts(role: role, subrole: subrole as? String, engine: engine,
                          classes: classes as? [String] ?? [], settable: settable.boolValue,
                          frame: frame)
    }

    func look() -> FieldLook {
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element, [kAXValueAttribute, kAXSelectedTextRangeAttribute] as CFArray, [], &values)
        switch error {
        case .success: break
        case .cannotComplete: return .busy
        default: return .gone
        }
        guard let both = values as? [AnyObject], both.count == 2 else { return .gone }
        guard var text = both[0] as? String else {
            var failure = AXError.success
            guard CFGetTypeID(both[0]) == AXValueGetTypeID(),
                  AXValueGetValue(both[0] as! AXValue, .axError, &failure) else { return .gone }
            return failure == .cannotComplete ? .busy : .gone
        }
        text = plain(text)
        // An empty rich text area on a page reads as one new line.
        if isWebArea, text == "\n" { text = "" }
        var range = CFRange()
        if CFGetTypeID(both[1]) == AXValueGetTypeID() { AXValueGetValue(both[1] as! AXValue, .cfRange, &range) }
        let count = text.utf16.count, start = min(max(range.location, 0), count)
        return .text(FieldText(text: text, selection: TextRange(start: start, length: min(max(range.length, 0), count - start))))
    }

    func isFocused() -> Bool? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(AX.app(pid), kAXFocusedUIElementAttribute as CFString, &value) {
        case .success: return value.map { CFEqual($0, element) } ?? false
        case .cannotComplete: return nil
        default: return false
        }
    }

    func select(_ range: TextRange) {
        AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, AX.value(range))
    }

    func selectedText() -> String? { (element.value(kAXSelectedTextAttribute) as? String).map(plain) }

    /// Rich text on a page keeps a space at the end of a line, or beside another, as a no-break space, and turns it back
    /// as more is typed. Both are a space here: the positions are the same.
    private func plain(_ text: String) -> String { isWeb ? text.replacingOccurrences(of: "\u{A0}", with: " ") : text }

    func text(in range: TextRange) -> String? {
        var text: CFTypeRef?
        AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                   AX.value(range), &text)
        return (text as? String).map(plain)
    }

    func replaceSelection(with text: String) {
        AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
    }

    /// Apple doesn't document it: WebKit's own, which goes through the page's editing, so undo and its events work.
    func replace(_ range: TextRange, with text: String) -> Bool {
        var done: CFTypeRef?
        let what = ["AXReplacementRange": AX.value(range), "AXReplacementText": text as CFString] as CFDictionary
        let error = AXUIElementCopyParameterizedAttributeValue(element, "AXReplaceRangeWithText" as CFString, what, &done)
        return error == .success && done as? Bool == true
    }
}

/// An `AXObserver` on one field and its app's focus. Its signals come on the main run loop.
private final class SystemWatch: FieldWatch {
    private final class Told {
        let signal: (FieldSignal) -> Void
        init(_ signal: @escaping (FieldSignal) -> Void) { self.signal = signal }
    }

    private let observer: AXObserver
    private let told: Unmanaged<Told>
    private var registered: [(AXUIElement, String)] = []
    private var stopped = false

    init?(_ field: SystemField, signal: @escaping (FieldSignal) -> Void) {
        var made: AXObserver?
        let error = AXObserverCreate(field.pid, { _, _, name, told in
            guard let told else { return }
            let changed = [kAXValueChangedNotification, kAXSelectedTextChangedNotification].contains(name as String)
            Unmanaged<Told>.fromOpaque(told).takeUnretainedValue().signal(changed ? .changed : .focus)
        }, &made)
        guard error == .success, let made else { return nil }
        observer = made
        told = .passRetained(Told(signal))
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        let app = AX.app(field.pid)
        for (element, name) in [(field.element, kAXValueChangedNotification), (field.element, kAXSelectedTextChangedNotification),
                                (field.element, kAXUIElementDestroyedNotification),
                                (app, kAXFocusedUIElementChangedNotification), (app, kAXFocusedWindowChangedNotification)]
        where AXObserverAddNotification(observer, element, name as CFString, told.toOpaque()) == .success {
            registered.append((element, name))
        }
        // Without these two, a change on the Mac would never show on the phone.
        guard registered.contains(where: { $0.1 == kAXValueChangedNotification || $0.1 == kAXSelectedTextChangedNotification })
        else {
            stop()
            return nil
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        for (element, name) in registered { AXObserverRemoveNotification(observer, element, name as CFString) }
        // On the main run loop, where its callback runs, so none is under way when what it was given goes.
        let (observer, told) = (observer, told)
        DispatchQueue.main.async {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            told.release()
        }
    }

    deinit { stop() }
}

private enum AX {
    static func app(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, SystemFields.patience)
        return app
    }

    static func value(_ range: TextRange) -> AXValue {
        var range = CFRange(location: range.start, length: range.length)
        return AXValueCreate(.cfRange, &range)!
    }
}

private extension AXUIElement {
    func value(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(self, name as CFString, &value)
        return value
    }

    /// The same, and nil when the app didn't answer; an inner nil is its answer that there is none.
    func answer(_ name: String) -> CFTypeRef?? {
        var value: CFTypeRef?
        return FieldFacts.isAnswer(AXUIElementCopyAttributeValue(self, name as CFString, &value)) ? .some(value) : nil
    }

    func element(_ name: String) -> AXUIElement? {
        guard let value = value(name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, SystemFields.patience)
        return element
    }

    var names: [String] {
        var names: CFArray?
        AXUIElementCopyAttributeNames(self, &names)
        return names as? [String] ?? []
    }

    var frame: CGRect? {
        guard let at = value(kAXPositionAttribute), let size = value(kAXSizeAttribute),
              CFGetTypeID(at) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(at as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }
}
