import SwiftUI

/// The live screen with the text box under it: a message box at the bottom, as in Messages, directly on the iPhone's
/// keyboard while that is up and above the bottom bar otherwise. The picture gets the room above it. The box shows the
/// ordinary draft (`showingDraft`), or a text field on the Mac that this phone tapped (`LiveField`).
struct TextBoxDock<Stage: View>: View {
    var draft: TextBox
    var live: LiveField
    @Binding var showingDraft: Bool
    /// The box has the iPhone's keyboard.
    @Binding var typing: Bool
    var landscape: Bool
    /// The Mac keys are up: a text that was kept waits until they go.
    var keysUp: Bool
    var perform: (TextBox.Step) async throws -> Void
    var macClipboard: () async throws -> String?
    @ViewBuilder var stage: Stage
    @State private var expanded = false

    private var isShown: Bool { live.isOpen || showingDraft || (live.kept != nil && !keysUp) }

    var body: some View {
        DockLayout(expanded: expanded) {
            stage
            if isShown {
                TextBoxBar(draft: draft, live: live, showingDraft: $showingDraft, typing: $typing, expanded: $expanded,
                           landscape: landscape, perform: perform, macClipboard: macClipboard)
            }
        }
        .onChange(of: live.isOpen) { _, open in
            if open { showingDraft = false }
        }
        .onChange(of: isShown) {
            expanded = false
            if !isShown { typing = false }
        }
    }
}

/// The stage above, the box below, in one pass: measured afterwards, the picture would follow the box a frame late.
/// Expanded, the box covers the stage, which keeps the size it had.
private struct DockLayout: Layout {
    var expanded: Bool

    struct Cache { var compact: CGFloat? }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard let stage = subviews.first else { return }
        guard let box = subviews.dropFirst().first else {
            return stage.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
        // A third of the room at least stays the picture's.
        let limit = (bounds.height * 2 / 3).rounded(.down)
        let compact = expanded ? min(cache.compact ?? limit, limit)
            : min(box.sizeThatFits(ProposedViewSize(width: bounds.width, height: limit)).height, bounds.height)
        cache.compact = compact
        stage.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height - compact))
        box.place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading,
                  proposal: ProposedViewSize(width: bounds.width, height: expanded ? bounds.height : compact))
    }
}

/// The box itself: close at its side; in it a line on what goes on (when there is something to say), the text, the menu
/// and the round button that sends.
private struct TextBoxBar: View {
    var draft: TextBox
    var live: LiveField
    @Binding var showingDraft: Bool
    @Binding var typing: Bool
    @Binding var expanded: Bool
    var landscape: Bool
    var perform: (TextBox.Step) async throws -> Void
    var macClipboard: () async throws -> String?
    @State private var editor = TextBoxEditor.Handle()
    /// There is more text than the box shows.
    @State private var overflows = false
    /// An edit has been on its way long enough to say so.
    @State private var slow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let control: CGFloat = 44

    /// What an ordinary box holds: the person's draft while they have it open, or what a field that is gone left.
    private var box: TextBox { showingDraft ? draft : live.kept ?? draft }
    private var text: any BoxText { live.isOpen ? live : box }
    /// A field for one line: the keyboard's return key presses Return on the Mac.
    private var oneLine: Bool { live.isOpen && live.field?.multiline == false }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            Button("Close", systemImage: "xmark", action: close)
                .font(.body.weight(.medium))
                .frame(width: Self.control, height: Self.control)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            VStack(alignment: .leading, spacing: 0) {
                statusLine
                HStack(alignment: .bottom, spacing: 0) {
                    TextBoxEditor(text: text, live: live, handle: editor, lines: landscape ? 3 : 6, expanded: expanded,
                                  returnKeySends: oneLine, sendReturn: pressReturn, keyboardAsks: draft.keyboardAsks,
                                  draft: draft, typing: $typing, overflows: $overflows)
                        .overlay(alignment: .topLeading) { placeholder }
                    if landscape { expandButton }
                    menu
                    sendButton
                }
            }
            .overlay(alignment: .topTrailing) {
                if !landscape { expandButton }
            }
            // Expanded it covers the picture: darker, or its colours would show through behind the words.
            .glassEffect(expanded ? .regular.tint(Theme.space.opacity(0.85)) : .regular, in: .rect(cornerRadius: Self.control / 2))
        }
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .onChange(of: text.text.isEmpty) { _, empty in
            if empty { expanded = false }
        }
        .task(id: live.field?.settled) {
            slow = false
            guard live.field?.settled == false else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { slow = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("textBox")
    }

    // MARK: Parts

    /// What there is to say, and whether it is an error. An ordinary draft has nothing to say.
    private var status: (text: String, isError: Bool)? {
        if live.isOpen {
            if let error = live.error { return (error, true) }
            if live.returning || slow { return (live.isOnline ? "Sending…" : "Not connected. Your text is kept here.", false) }
            return (live.done ?? "\(live.app), live", false)
        }
        if let error = box.error { return (error, true) }
        return (box.done ?? box.note).map { ($0, false) }
    }

    @ViewBuilder private var statusLine: some View {
        if let status {
            Text(status.text)
                .font(.footnote)
                .foregroundStyle(status.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, TextBoxEditor.inset.left)
                // Clear of the expand button.
                .padding(.trailing, landscape ? 14 : Self.control)
                .padding(.top, 9)
                .padding(.bottom, -5)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityIdentifier(status.isError ? "textBoxError" : "textBoxStatus")
        }
    }

    @ViewBuilder private var placeholder: some View {
        if text.text.isEmpty {
            Text(live.isOpen ? "Text in \(live.app)" : "Write or paste here")
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .padding(.leading, TextBoxEditor.inset.left)
                .padding(.top, TextBoxEditor.inset.top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var expandButton: some View {
        if overflows || expanded {
            Button(expanded ? "Make Smaller" : "Make Larger",
                   systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { expanded.toggle() }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: Self.control, height: Self.control)
            .contentShape(.rect)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }

    private var menu: some View {
        Menu {
            if live.isOpen { liveOptions } else { options }
        } label: {
            Label("Send Options", systemImage: "ellipsis")
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: Self.control, height: Self.control)
                .contentShape(.rect)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private var sendButton: some View {
        if live.isOpen ? live.returning : box.busy {
            ProgressView()
                .frame(width: Self.control, height: Self.control)
                .accessibilityLabel("Sending")
        } else if live.isOpen {
            Button(action: pressReturn) { round("Return", "return") }
                .accessibilityIdentifier("textBoxReturn")
                .accessibilityHint("Presses Return on the Mac, once it has all of the text.")
        } else {
            Button { send(.insert) } label: { round("Insert", "arrow.up") }
                .disabled(box.text.isEmpty)
                .accessibilityHint("Pastes the text on the Mac, where its cursor is.")
        }
    }

    private func round(_ title: String, _ symbol: String) -> some View {
        SendLabel(title: title, symbol: symbol)
            .frame(width: Self.control, height: Self.control)
            .contentShape(.rect)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private var options: some View {
        Section {
            Button("Insert and Press Return", systemImage: "return") { send(.insertAndReturn) }
            Button {
                send(.type)
            } label: {
                Label("Type It Key by Key", systemImage: "keyboard")
                Text("For fields that refuse a paste. New lines press Return.")
            }
            Button("Copy to Mac Clipboard", systemImage: "doc.on.clipboard") { send(.copy) }
        }
        .disabled(box.text.isEmpty || box.busy)
        Button("Add Mac Clipboard Here", systemImage: "square.and.arrow.down") {
            Task { await box.bring(from: macClipboard, insert: editor.insert) }
        }
        .disabled(box.busy)
    }

    @ViewBuilder private var liveOptions: some View {
        Button("Copy to Mac Clipboard", systemImage: "doc.on.clipboard") {
            Task { await live.run({ try await perform(.clipboard(live.text)) }, said: "On the Mac's clipboard.") }
        }
        .disabled(live.text.isEmpty || live.returning)
        Button("Add Mac Clipboard Here", systemImage: "square.and.arrow.down") {
            Task { await live.bring(from: macClipboard, insert: editor.insert) }
        }
        .disabled(live.returning)
    }

    // MARK: Actions

    private func close() {
        // What an input method still holds is part of the draft.
        editor.commit?()
        if live.isOpen { live.close() } else if showingDraft { showingDraft = false } else { live.discard() }
    }

    private func pressReturn() {
        Task { await live.pressReturn { try await perform(.pressReturn) } }
    }

    private func send(_ how: TextBox.Send) {
        editor.commit?()
        Task { await box.send(how, perform: perform) }
    }
}

/// The send button's disc: the accent, grey while there's nothing to send.
private struct SendLabel: View {
    var title: String
    var symbol: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(isEnabled ? AnyShapeStyle(Theme.onAccent) : AnyShapeStyle(.secondary))
            .frame(width: 32, height: 32)
            .background(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: .circle)
    }
}
