import SwiftUI
import UIKit

/// The pages of Mac keys that take the iPhone keyboard's place.
enum MacKeysPage: String, CaseIterable, Identifiable {
    case function, navigation, keypad, media, shortcuts
    var id: String { rawValue }

    var title: String {
        switch self {
        case .function: "F1–F20"
        case .navigation: "Nav"
        case .keypad: "Keypad"
        case .media: "Media"
        case .shortcuts: "Shortcuts"
        }
    }
}

/// The strip on the iPhone's keyboard: esc, tab, the modifiers (tap: for the next key; tap twice: held until tapped
/// again) and the arrows, which scroll sideways when they don't fit; the button that swaps the keyboard for the rest of
/// the Mac keys and back; the text box; and the button that puts the keys away.
struct MacKeysStrip: View {
    var keyboard: MacKeyboard
    var showingMacKeys: Bool
    var toggle: () -> Void
    var hide: () -> Void
    /// Opens the text box; nil: none here (in the shortcut recorder).
    var textBox: (() -> Void)?

    static let height = 60.0

    var body: some View {
        HStack(spacing: 4) {
            Button(showingMacKeys ? "iPhone Keyboard" : "Mac Keys", systemImage: showingMacKeys ? "keyboard" : "command",
                   action: toggle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
            ScrollView(.horizontal) {
                DrawnKeyboard(rows: MacKeyRows.strip, keyboard: keyboard, rowHeight: 40, unit: 48)
                    .padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            if let textBox {
                Button("Text Box", systemImage: "square.and.pencil", action: textBox)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            Button("Hide Keyboard", systemImage: "keyboard.chevron.compact.down", action: hide)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .foregroundStyle(.primary)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        .frame(height: Self.height)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// The Mac keys the iPhone's keyboard lacks, in its place: F1 to F20, the home keys and arrows, the keypad, the media
/// and system keys, and the shortcuts.
struct MacKeysPanel: View {
    var keyboard: MacKeyboard
    var landscape: Bool
    var pages: [MacKeysPage]
    /// Opens the shortcut recorder; nil: no recorder here (in the recorder itself).
    var record: (() -> Void)?
    @AppStorage("keys.macPage") private var page = MacKeysPage.function

    var body: some View {
        let shown = pages.contains(page) ? page : pages[0]
        VStack(spacing: 8) {
            Picker("Mac Keys", selection: $page) {
                ForEach(pages) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            GeometryReader { geometry in
                content(shown, height: geometry.size.height)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private func content(_ page: MacKeysPage, height: Double) -> some View {
        switch page {
        case .function: drawn(MacKeyRows.function(landscape: landscape), height: height)
        case .navigation: drawn(MacKeyRows.navigation, height: height)
        case .keypad: drawn(MacKeyRows.keypad(landscape: landscape), height: height)
        case .media: MediaKeys(keyboard: keyboard, columns: landscape ? 7 : 5)
        case .shortcuts: ShortcutsPalette(keyboard: keyboard, record: record)
        }
    }

    /// Keys as tall as the space allows, up to a Mac key's look.
    private func drawn(_ rows: [[[KeySpec]]], height: Double) -> some View {
        let rowHeight = (height - Double(rows.count - 1) * 5) / Double(rows.count)
        return DrawnKeyboard(rows: rows, keyboard: keyboard, rowHeight: min(54, max(26, rowHeight)))
    }
}

/// The Mac's media and system keys, as on its top row.
struct MediaKeys: View {
    var keyboard: MacKeyboard
    var columns: Int

    var body: some View {
        let keys = SystemKey.allCases
        let rows = stride(from: 0, to: keys.count, by: columns).map { Array(keys[$0..<min($0 + columns, keys.count)]) }
        VStack(spacing: 8) {
            ForEach(rows.indices, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(rows[row], id: \.self) { key in
                        Button {
                            keyboard.system(key)
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: key.symbol).font(.title3)
                                Text(key.title).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                                    .minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel(key.title)
                    }
                    ForEach(rows[row].count..<columns, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                }
            }
        }
    }
}

/// Brings up the iPhone's keyboard for the Mac, with the strip of Mac keys on it, and hands what's typed to `keyboard`
/// a key at a time (it holds no text itself). `showingMacKeys` swaps the keyboard for the rest of the Mac keys, at the
/// keyboard's height, so nothing above moves. A hardware keyboard's presses go through as they are
/// (`HardwareKeysView`). Invisible.
struct KeyCatcher: UIViewRepresentable {
    var keyboard: MacKeyboard
    @Binding var active: Bool
    @Binding var showingMacKeys: Bool
    var pages: [MacKeysPage] = MacKeysPage.allCases
    var record: (() -> Void)?
    var textBox: (() -> Void)?
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func makeUIView(context: Context) -> KeyInputView {
        let view = KeyInputView(strip: strip, panel: panel)
        update(view)
        return view
    }

    func updateUIView(_ view: KeyInputView, context: Context) {
        update(view)
        if active, !view.isFirstResponder {
            DispatchQueue.main.async { _ = view.becomeFirstResponder() }
        } else if !active, view.isFirstResponder {
            _ = view.resignFirstResponder()
        }
    }

    private var landscape: Bool { verticalSizeClass == .compact }

    private var strip: MacKeysStrip {
        MacKeysStrip(keyboard: keyboard, showingMacKeys: showingMacKeys, toggle: { showingMacKeys.toggle() },
                     hide: { active = false }, textBox: textBox)
    }

    private var panel: MacKeysPanel {
        MacKeysPanel(keyboard: keyboard, landscape: landscape, pages: pages, record: record)
    }

    private func update(_ view: KeyInputView) {
        view.keyboard = keyboard
        view.onEnd = { if active { active = false } }
        view.strip.rootView = strip
        view.panel.rootView = panel
        view.show(macKeys: showingMacKeys, landscape: landscape)
    }

    final class KeyInputView: HardwareKeysView, UIKeyInput {
        var onEnd: (() -> Void)?
        let strip: UIHostingController<MacKeysStrip>
        let panel: UIHostingController<MacKeysPanel>
        private let stripView = SizedView(height: MacKeysStrip.height)
        private let panelView = SizedInputView(height: 0)
        private var showsMacKeys = false

        /// The iPhone keyboard's own height (without the strip), upright and on its side, as last seen: the Mac keys
        /// take the same.
        private static var typingHeights: [Bool: CGFloat] = [:]

        init(strip: MacKeysStrip, panel: MacKeysPanel) {
            self.strip = UIHostingController(rootView: strip)
            self.panel = UIHostingController(rootView: panel)
            super.init(frame: .zero)
            // The strip sits on the keyboard, away from the home indicator: no safe area to pad itself by. Its holder
            // keeps the sides' (on its side, the screen's edges there never took a touch).
            self.strip.safeAreaRegions = []
            stripView.embed(self.strip.view, insideSafeSides: true)
            panelView.embed(self.panel.view)
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChange(_:)),
                                                   name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var inputAccessoryView: UIView? { stripView }
        override var inputView: UIView? { showsMacKeys ? panelView : nil }

        func show(macKeys: Bool, landscape: Bool) {
            panelView.height = Self.typingHeights[landscape] ?? (landscape ? 200 : 300)
            guard macKeys != showsMacKeys else { return }
            showsMacKeys = macKeys
            if isFirstResponder { reloadInputViews() }
        }

        @objc private func keyboardWillChange(_ notification: Notification) {
            guard isFirstResponder, !showsMacKeys, let window,
                  let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let typing = frame.height - stripView.bounds.height
            // Only the whole keyboard, at the bottom: not the strip alone (a hardware keyboard) or one sliding away.
            guard frame.maxY >= window.bounds.maxY - 1, typing > 120 else { return }
            Self.typingHeights[window.bounds.width > window.bounds.height] = typing
        }

        var hasText: Bool { true }
        var autocorrectionType: UITextAutocorrectionType { get { .no } set {} }
        var autocapitalizationType: UITextAutocapitalizationType { get { .none } set {} }
        var spellCheckingType: UITextSpellCheckingType { get { .no } set {} }
        var smartQuotesType: UITextSmartQuotesType { get { .no } set {} }
        var smartDashesType: UITextSmartDashesType { get { .no } set {} }
        var smartInsertDeleteType: UITextSmartInsertDeleteType { get { .no } set {} }
        var keyboardAppearance: UIKeyboardAppearance { get { .dark } set {} }

        func insertText(_ text: String) { keyboard?.type(text) }
        func deleteBackward() { keyboard?.deleteBackward() }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { onEnd?() }
            return resigned
        }
    }

    /// The strip's holder: as tall as the strip, as wide as the keyboard. Sized by its constraints (a flexible height
    /// let the system grow it by the home indicator's inset, leaving a gap above the keyboard).
    final class SizedView: UIView {
        private let height: CGFloat

        init(height: CGFloat) {
            self.height = height
            super.init(frame: CGRect(x: 0, y: 0, width: 0, height: height))
            translatesAutoresizingMaskIntoConstraints = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: height) }
    }

    /// The Mac keys' holder, in the keyboard's place and with its look, at the height it's given. A height constraint,
    /// not an intrinsic size: the hosted keys' own ideal height won over that and left the panel no height at all.
    final class SizedInputView: UIInputView {
        private var heightConstraint: NSLayoutConstraint?
        var height: CGFloat {
            didSet { heightConstraint?.constant = height }
        }

        init(height: CGFloat) {
            self.height = height
            super.init(frame: CGRect(x: 0, y: 0, width: 0, height: height), inputViewStyle: .keyboard)
            allowsSelfSizing = true
            translatesAutoresizingMaskIntoConstraints = false
            let constraint = heightAnchor.constraint(equalToConstant: height)
            constraint.priority = .init(999)
            constraint.isActive = true
            heightConstraint = constraint
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }
}

extension UIView {
    /// `child` fills this view, on a clear background.
    fileprivate func embed(_ child: UIView, insideSafeSides: Bool = false) {
        child.backgroundColor = .clear
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        let leading = insideSafeSides ? safeAreaLayoutGuide.leadingAnchor : leadingAnchor
        let trailing = insideSafeSides ? safeAreaLayoutGuide.trailingAnchor : trailingAnchor
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: leading), child.trailingAnchor.constraint(equalTo: trailing),
            child.topAnchor.constraint(equalTo: topAnchor), child.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

/// A hardware keyboard on the iPhone, while the Mac's screen is open and the Mac keys aren't up: its presses go to the
/// Mac as presses, modifiers included. Invisible; it brings up no keyboard.
struct HardwareKeys: UIViewRepresentable {
    var keyboard: MacKeyboard
    var active: Bool

    func makeUIView(context: Context) -> HardwareKeysView { HardwareKeysView() }

    func updateUIView(_ view: HardwareKeysView, context: Context) {
        view.keyboard = keyboard
        if active, !view.isFirstResponder {
            DispatchQueue.main.async { _ = view.becomeFirstResponder() }
        } else if !active, view.isFirstResponder {
            _ = view.resignFirstResponder()
        }
    }
}

/// Passes a hardware keyboard's presses to the Mac: each key down and up by its Mac key code, the media keys as the
/// Mac's. Keys with no Mac equivalent go on to iOS. iOS keeps a few combinations for itself and never delivers them
/// (⌘⇥, ⌘Space, ⌘H, and the Globe key's).
class HardwareKeysView: UIView {
    var keyboard: MacKeyboard?

    /// None, said outright: taking over from a text view whose keyboard was still going away, UIKit kept that keyboard for
    /// this view and brought it back with the next turn or menu, which closed the menu.
    private let noKeyboard = UIView()

    override var canBecomeFirstResponder: Bool { true }
    override var inputView: UIView? { noKeyboard }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let usage = press.key?.keyCode.rawValue, let keyboard else { unhandled.insert(press); continue }
            if let system = HIDKeys.systemKey(usage) {
                keyboard.system(system)
            } else if let code = HIDKeys.macCode(usage) {
                keyboard.press(code)
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        lift(presses, event: event) { super.pressesEnded($0, with: $1) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        lift(presses, event: event) { super.pressesCancelled($0, with: $1) }
    }

    private func lift(_ presses: Set<UIPress>, event: UIPressesEvent?,
                      passOn: (Set<UIPress>, UIPressesEvent?) -> Void) {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let usage = press.key?.keyCode.rawValue, let keyboard else { unhandled.insert(press); continue }
            if HIDKeys.systemKey(usage) != nil { continue }
            if let code = HIDKeys.macCode(usage) {
                keyboard.release(code, latching: false)
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty { passOn(unhandled, event) }
    }
}
