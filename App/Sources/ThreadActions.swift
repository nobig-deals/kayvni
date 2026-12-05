import NodCore
import SwiftUI

/// Buttons in the bar for the selected conversation. Their shortcuts follow Apple Mail.
struct ThreadActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = model.detail?.row.id, model.box != .drafts {
            let row = model.detail!.row
            HStack(spacing: 0) {
                icon("arrowshape.turn.up.left", "Odpovědět (⌘R)") { model.reply(id) }.keyboardShortcut("r", modifiers: .command)
                icon("arrowshape.turn.up.left.2", "Odpovědět všem (⇧⌘R)") { model.reply(id, all: true) }.keyboardShortcut("r", modifiers: [.command, .shift])
                icon("arrowshape.turn.up.right", "Přeposlat (⇧⌘F)") { model.forward(id) }.keyboardShortcut("f", modifiers: [.command, .shift])
                Theme.sep.frame(width: 1, height: 20).padding(.horizontal, 6)
                icon("archivebox", "Archivovat (⌃⌘A)") { model.archive(id) }.keyboardShortcut("a", modifiers: [.command, .control])
                if row.trashed {
                    icon("arrow.uturn.backward", "Vrátit z koše") { model.restoreFromTrash(id) }
                } else {
                    icon("trash", "Smazat (⌘⌫)") { model.askTrash(id) }.keyboardShortcut(.delete, modifiers: .command)
                }
                icon("xmark.bin", row.category == .spam ? "Není spam" : "Spam (⇧⌘J)") {
                    if row.category == .spam { model.file(id, as: .normal, wholeSender: false) } else { model.file(id, as: .spam) }
                }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                icon("hand.thumbsdown", "Claude to zařadil špatně") { model.feedbackFor = id }
                Theme.sep.frame(width: 1, height: 20).padding(.horizontal, 6)
                Button { model.showContact.toggle() } label: {
                    Image(systemName: model.showContact ? "person.crop.square.fill" : "person.crop.square")
                }
                .buttonStyle(IconButtonStyle()).help(model.showContact ? "Skrýt kontakt" : "Ukázat kontakt")
            }
        }
    }

    private func icon(_ name: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name) }.buttonStyle(IconButtonStyle()).help(help)
    }
}

/// Right-click menu on a conversation in the list.
struct ThreadMenu: View {
    @Environment(AppModel.self) private var model
    let row: ThreadRow

    var body: some View {
        Button("Odpovědět", systemImage: "arrowshape.turn.up.left") { model.reply(row.id) }
        Button("Odpovědět všem", systemImage: "arrowshape.turn.up.left.2") { model.reply(row.id, all: true) }
        Button("Přeposlat", systemImage: "arrowshape.turn.up.right") { model.forward(row.id) }
        Divider()
        if row.unreadCount > 0 {
            Button("Označit jako přečtené", systemImage: "envelope.open") { model.setRead(row.id, true) }
        } else {
            Button("Označit jako nepřečtené", systemImage: "envelope.badge") { model.setRead(row.id, false) }
        }
        Button("Archivovat", systemImage: "archivebox") { model.archive(row.id) }
        if row.trashed {
            Button("Vrátit z koše", systemImage: "arrow.uturn.backward") { model.restoreFromTrash(row.id) }
        } else {
            Button("Smazat…", systemImage: "trash") { model.askTrash(row.id) }
        }
        Divider()
        Menu("Přesunout do", systemImage: "arrow.right.circle") {
            ForEach(ThreadState.allCases, id: \.self) { s in
                Button(s.title, systemImage: s.symbol) { model.move(row.id, to: s) }.disabled(row.state == s)
            }
        }
        Menu("Složka", systemImage: "folder") {
            ForEach(MailCategory.allCases, id: \.self) { c in
                Button(c.title, systemImage: c.symbol) { model.file(row.id, as: c, wholeSender: false) }.disabled(row.category == c)
            }
            Divider()
            Button("Všechna pošta od odesílatele do Newsletterů", systemImage: MailCategory.newsletter.symbol) { model.file(row.id, as: .newsletter, wholeSender: true) }
            Button("Všechna pošta od odesílatele do Spamu", systemImage: MailCategory.spam.symbol) { model.file(row.id, as: .spam, wholeSender: true) }
        }
        Divider()
        Button("Claude to zařadil špatně…", systemImage: "exclamationmark.bubble") { model.feedbackFor = row.id }
    }
}

/// The SF Symbol each state and folder has in the sidebar, used again in menus.
extension ThreadState {
    var symbol: String {
        switch self {
        case .me: "arrowshape.turn.up.left"
        case .them: "clock"
        case .fyi: "eye"
        case .done: "checkmark"
        }
    }
}

extension MailCategory {
    var symbol: String {
        switch self {
        case .important: "star"
        case .normal: "tray"
        case .newsletter: "newspaper"
        case .notification: "bell"
        case .spam: "xmark.bin"
        }
    }
}

/// The owner tells Claude where a conversation belongs and, in their own words, why.
struct FeedbackSheet: View {
    @Environment(AppModel.self) private var model
    let threadId: Int64
    @State private var state: ThreadState = .me
    @State private var category: MailCategory = .normal
    @State private var note = ""
    @State private var wholeSender = false

    var body: some View {
        let row = try? model.store.thread(threadId)
        let ai = try? model.store.triage(forThread: threadId)
        let sender = (try? model.store.lastSender(threadId)).map { $0.name.isEmpty ? $0.address : $0.name } ?? row?.participants ?? ""
        VStack(alignment: .leading, spacing: 0) {
            Text("Kam to patří?").font(.system(size: 15, weight: .semibold))
            Text(row?.title ?? "").foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            if let ai {
                Text("Claude zařadil: \(ai.state.title)\(ai.category.flatMap(MailCategory.init(rawValue:)).map { ", \($0.title)" } ?? "").")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.sec).padding(.top, 8)
            }
            Text("Stav").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.sec).padding(.top, 16).padding(.bottom, 5)
            Choice(options: ThreadState.allCases.map { ($0, $0.title) }, selection: state) { state = $0 }
            Text("Složka").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.sec).padding(.top, 12).padding(.bottom, 5)
            Choice(options: MailCategory.allCases.map { ($0, $0.title) }, selection: category) { category = $0 }
            Text("Co si má Claude příště pamatovat").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.sec).padding(.top, 12).padding(.bottom, 5)
            TextField("Například: faktury od dodavatelů jsou vždy důležité", text: $note, axis: .vertical).textFieldStyle(.plain).lineLimit(2...4)
                .padding(8).background(Color.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            Toggle("Stejně řadit všechnu poštu od \(sender)", isOn: $wholeSender).toggleStyle(.checkbox).padding(.top, 10)
            HStack(spacing: 8) {
                Button("Uložit") { model.correct(threadId, state: state, category: category, note: note.trimmingCharacters(in: .whitespacesAndNewlines), wholeSender: wholeSender) }
                    .buttonStyle(PillButtonStyle()).keyboardShortcut(.defaultAction)
                Button("Zrušit") { model.feedbackFor = nil }.buttonStyle(PillButtonStyle(prominent: false)).keyboardShortcut(.cancelAction)
                Spacer()
                Text("Claude bere v úvahu posledních 40 oprav.").font(.system(size: 11.5)).foregroundStyle(Theme.ter)
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 560)
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .background(Color.white)
        .onAppear {
            state = row?.state ?? ai?.state ?? .me
            category = row?.category ?? .normal
        }
    }
}
