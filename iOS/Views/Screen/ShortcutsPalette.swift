import SwiftUI

/// A Mac shortcut: its name and its keys.
struct Shortcut: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var codes: [UInt16]

    init(_ name: String, _ codes: [UInt16]) {
        self.name = name
        self.codes = KeyCode.ordered(codes)
    }

    var keysLabel: String { codes.map(KeyCode.label).joined(separator: " ") }
    var spokenKeys: String { codes.map(KeyCode.spokenLabel).joined(separator: " ") }
}

/// The shortcuts the person recorded, kept on this iPhone for every Mac.
@Observable
final class SavedShortcuts {
    static let shared = SavedShortcuts()
    private static let key = "keys.shortcuts"

    private(set) var all: [Shortcut]

    init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        all = data.flatMap { try? JSONDecoder().decode([Shortcut].self, from: $0) } ?? []
    }

    func add(_ shortcut: Shortcut) {
        all.append(shortcut)
        save()
    }

    func remove(_ id: Shortcut.ID) {
        all.removeAll { $0.id == id }
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key)
    }
}

/// The Mac shortcuts people reach for, grouped, each with its keys; one tap sends it. Then the person's own, and the
/// recorder for more.
struct ShortcutsPalette: View {
    var keyboard: MacKeyboard
    /// Opens the recorder, which the screen presents (the palette sits in the keyboard's place, which can't).
    var record: (() -> Void)?
    private var saved = SavedShortcuts.shared

    init(keyboard: MacKeyboard, record: (() -> Void)?) {
        self.keyboard = keyboard
        self.record = record
    }

    var body: some View {
        List {
            Section("Yours") {
                ForEach(saved.all) { shortcut in
                    row(shortcut)
                        .swipeActions { Button("Delete", role: .destructive) { saved.remove(shortcut.id) } }
                        .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { saved.remove(shortcut.id) } }
                }
                if let record {
                    Button("Record a Shortcut", systemImage: "record.circle", action: record)
                }
            }
            ForEach(Self.groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.shortcuts) { row($0) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 44)
    }

    private func row(_ shortcut: Shortcut) -> some View {
        Button { keyboard.chord(shortcut.codes) } label: {
            HStack {
                Text(shortcut.name).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(shortcut.keysLabel)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(shortcut.name)
        .accessibilityValue(shortcut.spokenKeys)
    }

    struct Group {
        var title: String
        var shortcuts: [Shortcut]
    }

    private static let cmd = KeyCode.command, shift = KeyCode.shift, option = KeyCode.option, control = KeyCode.control

    static let groups: [Group] = [
        Group(title: "System", shortcuts: [
            Shortcut("Spotlight", [cmd, KeyCode.space]),
            Shortcut("Switch to Last App", [cmd, KeyCode.tab]),
            Shortcut("Mission Control", [control, KeyCode.up]),
            Shortcut("App Exposé", [control, KeyCode.down]),
            Shortcut("Show Desktop", [cmd, KeyCode.function(3)]),
            Shortcut("Previous Space", [control, KeyCode.left]),
            Shortcut("Next Space", [control, KeyCode.right]),
            Shortcut("Force Quit", [cmd, option, KeyCode.escape]),
            Shortcut("Lock Screen", [control, cmd, KeyCode.q]),
            Shortcut("Emoji & Symbols", [control, cmd, KeyCode.space]),
            Shortcut("Notification Centre", [KeyCode.function, KeyCode.n]),
            Shortcut("Dictation", [KeyCode.function, KeyCode.d]),
        ]),
        Group(title: "Screenshots", shortcuts: [
            Shortcut("Whole Screen", [cmd, shift, KeyCode.three]),
            Shortcut("Part of the Screen", [cmd, shift, KeyCode.four]),
            Shortcut("Screenshot Tools", [cmd, shift, KeyCode.five]),
        ]),
        Group(title: "Apps & Windows", shortcuts: [
            Shortcut("Quit", [cmd, KeyCode.q]),
            Shortcut("Hide", [cmd, KeyCode.h]),
            Shortcut("Hide Others", [cmd, option, KeyCode.h]),
            Shortcut("Close Window", [cmd, KeyCode.w]),
            Shortcut("Minimise", [cmd, KeyCode.m]),
            Shortcut("Next Window", [cmd, KeyCode.grave]),
            Shortcut("Full Screen", [control, cmd, KeyCode.f]),
            Shortcut("New Window", [cmd, KeyCode.n]),
            Shortcut("New Tab", [cmd, KeyCode.t]),
            Shortcut("Reopen Closed Tab", [cmd, shift, KeyCode.t]),
            Shortcut("Settings", [cmd, KeyCode.comma]),
        ]),
        Group(title: "Editing", shortcuts: [
            Shortcut("Undo", [cmd, KeyCode.z]),
            Shortcut("Redo", [cmd, shift, KeyCode.z]),
            Shortcut("Cut", [cmd, KeyCode.x]),
            Shortcut("Copy", [cmd, KeyCode.c]),
            Shortcut("Paste", [cmd, KeyCode.v]),
            Shortcut("Paste and Match Style", [cmd, option, shift, KeyCode.v]),
            Shortcut("Select All", [cmd, KeyCode.a]),
            Shortcut("Find", [cmd, KeyCode.f]),
            Shortcut("Find Next", [cmd, KeyCode.g]),
            Shortcut("Save", [cmd, KeyCode.s]),
            Shortcut("Open", [cmd, KeyCode.o]),
            Shortcut("Print", [cmd, KeyCode.p]),
        ]),
        Group(title: "Moving in Text", shortcuts: [
            Shortcut("Start of Line", [cmd, KeyCode.left]),
            Shortcut("End of Line", [cmd, KeyCode.right]),
            Shortcut("Top", [cmd, KeyCode.up]),
            Shortcut("Bottom", [cmd, KeyCode.down]),
            Shortcut("Word Left", [option, KeyCode.left]),
            Shortcut("Word Right", [option, KeyCode.right]),
            Shortcut("Delete Word", [option, KeyCode.delete]),
            Shortcut("Delete to Line Start", [cmd, KeyCode.delete]),
        ]),
        Group(title: "Finder", shortcuts: [
            Shortcut("Go to Folder", [cmd, shift, KeyCode.g]),
            Shortcut("New Folder", [cmd, shift, KeyCode.n]),
            Shortcut("Get Info", [cmd, KeyCode.i]),
            Shortcut("Move to Bin", [cmd, KeyCode.delete]),
            Shortcut("Empty Bin", [cmd, shift, KeyCode.delete]),
            Shortcut("Show Hidden Files", [cmd, shift, KeyCode.period]),
        ]),
    ]
}

/// Records a shortcut: arm the modifiers on the strip, then press the key, a letter on the iPhone's keyboard or one of
/// the Mac keys; name it, save. Nothing reaches the Mac while recording.
struct ShortcutRecorder: View {
    @Environment(\.dismiss) private var dismiss
    @State private var recorder = MacKeyboard()
    @State private var codes: [UInt16] = []
    @State private var name = ""
    @State private var listening = true
    @State private var showingMacKeys = false
    @State private var sink = Sink()

    /// Gathers what the recorder's keyboard would send: a key going down under the modifiers then down is the
    /// shortcut; a character typed with none is its key alone.
    final class Sink {
        var onCombo: ([UInt16]) -> Void = { _ in }
        private var modifiers: [UInt16] = []

        func take(_ input: ScreenInputParams) {
            switch input.action {
            case .keyDown where input.isRepeat != true:
                guard let code = input.keyCode else { return }
                if KeyCode.isModifier(code) {
                    if !modifiers.contains(code) { modifiers.append(code) }
                } else {
                    onCombo(modifiers + [code])
                }
            case .keyUp:
                if let code = input.keyCode { modifiers.removeAll { $0 == code } }
            case .type:
                guard let text = input.text, text.count == 1, let key = KeyCode.forCharacter(text.first!) else { return }
                onCombo(key.shift ? [KeyCode.shift, key.code] : [key.code])
            case .key:
                let named = ["return": KeyCode.returnKey, "tab": KeyCode.tab, "delete": KeyCode.delete]
                if let code = input.key.flatMap({ named[$0] }) { onCombo([code]) }
            default:
                break
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Button { listening = true } label: {
                    Text(codes.isEmpty ? "Press the keys" : codes.map(KeyCode.label).joined(separator: " "))
                        .font(codes.isEmpty ? .title3 : .title.monospaced())
                        .foregroundStyle(codes.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .glassEffect(listening ? .regular.tint(Theme.amber.opacity(0.18)) : .regular, in: .rect(cornerRadius: 18))
                .accessibilityLabel(codes.isEmpty ? "No keys yet" : codes.map(KeyCode.spokenLabel).joined(separator: " "))
                .accessibilityHint("Listens for the keys")
                Text("Tap ⌘ ⌥ ⌃ ⇧ or fn on the strip, then a key: a letter on the keyboard, or an F-key and more under Mac Keys.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TextField("Name, such as Next Tab", text: $name)
                    .submitLabel(.done)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 12))
                Spacer(minLength: 0)
            }
            .padding()
            .background {
                KeyCatcher(keyboard: recorder, active: $listening, showingMacKeys: $showingMacKeys,
                           pages: [.function, .navigation, .keypad])
            }
            .navigationTitle("Record a Shortcut")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        let title = name.trimmingCharacters(in: .whitespaces)
                        SavedShortcuts.shared.add(Shortcut(title.isEmpty ? codes.map(KeyCode.label).joined(separator: " ") : title, codes))
                        dismiss()
                    }
                    .disabled(codes.isEmpty)
                }
            }
            .onAppear {
                recorder.repeatTiming = nil
                sink.onCombo = { codes = KeyCode.ordered($0) }
                recorder.send = { [sink] in sink.take($0) }
            }
        }
        .presentationDetents([.large])
    }
}
