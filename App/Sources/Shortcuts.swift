import AppKit
import NodCore
import SwiftUI

/// What a key does in the mail view. Each command has one shortcut, changeable in Settings → Zkratky.
/// The defaults follow Apple Mail, except Archivovat on ⌫, the key a mail list is cleared with.
enum MailCommand: String, CaseIterable {
    case archive, trash, done, toggleRead, spam, reply, replyAll, forward, selectAll, newMessage, search, closeDetail

    var title: String {
        switch self {
        case .archive: "Archivovat"
        case .trash: "Smazat"
        case .done: "Vyřídím sám"
        case .toggleRead: "Přečtené, nepřečtené"
        case .spam: "Spam"
        case .reply: "Odpovědět"
        case .replyAll: "Odpovědět všem"
        case .forward: "Přeposlat"
        case .selectAll: "Vybrat všechny zprávy"
        case .newMessage: "Nová zpráva"
        case .search: "Hledat"
        case .closeDetail: "Zavřít zprávu"
        }
    }

    var symbol: String {
        switch self {
        case .archive: "archivebox"
        case .trash: "trash"
        case .done: "checkmark"
        case .toggleRead: "envelope.badge"
        case .spam: "xmark.bin"
        case .reply: "arrowshape.turn.up.left"
        case .replyAll: "arrowshape.turn.up.left.2"
        case .forward: "arrowshape.turn.up.right"
        case .selectAll: "checklist"
        case .newMessage: "square.and.pencil"
        case .search: "magnifyingglass"
        case .closeDetail: "xmark"
        }
    }

    var standard: Shortcut {
        switch self {
        case .archive: Shortcut(key: "delete")
        case .trash: Shortcut(key: "delete", mods: .command)
        case .done: Shortcut(key: "d", mods: .command)
        case .toggleRead: Shortcut(key: "u", mods: [.command, .shift])
        case .spam: Shortcut(key: "j", mods: [.command, .shift])
        case .reply: Shortcut(key: "r", mods: .command)
        case .replyAll: Shortcut(key: "r", mods: [.command, .shift])
        case .forward: Shortcut(key: "f", mods: [.command, .shift])
        case .selectAll: Shortcut(key: "a", mods: .command)
        case .newMessage: Shortcut(key: "n", mods: .command)
        case .search: Shortcut(key: "f", mods: .command)
        case .closeDetail: Shortcut(key: "escape")
        }
    }
}

/// A key and its modifiers, as pressed. Special keys go by name ("delete", "return"), others by their lowercase character.
struct Shortcut: Codable, Hashable {
    struct Mods: OptionSet, Codable, Hashable {
        let rawValue: Int
        static let command = Mods(rawValue: 1)
        static let shift = Mods(rawValue: 2)
        static let option = Mods(rawValue: 4)
        static let control = Mods(rawValue: 8)
    }

    var key: String
    var mods: Mods = []

    /// No shortcut: what Settings stores when the owner takes one away.
    static let none = Shortcut(key: "")
    /// Select all, copy, paste, cut and undo keep their text meaning while text has the cursor.
    static let textEditing: Set<Shortcut> = Set(["a", "c", "v", "x", "z"].map { Shortcut(key: $0, mods: .command) } + [Shortcut(key: "z", mods: [.command, .shift])])

    /// Without ⌘ or ⌃ the key writes text or moves the cursor, so it acts only when no text has the cursor.
    var worksInText: Bool { !mods.isDisjoint(with: [.command, .control]) && key.count == 1 }

    init(key: String, mods: Mods = []) {
        self.key = key
        self.mods = mods
    }

    private static let named: [UInt16: String] = [
        51: "delete", 117: "forwardDelete", 36: "return", 76: "return", 48: "tab", 49: "space", 53: "escape",
        123: "left", 124: "right", 125: "down", 126: "up", 115: "home", 119: "end", 116: "pageUp", 121: "pageDown",
    ]

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var mods: Mods = []
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.control) { mods.insert(.control) }
        if let name = Self.named[event.keyCode] {
            key = name
        } else if let c = event.charactersIgnoringModifiers?.lowercased(), c.count == 1, c.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0xF700 }) {
            key = c
        } else {
            return nil
        }
        self.mods = mods
    }

    /// "⇧⌘R", "⌫".
    var label: String {
        var s = ""
        if mods.contains(.control) { s += "⌃" }
        if mods.contains(.option) { s += "⌥" }
        if mods.contains(.shift) { s += "⇧" }
        if mods.contains(.command) { s += "⌘" }
        switch key {
        case "delete": s += "⌫"
        case "forwardDelete": s += "⌦"
        case "return": s += "↩"
        case "tab": s += "⇥"
        case "space": s += "Mezerník"
        case "escape": s += "⎋"
        case "left": s += "←"
        case "right": s += "→"
        case "down": s += "↓"
        case "up": s += "↑"
        case "home": s += "↖"
        case "end": s += "↘"
        case "pageUp": s += "⇞"
        case "pageDown": s += "⇟"
        default: s += key.uppercased()
        }
        return s
    }

    static func saved() -> [String: Shortcut] {
        guard let data = UserDefaults.standard.data(forKey: "shortcuts") else { return [:] }
        return (try? JSONDecoder().decode([String: Shortcut].self, from: data)) ?? [:]
    }

    static func save(_ map: [String: Shortcut]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(map), forKey: "shortcuts")
    }
}

extension AppModel {
    func shortcut(for command: MailCommand) -> Shortcut? {
        let own = shortcutOverrides[command.rawValue] ?? command.standard
        return own.key.isEmpty ? nil : own
    }

    /// Gives the command this shortcut and takes it from any other command that had it.
    func setShortcut(_ shortcut: Shortcut?, for command: MailCommand) {
        var map = shortcutOverrides
        if let shortcut {
            for other in MailCommand.allCases where other != command && self.shortcut(for: other) == shortcut { map[other.rawValue] = Shortcut.none }
        }
        map[command.rawValue] = shortcut ?? Shortcut.none
        shortcutOverrides = map
    }

    /// "Odpovědět (⌘R)", for tooltips.
    func titled(_ command: MailCommand, _ title: String? = nil) -> String {
        let text = title ?? command.title
        return shortcut(for: command).map { "\(text) (\($0.label))" } ?? text
    }

    /// One key handler for the main window, ahead of menus and text fields, so a shortcut does the same wherever the
    /// focus is. Keys that write text (⌫, letters without ⌘) act only when no text field or editor has the cursor.
    func installShortcuts() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.takesUndo(event) { self.undoLast(); return nil }
            guard let command = self.command(for: event) else { return event }
            self.perform(command)
            return nil
        }
    }

    /// ⌘Z takes back what the bar at the bottom offers to take back, as long as no text has the cursor.
    private func takesUndo(_ event: NSEvent) -> Bool {
        guard view != .calendar, composing == nil, toasts.contains(where: { $0.revert != nil }), let window = event.window,
              window.attachedSheet == nil, !(window.firstResponder is NSText) else { return false }
        return Shortcut(event: event) == Shortcut(key: "z", mods: .command)
    }

    private func command(for event: NSEvent) -> MailCommand? {
        guard view != .calendar, composing == nil, feedbackFor == nil, confirmTrash == nil,
              let window = event.window, window.identifier?.rawValue.hasPrefix("main") == true || window.title == "Kayvni",
              window.attachedSheet == nil, let pressed = Shortcut(event: event) else { return nil }
        let inText = window.firstResponder is NSText
        return MailCommand.allCases.first { command in
            // On Dnes no conversation is open, so only writing a new message and searching have something to act on.
            if view == .today, command != .newMessage, command != .search { return false }
            // Esc is taken only when it has something to do: several picked to let go, or a conversation to close.
            if command == .closeDetail, picked.isEmpty, detailClosed || box == .drafts { return false }
            guard let own = shortcut(for: command), own == pressed else { return false }
            return !inText || (own.worksInText && !Shortcut.textEditing.contains(own))
        }
    }

    func perform(_ command: MailCommand) {
        switch command {
        case .newMessage: newMessage(); return
        case .search: focusSearch = true; return
        case .selectAll: if rows.count > 1 { picked = Set(rows.map(\.id)) }; return
        case .closeDetail: if picked.isEmpty { detailClosed = true } else { picked = [] }; return
        default: break
        }
        let ids = selectedIds
        guard box != .drafts, let shown = selection, let first = ids.first, let row = rows.first(where: { $0.id == first }) else { return }
        // Answering is for one conversation; with several picked those keys do nothing.
        if ids.count > 1, [.reply, .replyAll, .forward].contains(command) { return }
        switch command {
        case .archive: archive(ids)
        case .trash: if row.trashed { restoreFromTrash(ids) } else { askTrash(ids) }
        case .done: dismiss(ids)
        case .toggleRead: setRead(ids, rows.contains { ids.contains($0.id) && $0.unreadCount > 0 })
        case .spam: file(ids, as: row.category == .spam ? .normal : .spam, wholeSender: row.category == .spam ? false : nil)
        case .reply: reply(shown)
        case .replyAll: reply(shown, all: true)
        case .forward: forward(shown)
        case .newMessage, .search, .selectAll, .closeDetail: break
        }
    }
}

/// Settings → Zkratky: each command with its keys; click one and press new keys.
struct ShortcutSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                ForEach(MailCommand.allCases, id: \.self) { command in
                    LabeledContent {
                        ShortcutRecorder(command: command)
                    } label: {
                        Label(command.title, systemImage: command.symbol)
                    }
                }
            } footer: {
                Text("Klikni na zkratku a stiskni nové klávesy, Esc nechá původní. Klávesy bez ⌘ nebo ⌃, třeba ⌫, platí, jen když nepíšeš do textu. Šipky nahoru a dolů vždy procházejí zprávy, Enter potvrdí návrh od Clauda.")
            }
            Section {
                HStack {
                    Spacer()
                    Button("Obnovit výchozí zkratky") { model.shortcutOverrides = [:] }.disabled(model.shortcutOverrides.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The shortcut of one command as a button; clicked, it waits for the next key press.
private struct ShortcutRecorder: View {
    @Environment(AppModel.self) private var model
    let command: MailCommand
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button { recording ? stop() : start() } label: {
                Text(recording ? "Stiskni klávesy…" : model.shortcut(for: command)?.label ?? "Žádná")
                    .foregroundStyle(recording || model.shortcut(for: command) == nil ? Theme.sec : Theme.text)
                    .frame(minWidth: 120)
            }
            if model.shortcut(for: command) != nil, !recording {
                Button { model.setShortcut(nil, for: command) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Theme.ter).help("Odebrat zkratku")
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty {
                stop()
            } else if let pressed = Shortcut(event: event) {
                model.setShortcut(pressed, for: command)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}
