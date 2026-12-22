import SwiftUI
import UIKit

/// The text box's `UITextView`. It changes nothing it's given: no smart quotes or dashes, no correction, no capitals
/// (SwiftUI's `TextEditor` can't turn the smart punctuation off, and this is often code). The system's own selection,
/// edit menu and undo. It is as high as its text, up to `lines`, and scrolls from there; the text view itself always
/// scrolls, so only what is in view is laid out, however long the text.
struct TextBoxEditor: UIViewRepresentable {
    /// Puts text in at the cursor, from outside.
    final class Handle {
        weak var view: UITextView?
        /// Ends an input method's marked text, which is part of the text.
        var commit: (() -> Void)?

        func insert(_ text: String) { view?.insertText(text) }
    }

    /// One line of body text is as high as the buttons beside it.
    static let inset = UIEdgeInsets(top: 11.5, left: 14, bottom: 11.5, right: 0)

    var text: any BoxText
    var live: LiveField
    var handle: Handle
    /// The most lines in view while it isn't expanded.
    var lines: Int
    /// As high as there is room.
    var expanded: Bool
    /// The keyboard's return key is the Mac's Return.
    var returnKeySends: Bool
    var sendReturn: () -> Void
    var keyboardAsks: Int
    var draft: TextBox
    @Binding var typing: Bool
    @Binding var overflows: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> BoxTextView {
        let view = BoxTextView()
        view.delegate = context.coordinator
        view.dress()
        view.alwaysBounceVertical = true
        view.showsVerticalScrollIndicator = true
        view.accessibilityLabel = "Text for the Mac"
        view.accessibilityIdentifier = "textBoxEditor"
        return view
    }

    func updateUIView(_ view: BoxTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.editor = self
        handle.view = view
        live.show = { [weak view, weak coordinator] edits, selection in
            if let view { coordinator?.show(edits, selection, in: view) }
        }
        let commit = { [weak view, weak coordinator] in
            if let view { coordinator?.commit(view) }
        }
        (live.commit, handle.commit) = (commit, commit)
        coordinator.load(text, into: view)
        if view.returnKeyType != (returnKeySends ? .go : .default) {
            view.returnKeyType = returnKeySends ? .go : .default
            if view.isFirstResponder { view.reloadInputViews() }
        }
        view.onOverflow = { [$overflows] more in
            if $overflows.wrappedValue != more { $overflows.wrappedValue = more }
        }
        view.lines = lines
        view.expanded = expanded
        if keyboardAsks != draft.keyboardGiven {
            draft.keyboardGiven = keyboardAsks
            // Once it is in the window, and past the update that puts the Mac keys away.
            DispatchQueue.main.async { [weak view] in _ = view?.becomeFirstResponder() }
        }
    }

    static func dismantleUIView(_ view: BoxTextView, coordinator: Coordinator) {
        let live = coordinator.editor.live
        (live.show, live.commit) = (nil, nil)
        live.hasKeyboard = false
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: BoxTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        guard width > 40, width.isFinite else { return CGSize(width: width, height: view.height(lines: 1)) }
        let natural = view.compactHeight(width: width)
        let room = proposal.height ?? natural
        return CGSize(width: width, height: max(view.height(lines: 1), expanded && room.isFinite ? room : min(natural, room)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var editor: TextBoxEditor
        private var composing = false
        /// The text view is being changed from here, not by the person.
        private var applying = false
        private var source: (box: ObjectIdentifier, field: Int?)?

        init(_ editor: TextBoxEditor) { self.editor = editor }

        /// Shows another text: the box came up, was sent, or shows another field.
        func load(_ text: any BoxText, into view: BoxTextView) {
            let now = (box: ObjectIdentifier(text), field: editor.live.isOpen ? editor.live.field?.id : nil)
            let other = source.map { $0.box != now.box || $0.field != now.field } ?? true
            source = now
            let same = view.text.isExactly(text.text)
            if same, !other { return }
            applying = true
            defer { applying = false }
            if !same {
                view.text = text.text
                let end = view.textStorage.length
                let start = text.start ?? TextRange(start: end)
                view.selectedRange = NSRange(location: min(start.start, end), length: min(start.length, max(0, end - start.start)))
                view.revealsCursor = true
            }
            // Undo would bring back another text's words.
            view.undoManager?.removeAllActions()
        }

        /// The view holds the text it changes for: not another field's, whose own comes with the next load.
        private var isCurrent: Bool {
            guard let source, source.box == ObjectIdentifier(editor.text) else { return false }
            return editor.text !== editor.live || source.field == editor.live.field?.id
        }

        /// Ends marked text and hands the text on: UIKit doesn't always tell of it.
        func commit(_ view: UITextView) {
            guard composing || view.markedTextRange != nil else { return }
            view.unmarkText()
            composing = false
            guard isCurrent else { return }
            editor.text.typed(view.text, selection: Self.selection(view), composing: false)
        }

        /// Changes of the Mac's: only those stretches are replaced. The cursor stays at its words and the text where it is
        /// on the screen.
        func show(_ edits: [TextEdit], _ selection: TextRange, in view: BoxTextView) {
            guard isCurrent, editor.live.field?.follows(view.text, by: edits) == true else {
                // The box isn't there yet: all of the text, once SwiftUI had its turn to bring it.
                DispatchQueue.main.async { [weak self, weak view] in
                    guard let self, let view, editor.live.isOpen else { return }
                    load(editor.live, into: view)
                }
                return
            }
            applying = true
            defer { applying = false }
            let anchor = view.anchor()
            view.inputDelegate?.textWillChange(view)
            view.textStorage.beginEditing()
            for edit in edits {
                view.textStorage.replaceCharacters(in: NSRange(location: edit.start, length: edit.length),
                                                   with: NSAttributedString(string: edit.text, attributes: view.plain))
            }
            view.textStorage.endEditing()
            view.selectedRange = NSRange(location: selection.start, length: selection.length)
            view.inputDelegate?.textDidChange(view)
            // The steps before it were taken on a text that is no longer there.
            view.undoManager?.removeAllActions()
            view.invalidateIntrinsicContentSize()
            if let anchor { view.keep(anchor, over: edits) }
        }

        func textViewDidBeginEditing(_ view: UITextView) {
            editor.typing = true
            editor.live.hasKeyboard = true
        }

        func textViewDidEndEditing(_ view: UITextView) {
            editor.typing = false
            editor.live.hasKeyboard = false
        }

        /// Held still while it's on its way to the Mac.
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if editor.text.busy { return false }
            if editor.returnKeySends, text == "\n" {
                editor.sendReturn()
                return false
            }
            return true
        }

        func textViewDidChange(_ view: UITextView) {
            guard !applying, isCurrent else { return }
            composing = view.markedTextRange != nil
            editor.text.typed(view.text, selection: Self.selection(view), composing: composing)
            view.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            guard !applying, isCurrent else { return }
            // An input method can finish without another change of the text.
            if composing, view.markedTextRange == nil { return textViewDidChange(view) }
            editor.text.moved(to: Self.selection(view))
        }

        private static func selection(_ view: UITextView) -> TextRange {
            TextRange(start: view.selectedRange.location, length: view.selectedRange.length)
        }

        /// Pulled down past its first line: the keyboard goes away, and the box stays.
        func scrollViewDidScroll(_ view: UIScrollView) {
            guard view.isTracking, view.isFirstResponder, view.contentOffset.y < 0,
                  view.panGestureRecognizer.translation(in: view).y > 30 else { return }
            view.resignFirstResponder()
        }
    }
}

final class BoxTextView: UITextView {
    var lines = 6 {
        didSet { if lines != oldValue { invalidateIntrinsicContentSize() } }
    }
    var expanded = false {
        didSet { if expanded != oldValue { revealsCursor = true } }
    }
    /// The cursor is brought into view with the next layout.
    var revealsCursor = false {
        didSet { if revealsCursor { setNeedsLayout() } }
    }
    var onOverflow: ((Bool) -> Void)?

    /// The same text view, for measuring the start of the text: at most what the box can show.
    private lazy var ruler: UITextView = {
        let ruler = UITextView()
        ruler.dress()
        ruler.isScrollEnabled = false
        return ruler
    }()
    private var lineMeasured: (font: UIFont?, first: CGFloat, next: CGFloat)?
    private var measured: (text: String, width: CGFloat, font: UIFont?, height: CGFloat)?

    /// The look of all text in it.
    var plain: [NSAttributedString.Key: Any] { [.font: font ?? .preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label] }

    func height(lines: Int) -> CGFloat {
        if lineMeasured?.font != font {
            ruler.font = font
            func height(_ text: String) -> CGFloat {
                ruler.text = text
                return ruler.sizeThatFits(CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)).height
            }
            // The font's own line height leaves out what the text view puts between two lines.
            let one = height("x")
            lineMeasured = (font, one, height("x\nx") - one)
        }
        guard let lineMeasured else { return 44 }
        return (lineMeasured.first + lineMeasured.next * CGFloat(lines - 1)).rounded(.up)
    }

    /// As high as the text, up to `lines`.
    func compactHeight(width: CGFloat) -> CGFloat { min(naturalHeight(width: width), height(lines: lines)) }

    /// The text's height, or for a long one that of its start, which is higher than any box: 2,000 letters.
    private func naturalHeight(width: CGFloat) -> CGFloat {
        let all = textStorage.mutableString
        var length = min(all.length, 2000)
        if length < all.length { length = all.rangeOfComposedCharacterSequence(at: length).location }
        let start = all.substring(with: NSRange(location: 0, length: length))
        if let measured, measured.width == width, measured.font == font, measured.text.isExactly(start) { return measured.height }
        ruler.font = font
        ruler.text = start
        let height = ruler.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
        measured = (start, width, font, height)
        return height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 40 else { return }
        let more = naturalHeight(width: bounds.width) > bounds.height + 1
        // UIKit scrolls to a new line before the box has grown for it: back to the top once everything fits.
        if !more, !isTracking, !isDecelerating, contentOffset.y != 0 { contentOffset.y = 0 }
        if revealsCursor {
            revealsCursor = false
            scrollRangeToVisible(selectedRange)
        }
        // Not while SwiftUI lays out.
        DispatchQueue.main.async { [weak self] in self?.onOverflow?(more) }
    }

    /// A place in the text and how far below the box's top edge it is: the cursor if it's in view, or the first line.
    func anchor() -> (at: Int, y: CGFloat)? {
        guard contentSize.height > bounds.height + 1 else { return nil }
        let cursor = caretRect(for: selectedTextRange?.start ?? beginningOfDocument)
        if cursor.minY >= contentOffset.y, cursor.maxY <= contentOffset.y + bounds.height {
            return (selectedRange.location, cursor.minY - contentOffset.y)
        }
        guard let first = closestPosition(to: CGPoint(x: textContainerInset.left, y: contentOffset.y + textContainerInset.top))
        else { return nil }
        return (offset(from: beginningOfDocument, to: first), caretRect(for: first).minY - contentOffset.y)
    }

    /// Scrolls so that the anchor is where it was, once `edits` have happened.
    func keep(_ anchor: (at: Int, y: CGFloat), over edits: [TextEdit]) {
        layoutIfNeeded()
        let at = edits.reduce(TextRange(start: anchor.at)) { $0.moved(over: $1) }.start
        guard let place = position(from: beginningOfDocument, offset: at) else { return }
        let most = max(0, contentSize.height - bounds.height)
        contentOffset.y = min(most, max(0, caretRect(for: place).minY - anchor.y))
    }
}

extension UITextView {
    fileprivate func dress() {
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        textColor = .label
        backgroundColor = .clear
        textContainerInset = TextBoxEditor.inset
        textContainer.lineFragmentPadding = 0
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        inlinePredictionType = .no
    }
}
