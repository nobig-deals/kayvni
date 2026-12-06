import NodCore
import SwiftUI

/// Writing a message: from, to (with people from received mail), copy, subject, text with the signature.
struct ComposeView: View {
    @Environment(AppModel.self) private var model
    @State var draft: Draft
    @FocusState private var focus: Field?
    private enum Field { case to, cc, subject, body }
    /// What the app is asking before sending, and what the owner already said to send anyway.
    @State private var question: SendCheck?
    @State private var passed: [SendCheck] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(draft.replyToThreadId == nil ? "Nová zpráva" : "Odpověď").font(.system(size: 15, weight: .semibold))
                Spacer()
                Choice(options: model.accounts.map { ($0.id ?? 0, String($0.name.split(separator: " ")[0])) }, selection: draft.accountId) { switchAccount(to: $0) }
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10)

            line("Komu") { TextField("", text: $draft.recipients).focused($focus, equals: .to).onSubmit { pick(suggestions.first) } }
            if focus == .to, !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions, id: \.self) { c in
                        Button { pick(c) } label: {
                            HStack { Text(c.name); Text(c.email).foregroundStyle(Theme.sec).font(.system(size: 12)); Spacer() }
                                .padding(.horizontal, 18).padding(.leading, 62).padding(.vertical, 4).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 4)
            }
            line("Kopie") { TextField("", text: $draft.cc).focused($focus, equals: .cc) }
            line("Předmět") { TextField("", text: $draft.subject).focused($focus, equals: .subject) }
            TextEditor(text: $draft.body)
                .font(.system(size: 14)).lineSpacing(3).scrollContentBackground(.hidden)
                .focused($focus, equals: .body)
                .padding(.horizontal, 13).padding(.vertical, 10)
                .frame(minHeight: 260)

            Theme.sep.frame(height: 1)
            HStack(spacing: 8) {
                Button { send() } label: {
                    HStack(spacing: 6) { Text("Odeslat"); Text("⌘⏎").font(.system(size: 10, weight: .semibold)).opacity(0.75) }
                }
                .buttonStyle(PillButtonStyle()).keyboardShortcut(.return, modifiers: .command)
                .disabled(draft.recipients.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Uložit koncept") { model.closeComposer(draft) }.buttonStyle(PillButtonStyle(prominent: false)).keyboardShortcut(.cancelAction)
                Menu {
                    ForEach(RemindAfter.allCases, id: \.self) { after in Button(after.title) { draft.remindDays = after.rawValue } }
                    if draft.remindDays != nil { Divider(); Button("Nepřipomínat") { draft.remindDays = nil } }
                } label: {
                    Label(RemindAfter(rawValue: draft.remindDays ?? 0).map { "Připomenout: \($0.title.lowercased())" } ?? "Připomenout, když neodpoví",
                          systemImage: draft.remindDays == nil ? "bell" : "bell.fill")
                }
                .menuStyle(.button).buttonStyle(PillButtonStyle(prominent: false)).fixedSize()
                .help("Když do té doby nikdo neodpoví, konverzace se vrátí nahoru do Čeká na tebe")
                Spacer()
                if model.accounts.first(where: { $0.id == draft.accountId })?.kind != "gmail" {
                    Text("Ukázkový účet nic neodesílá.").font(.system(size: 12)).foregroundStyle(Theme.ter)
                }
                Button { model.closeComposer(draft, discard: true) } label: { Image(systemName: "trash") }.buttonStyle(IconButtonStyle()).help("Zahodit")
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .frame(width: 640)
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .background(Color.white)
        .onAppear { focus = draft.recipients.isEmpty ? .to : draft.subject.isEmpty ? .subject : .body }
        .alert(question?.title ?? "", isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), presenting: question) { asked in
            switch asked {
            case .noSubject:
                Button("Odeslat bez předmětu") { passed.append(asked); send() }
                Button("Doplnit předmět", role: .cancel) { focus = .subject }
            case .attachment:
                Button("Odeslat i tak") { passed.append(asked); send() }
                Button("Zpět k psaní", role: .cancel) { focus = .body }
            }
        } message: { Text($0.detail) }
    }

    /// Sends, unless the message has something worth a question first; each question is asked once.
    private func send() {
        let signature = (try? model.store.signature(accountId: draft.accountId)) ?? ""
        if let next = SendCheck.problems(subject: draft.subject, body: draft.body, signature: signature).first(where: { !passed.contains($0) }) {
            question = next
        } else {
            model.closeComposer(draft, send: true)
        }
    }

    private func line(_ label: String, @ViewBuilder field: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label).foregroundStyle(Theme.sec).frame(width: 52, alignment: .leading)
                field().textFieldStyle(.plain)
            }
            .padding(.horizontal, 18).frame(height: 34)
            Theme.sep.frame(height: 1)
        }
    }

    /// The name being typed after the last comma.
    private var typing: String { String(draft.recipients.split(separator: ",", omittingEmptySubsequences: false).last ?? "").trimmingCharacters(in: .whitespaces) }

    private var suggestions: [Contact] {
        guard typing.count >= 2, !typing.contains("@") else { return [] }
        return ((try? model.store.contacts(matching: typing, limit: 4)) ?? []).filter { !draft.recipients.contains($0.email) }
    }

    private func pick(_ contact: Contact?) {
        guard let contact else { focus = .subject; return }
        var parts = draft.recipients.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if !parts.isEmpty { parts.removeLast() }
        parts.append("\(contact.name) <\(contact.email)>")
        draft.recipients = parts.joined(separator: ", ") + ", "
    }

    /// Changing the sending account swaps its signature, as long as the old one is still at the end untouched.
    private func switchAccount(to id: Int64) {
        let old = (try? model.store.signature(accountId: draft.accountId)) ?? ""
        let new = (try? model.store.signature(accountId: id)) ?? ""
        draft.accountId = id
        if !old.isEmpty, draft.body.hasSuffix(old) { draft.body = String(draft.body.dropLast(old.count)) + new }
        else if old.isEmpty, !new.isEmpty, draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft.body = "\n\n\(new)" }
    }
}

private extension SendCheck {
    var title: String {
        switch self {
        case .noSubject: "Zpráva nemá předmět"
        case .attachment: "Píšeš o příloze, ale zpráva žádnou nemá"
        }
    }

    var detail: String {
        switch self {
        case .noSubject: "Bez předmětu se zpráva v cizí poště snadno ztratí."
        case .attachment(let word): "V textu je „\(word)“. Kayvni zatím posílá jen text, soubor pošli jinou cestou nebo to v textu uprav."
        }
    }
}
