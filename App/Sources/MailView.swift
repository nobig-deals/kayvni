import NodCore
import SwiftUI

/// The queue on the left, the selected conversation with Claude's proposal on the right.
struct MailView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var listFocused: Bool

    /// The list as a table: the conversation is closed and the box is not the drafts, which have no pane to close.
    private var table: Bool { model.detailClosed && !(model.box == .drafts && !model.isSearching) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if model.box == .drafts, !model.isSearching { draftList }
                else if model.rows.isEmpty { emptyList } else { list }
            }
            // With the conversation closed the list is a table over the whole width.
            .frame(width: table ? nil : 350).frame(maxWidth: table ? .infinity : nil)
            .overlay(alignment: .bottomLeading) { ToastStack().frame(maxWidth: 420) }
            if table {
                EmptyView()
            } else if model.box == .drafts, !model.isSearching {
                Theme.sep.frame(width: 1)
                Text(model.drafts.isEmpty ? "Žádné rozepsané zprávy." : "Koncept otevřeš kliknutím.")
                    .font(.system(size: 15)).foregroundStyle(Theme.ter).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.picked.count > 1 {
                Theme.sep.frame(width: 1)
                PickedPane()
            } else {
                Theme.sep.frame(width: 1)
                DetailPane()
                    .task(id: model.selection) { await model.loadContact() }
            }
        }
    }

    private var draftList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(model.drafts) { draft in
                    Button { model.composing = draft } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(draft.recipients.isEmpty ? "Bez příjemce" : draft.recipients).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(shortTime(draft.updatedAt))
                            }
                            .font(.system(size: 12.5)).foregroundStyle(Theme.sec)
                            Text(draft.subject.isEmpty ? "Bez předmětu" : draft.subject).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                            Text(draft.state == "queued" ? "Čeká na odeslání" : draft.body.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces))
                                .font(.system(size: 12.5)).lineLimit(1).foregroundStyle(draft.state == "queued" ? Theme.warnText : Theme.sec)
                        }
                        .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
        .frame(maxHeight: .infinity)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.box.isMixed || model.isSearching {
                        ForEach(groups, id: \.title) { group in
                            Text(group.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.sec)
                                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
                            ForEach(group.rows) { rowView($0) }
                        }
                    } else {
                        ForEach(model.rows) { rowView($0) }
                    }
                }
                .padding(6)
            }
            .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .onKeyPress(.escape) { guard !model.picked.isEmpty else { return .ignored }; model.picked = []; return .handled }
        .onKeyPress(.return) { guard table, let id = model.selection else { return .ignored }; model.open(id); return .handled }
        .onKeyPress(.downArrow) { model.move(1); return .handled }
        .onKeyPress(.upArrow) { model.move(-1); return .handled }
        .onAppear { listFocused = true }
    }

    /// The conversations top to bottom as the list shows them, for picking a range with ⇧.
    private var shownOrder: [Int64] {
        model.box.isMixed || model.isSearching ? groups.flatMap { $0.rows.map(\.id) } : model.rows.map(\.id)
    }

    private var groups: [(title: String, rows: [ThreadRow])] {
        let order: [ThreadState?] = [.me, .them, .fyi, .done, nil]
        return order.compactMap { state in
            let rows = model.rows.filter { $0.state == state }
            return rows.isEmpty ? nil : (state?.title ?? "Starší pošta", rows)
        }
    }

    private func rowView(_ row: ThreadRow) -> some View {
        let account = model.accountId == nil && model.accounts.count > 1 ? model.accounts.first { $0.id == row.accountId } : nil
        return Group {
            if table { ThreadTableRow(row: row, selected: model.isPicked(row.id), account: account) }
            else { ThreadRowView(row: row, selected: model.isPicked(row.id), account: account) }
        }
            .id(row.id)
            .onTapGesture { model.click(row.id, order: shownOrder); listFocused = true }
            .contextMenu { ThreadMenu(row: row) }
            .onAppear { if row.id == model.rows.last?.id { model.loadMore() } }
    }

    @ViewBuilder private var emptyList: some View {
        VStack(spacing: 12) {
            if model.accounts.isEmpty {
                Text("Zatím tu není žádný účet").font(.system(size: 15, weight: .semibold))
                Text("Napojení na poštu teprve přijde. Aplikaci si můžeš projít s ukázkovými daty.")
                    .foregroundStyle(Theme.sec).multilineTextAlignment(.center)
                Button("Načíst ukázková data") { model.loadDemo() }.buttonStyle(PillButtonStyle(small: true))
            } else {
                Text(model.isSearching ? "Nic nenalezeno" : emptyText).font(.system(size: 15)).foregroundStyle(Theme.ter).multilineTextAlignment(.center)
                if model.box == .queue, model.isDemo {
                    Button("Poslat si ukázkovou poštu") { model.simulateIncoming() }.buttonStyle(PillButtonStyle(prominent: false, small: true))
                }
            }
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyText: String {
        switch model.box {
        case .queue: "Všechno je roztříděné. Nová pošta se tu objeví, než ji Claude přečte."
        case .state(.me): "Nic na tebe nečeká."
        case .state(.them): "Na nikoho nečekáš."
        case .state(.fyi): "Nic nového na vědomí."
        case .state(.done): "Zatím jsi nic nevyřídil."
        default: "Tady nic není."
        }
    }
}

/// The last few notices, newest at the bottom, over the foot of the list in the mail and of Dnes.
struct ToastStack: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            ForEach(model.toasts.suffix(3), id: \.id) { toast in
                UndoBar(undo: toast).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 8)
        .animation(.snappy(duration: 0.22), value: model.toasts.map(\.id))
    }
}

/// One dark notice: what just happened and to what, with "Vrátit" when it can be taken back.
/// It closes by itself (`AppModel.show`), and stays while the pointer is over it.
struct UndoBar: View {
    @Environment(AppModel.self) private var model
    let undo: Undo

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(undo.message).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if let detail = undo.detail {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.62)).lineLimit(1).truncationMode(.tail)
                }
            }
            Spacer(minLength: 4)
            if let follow = undo.follow {
                Button(follow.title) { model.closeToast(undo.id); follow.action() }.buttonStyle(.plain)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(hex: 0x7DB9FF))
            }
            if undo.revert != nil {
                Button("Vrátit") { model.revertToast(undo.id) }.buttonStyle(.plain)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(hex: 0x7DB9FF))
            }
            Button { model.closeToast(undo.id) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.55)).help("Zavřít")
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 9)
        .background(Color(hex: 0x2C2C2E), in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
        .onHover { inside in
            if inside { model.hoveredToast = undo.id } else if model.hoveredToast == undo.id { model.hoveredToast = nil }
        }
    }
}

/// A conversation as one line of the table shown while the conversation pane is closed: who, what it is about,
/// what Claude proposes, and when. Hovering offers archive and delete in place of the date.
struct ThreadTableRow: View {
    @Environment(AppModel.self) private var model
    let row: ThreadRow
    let selected: Bool
    var account: Account?
    @State private var hover = false

    var body: some View {
        let unread = row.unreadCount > 0
        HStack(spacing: 10) {
            Circle().fill(unread ? Theme.accent : .clear).frame(width: 7, height: 7)
            Text(row.participants).font(.system(size: 13, weight: unread ? .semibold : .regular)).lineLimit(1)
                .frame(width: 210, alignment: .leading)
            HStack(spacing: 8) {
                Text(row.title).font(.system(size: 13, weight: unread ? .semibold : .regular)).lineLimit(1).layoutPriority(1)
                if row.isInQueue {
                    QueueStatus(row: row, selected: false)
                } else if let proposal, row.state != .done {
                    Text(proposal.short ?? proposal.summary).font(.system(size: 12.5)).lineLimit(1).foregroundStyle(Theme.accent)
                } else {
                    Text(row.state == .done ? "Vyřízeno" : row.chip ?? row.snippet).font(.system(size: 12.5)).lineLimit(1).foregroundStyle(Theme.sec)
                }
            }
            Spacer(minLength: 8)
            if hover {
                HStack(spacing: 2) {
                    quick("archivebox", model.titled(.archive)) { model.archive(row.id) }
                    if row.trashed { quick("arrow.uturn.backward", "Vrátit z koše") { model.restoreFromTrash(row.id) } }
                    else { quick("trash", model.titled(.trash)) { model.askTrash([row.id]) } }
                    quick(unread ? "envelope.open" : "envelope.badge", unread ? "Označit jako přečtené" : "Označit jako nepřečtené") { model.setRead(row.id, unread) }
                }
            } else {
                if let account {
                    HStack(spacing: 4) {
                        Circle().fill(Color(css: account.color)).frame(width: 7, height: 7)
                        Text(account.name).font(.system(size: 11.5)).foregroundStyle(Theme.sec).lineLimit(1)
                    }
                    .frame(width: 110, alignment: .leading)
                }
                Text(shortTime(row.lastDate)).font(.system(size: 12.5, weight: unread ? .semibold : .regular))
                    .foregroundStyle(unread ? Theme.text : Theme.sec).frame(width: 62, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12).frame(height: 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.accent.opacity(0.13) : hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .bottom) { Theme.sep.frame(height: 0.5).padding(.horizontal, 12) }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private func quick(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Color(hex: 0x3A3A3C)).frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    private var proposal: Proposal? {
        row.proposal.flatMap { try? JSONDecoder().decode(Proposal.self, from: Data($0.utf8)) }
    }
}

struct ThreadRowView: View {
    let row: ThreadRow
    let selected: Bool
    /// Set when the list mixes accounts, so the row says which one it belongs to.
    var account: Account?
    @State private var hover = false

    var body: some View {
        let soft = selected ? Color.white.opacity(0.85) : Theme.sec
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if row.unreadCount > 0 {
                    Circle().fill(selected ? Color.white : Theme.accent).frame(width: 7, height: 7).offset(y: -1)
                }
                Text(row.participants).lineLimit(1)
                Spacer(minLength: 8)
                Text(shortTime(row.lastDate))
            }
            .font(.system(size: 12.5)).foregroundStyle(soft)
            // Bold only while unread, the way mail lists mark what is new; two lines keep the row short.
            Text(row.title).font(.system(size: 13, weight: row.unreadCount > 0 ? .semibold : .regular)).lineSpacing(1)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if row.isInQueue {
                    QueueStatus(row: row, selected: selected)
                } else if let note = row.appNote {
                    // Snoozed, or back on its own: that is why the row is where it is.
                    Text(note).font(.system(size: 12.5)).lineLimit(1).foregroundStyle(selected ? Color.white.opacity(0.85) : Theme.warnText)
} else if let proposal, row.state != .done {
                    Text(proposal.short ?? proposal.summary).font(.system(size: 12.5)).lineLimit(1)
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : Theme.accent)
                } else {
                    Text(row.state == .done ? "Vyřízeno" : row.chip ?? row.snippet).font(.system(size: 12.5)).lineLimit(1).foregroundStyle(soft)
                }
                Spacer(minLength: 4)
                if let account {
                    HStack(spacing: 4) {
                        Circle().fill(selected ? Color.white : Color(css: account.color)).frame(width: 7, height: 7)
                        Text(account.name).font(.system(size: 11.5)).foregroundStyle(soft).lineLimit(1)
                    }
                    .fixedSize()
                }
            }
        }
        .foregroundStyle(selected ? Color.white : Theme.text)
        .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.accent : hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var proposal: Proposal? {
        row.proposal.flatMap { try? JSONDecoder().decode(Proposal.self, from: Data($0.utf8)) }
    }
}

/// Several conversations picked with ⌘ or ⇧: what can be done with all of them at once.
struct PickedPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ids = model.selectedIds
        let unread = model.rows.contains { ids.contains($0.id) && $0.unreadCount > 0 }
        VStack(spacing: 14) {
            Text("Vybráno: \(plural(ids.count, "konverzace", "konverzace", "konverzací"))").font(.system(size: 17, weight: .semibold))
            HStack(spacing: 8) {
                Button(model.titled(.archive)) { model.archive(ids) }.buttonStyle(PillButtonStyle())
                Button(model.titled(.trash, "Smazat…")) { model.askTrash(ids) }.buttonStyle(PillButtonStyle(prominent: false))
                Button(unread ? "Označit jako přečtené" : "Označit jako nepřečtené") { model.setRead(ids, unread) }
                    .buttonStyle(PillButtonStyle(prominent: false))
            }
            Button("Zrušit výběr") { model.picked = [] }.buttonStyle(.link).font(.system(size: 12.5))
            Text("Další možnosti jsou v nabídce pravého tlačítka. ⌘ přidá nebo ubere jednu zprávu, ⇧ vybere rozsah.")
                .font(.system(size: 12)).foregroundStyle(Theme.ter).multilineTextAlignment(.center).padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DetailPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let detail = model.detail {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if detail.row.trashed {
                        HStack(spacing: 10) {
                            Text("Konverzace je v koši.").foregroundStyle(Theme.sec)
                            Button("Vrátit z koše") { model.restoreFromTrash(detail.row.id) }.buttonStyle(PillButtonStyle(prominent: false, small: true))
                        }
                        .padding(.bottom, 14)
                    }
                    HStack(spacing: 6) {
                        StateChip(state: detail.row.state, text: detail.row.state == .done ? "Vyřízeno" : detail.row.chip ?? "Neroztříděno")
                        if let note = detail.row.appNote { StateChip(state: .them, text: note) }
                        if let tone = detail.triage?.tone.flatMap(Tone.init(rawValue:)), tone != .neutral {
                            Text(tone.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(ContactPanel.color(tone).mix(with: .black, by: 0.25))
                                .padding(.horizontal, 9).padding(.vertical, 2).background(ContactPanel.color(tone).opacity(0.14), in: Capsule())
                                .help("Jak zní poslední zpráva")
                        }
                        if let c = detail.row.category, c != .normal {
                            Text(c.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.sec)
                                .padding(.horizontal, 9).padding(.vertical, 2).background(Color.black.opacity(0.06), in: Capsule())
                        }
                        Spacer()
                        Text(shortTime(detail.row.lastDate)).font(.system(size: 12)).foregroundStyle(Theme.sec)
                    }
                    if detail.row.isInQueue || detail.row.state == nil {
                        TriagePanel(row: detail.row).padding(.bottom, 14)
                    }
                    if detail.row.snoozedUntil != nil {
                        waitingLine("Konverzace je odložená a vrátí se sama.", "Vrátit teď") { model.unsnooze([detail.row.id]) }
                    }
                    if let due = detail.reminderDue {
                        waitingLine("Když nikdo neodpoví, vrátí se \(AppModel.dayAndTime(due)).", "Zrušit připomenutí") { model.cancelReminder(detail.row.id) }
                    }
                    Text(detail.row.title)
                        .font(.system(size: 22, weight: .semibold)).tracking(-0.25)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 10).padding(.bottom, 4)
                    Text("\(detail.row.participants), „\(detail.row.subject)“\(accountName(detail.row.accountId))")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.sec)
                    if let t = detail.triage, !detail.row.isInQueue {
                        // Who sorted it, and next to it the way to say the sorting is wrong.
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(sortedBy(t)).foregroundStyle(Theme.ter)
                            Button("Zařazeno špatně?") { model.feedbackFor = detail.row.id }.buttonStyle(.plain).foregroundStyle(Theme.accentText)
                                .help("Řekni Claudovi, kam konverzace patří")
                        }
                        .font(.system(size: 11.5)).padding(.top, 3)
                    }

                    if let points = detail.triage?.pointList, !points.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(points, id: \.self) { point in
                                HStack(alignment: .firstTextBaseline, spacing: 9) {
                                    Circle().fill(Theme.text).frame(width: 4.5, height: 4.5).offset(y: -3)
                                    Text(point).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 14).padding(.leading, 4)
                    }

                    if let card = detail.invite {
                        InvitePanel(threadId: detail.row.id, card: card).padding(.top, 18)
                    }
                    if let proposal = detail.triage?.proposalValue, detail.triage?.actedAt == nil, detail.row.state != .done {
                        ProposalPanel(threadId: detail.row.id, proposal: proposal).padding(.top, 18)
                    }
                    if !detail.addedEvents.isEmpty {
                        AddedEventsPanel(events: detail.addedEvents).padding(.top, 18)
                    }

                    HStack(alignment: .firstTextBaseline) {
                        Text(detail.messages.count == 1 ? "Původní zpráva" : "Původní zprávy (\(detail.messages.count))")
                            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.sec)
                        Spacer()
                        if let offer = detail.unsubscribe { UnsubscribeLink(threadId: detail.row.id, offer: offer).font(.system(size: 12.5)) }
                    }
                    .padding(.top, 28).padding(.bottom, 8)
                    VStack(alignment: .leading, spacing: 10) {
                        // The newest messages are drawn as their senders laid them out; see `MessageBody.rich`.
                        ForEach(Array(detail.messages.reversed().enumerated()), id: \.element.id) { index, message in
                            MessageCard(message: message, rich: index < 8)
                        }
                    }
                }
                .padding(.horizontal, 36).padding(.top, 24).padding(.bottom, 30)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text(model.rows.isEmpty && !model.accounts.isEmpty
                 ? "Hotovo. Claude dál hlídá poštu a ozve se, až tě bude něco potřebovat."
                 : model.accounts.isEmpty ? "" : "Vyber zprávu vlevo.")
                .font(.system(size: 15)).foregroundStyle(Theme.ter).multilineTextAlignment(.center)
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sortedBy(_ t: TriageRecord) -> String {
        let when = shortTime(t.createdAt)
        let at = when.contains(":") ? "dnes v \(when)" : when
        switch t.model {
        case "ukázka": return "Ukázkové třídění bez Clauda, \(at)"
        case let m where m.hasPrefix("claude-"):
            let name = m.dropFirst(7).split(separator: "-").enumerated().map { $0.offset == 0 ? $0.element.capitalized : String($0.element) }
            return "Roztřídil Claude \(name.first ?? "") \(name.dropFirst().joined(separator: ".")), \(at)"
        default: return "Roztříděno \(at)"
        }
    }

    private func accountName(_ id: Int64) -> String {
        model.accounts.first { $0.id == id }.map { ", účet \($0.name)" } ?? ""
    }
}

extension DetailPane {
    /// One line under the chips about something the conversation is waiting for, with the way to call it off.
    func waitingLine(_ text: String, _ button: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(text).foregroundStyle(Theme.sec)
            Button(button, action: action).buttonStyle(PillButtonStyle(prominent: false, small: true))
        }
        .font(.system(size: 12.5)).padding(.top, 10)
    }
}

struct StateChip: View {
    let state: ThreadState?
    let text: String

    var body: some View {
        let (fg, bg): (Color, Color) = switch state {
        case .me: (Theme.accentText, Theme.accent.opacity(0.11))
        case .them: (Theme.warnText, Theme.warn.opacity(0.13))
        case .done: (Theme.okText, Theme.ok.opacity(0.14))
        default: (Theme.sec, Color.black.opacity(0.07))
        }
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(fg)
            .padding(.horizontal, 9).padding(.vertical, 2)
            .background(bg, in: Capsule())
    }
}

/// "Claude navrhuje": the step, the editable draft, the reason, and the buttons.
struct ProposalPanel: View {
    @Environment(AppModel.self) private var model
    let threadId: Int64
    let proposal: Proposal
    /// Calendar proposals: which of the events stay ticked.
    @State private var skipped: Set<Int> = []

    private var events: [ProposedEvent] { proposal.kind == .calendar ? proposal.events ?? [] : [] }
    private var chosen: [ProposedEvent] { events.enumerated().filter { !skipped.contains($0.offset) }.map(\.element) }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            Text("Claude navrhuje").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accentText)
            if !proposal.summary.isEmpty {
                Text(proposal.summary).font(.system(size: 15, weight: .semibold)).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            }
            if proposal.draft != nil {
                TextEditor(text: $model.draft)
                    .font(.system(size: 14)).lineSpacing(3)
                    .scrollContentBackground(.hidden).scrollDisabled(true)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
                    .padding(.top, 12)
            }
            if !events.isEmpty {
                VStack(spacing: 8) {
                    ForEach(Array(events.enumerated()), id: \.offset) { i, event in
                        EventCard(event: event, accountId: model.detail?.row.accountId,
                                  included: events.count > 1 ? Binding(get: { !skipped.contains(i) }, set: { on in
                                      if on { skipped.remove(i) } else { skipped.insert(i) }
                                  }) : nil)
                    }
                }
                .padding(.top, 12)
            }
            if let why = proposal.why {
                Text("Proč: \(why)").font(.system(size: 12.5)).foregroundStyle(Theme.sec).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 11)
            }
            HStack(spacing: 8) {
                Button { model.confirm(threadId, events: events.isEmpty ? nil : chosen) } label: {
                    HStack(spacing: 7) { Text(buttonTitle); Image(systemName: "return").font(.system(size: 10, weight: .semibold)).opacity(0.75) }
                }
                .buttonStyle(PillButtonStyle()).keyboardShortcut(.defaultAction)
                .disabled(!events.isEmpty && chosen.isEmpty)
                // Often it is settled already: archive it, nothing sent, nothing left to find later.
                if proposal.kind != .archive {
                    Button("Archivovat") { model.archive(threadId) }.buttonStyle(PillButtonStyle(prominent: false))
                        .help(model.titled(.archive, "Archivovat bez odpovědi"))
                }
                Button("Vyřídím sám") { model.dismiss(threadId) }.buttonStyle(PillButtonStyle(prominent: false))
                // A notification address is never answered by mail: one click stops the replies to it for good.
                if proposal.kind == .reply || proposal.kind == .remind {
                    Spacer(minLength: 8)
                    Menu("Nenavrhovat odpovědi") {
                        NoReplyChoices(threadId: threadId, address: model.detail?.messages.last { !$0.isSent }?.fromAddr)
                    }
                    .menuStyle(.borderlessButton).fixedSize().foregroundStyle(Theme.sec)
                    .help("Claude přestane navrhovat odpovědi na poštu od tohoto odesílatele, třeba na notifikace")
                }
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.065), in: RoundedRectangle(cornerRadius: 14))
        .onChange(of: threadId) { skipped = [] }
    }

    /// Says exactly what the click does: how many events go into the calendar.
    private var buttonTitle: String {
        guard !events.isEmpty else { return proposal.label }
        switch chosen.count {
        case 0: return "Nic nevybráno"
        case 1: return "Přidat 1 událost do kalendáře"
        case let n: return "Přidat \(plural(n, "událost", "události", "událostí")) do kalendáře"
        }
    }
}

/// One event to be added (or already added): a date tile like the Calendar icon, the time, the place,
/// whether the slot is free, and a tick box when the proposal has more than one.
struct EventCard: View {
    @Environment(AppModel.self) private var model
    let event: ProposedEvent
    let accountId: Int64?
    var included: Binding<Bool>?

    var body: some View {
        let span = event.interval()
        let on = included?.wrappedValue ?? true
        HStack(alignment: .top, spacing: 12) {
            DateTile(timestamp: span?.start)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                if let span {
                    Text(Self.when(span)).font(.system(size: 12.5)).foregroundStyle(Theme.sec)
                } else {
                    Text("Datum se nepodařilo přečíst: \(event.date) \(event.start)").font(.system(size: 12.5)).foregroundStyle(Theme.warnText)
                }
                if !event.location.isEmpty {
                    Label(event.location, systemImage: "mappin").font(.system(size: 12.5)).foregroundStyle(Theme.sec)
                }
                if !event.note.isEmpty {
                    Text(event.note).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    if let account = model.accounts.first(where: { $0.id == accountId }) {
                        tag(account.name, dot: Color(css: account.color), fg: Theme.sec, bg: Color.black.opacity(0.05))
                    }
                    if let span { availability(span) }
                    if event.guessed { tag("Čas odhadl Claude", dot: nil, fg: Theme.warnText, bg: Theme.warn.opacity(0.12)) }
                }
                .padding(.top, 3)
            }
            Spacer(minLength: 0)
            if let included {
                Toggle("", isOn: included).toggleStyle(.checkbox).labelsHidden().help(on ? "Nepřidávat" : "Přidat")
            }
        }
        .padding(12)
        .background(.white, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.09), lineWidth: 0.5))
        .opacity(on ? 1 : 0.5)
        .contentShape(Rectangle())
        .onTapGesture { included?.wrappedValue.toggle() }
    }

    @ViewBuilder private func availability(_ span: (start: Int64, end: Int64)) -> some View {
        let clash = (try? model.store.events(from: span.start, to: span.end)) ?? []
        if let first = clash.first {
            tag("Překrývá se: \(first.title)", dot: nil, fg: Theme.warnText, bg: Theme.warn.opacity(0.12))
        } else {
            tag("Volno", dot: nil, fg: Theme.okText, bg: Theme.ok.opacity(0.12))
        }
    }

    private func tag(_ text: String, dot: Color?, fg: Color, bg: Color) -> some View {
        HStack(spacing: 5) {
            if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(fg)
        .padding(.horizontal, 7).padding(.vertical, 2.5)
        .background(bg, in: Capsule())
    }

    static func when(_ span: (start: Int64, end: Int64)) -> String {
        let start = Date(timeIntervalSince1970: TimeInterval(span.start)), end = Date(timeIntervalSince1970: TimeInterval(span.end))
        let day = start.formatted(Date.FormatStyle(locale: Theme.cs).weekday(.wide).day().month(.defaultDigits))
        let time = Date.FormatStyle(date: .omitted, time: .shortened, locale: Theme.cs)
        return "\(day), \(start.formatted(time))–\(end.formatted(time))"
    }
}

/// The small calendar-page tile: month on top in red, day number below.
struct DateTile: View {
    let timestamp: Int64?

    var body: some View {
        let date = timestamp.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        VStack(spacing: 0) {
            Text(date.map { $0.formatted(Date.FormatStyle(locale: Theme.cs).month(.abbreviated)).uppercased(with: Theme.cs) } ?? "")
                .font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 15)
                .background(Color(hex: 0xE5484D))
            Text(date.map { $0.formatted(Date.FormatStyle(locale: Theme.cs).day()) .replacingOccurrences(of: ".", with: "") } ?? "?")
                .font(.system(size: 19, weight: .semibold)).monospacedDigit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 44, height: 46)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
    }
}

/// After the user confirmed: what is now in the calendar, with a way to see it there.
struct AddedEventsPanel: View {
    @Environment(AppModel.self) private var model
    let events: [CalendarEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(events.count == 1 ? "Přidáno do kalendáře" : "Přidány \(events.count) události do kalendáře", systemImage: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.okText)
            VStack(spacing: 6) {
                ForEach(events) { e in
                    Button { model.openEvent(e) } label: {
                        HStack(spacing: 12) {
                            DateTile(timestamp: e.start)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.title).font(.system(size: 14, weight: .semibold))
                                Text(EventCard.when((e.start, e.end))).font(.system(size: 12.5)).foregroundStyle(Theme.sec)
                            }
                            Spacer()
                            Text("Ukázat v kalendáři").font(.system(size: 12.5)).foregroundStyle(Theme.accentText)
                        }
                        .padding(10)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.09), lineWidth: 0.5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.ok.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// One line in a list row: where the conversation is in Claude's queue.
struct QueueStatus: View {
    let row: ThreadRow
    let selected: Bool

    var body: some View {
        let soft = selected ? Color.white.opacity(0.85) : Theme.sec
        HStack(spacing: 5) {
            switch row.jobStatus {
            case "running":
                ProgressView().controlSize(.mini).tint(selected ? .white : Theme.accent)
                Text(row.state == nil ? "Claude čte…" : "Claude čte novou zprávu…").foregroundStyle(selected ? .white : Theme.accent)
            case "failed":
                Image(systemName: "exclamationmark.circle").foregroundStyle(selected ? .white : Theme.warn)
                Text("Třídění se nepovedlo").foregroundStyle(selected ? .white : Theme.warnText)
            default:
                Image(systemName: "clock").foregroundStyle(soft)
                Text(row.jobError == nil ? "Čeká na Clauda" : "Čeká na nový pokus").foregroundStyle(soft)
            }
        }
        .font(.system(size: 12.5)).lineLimit(1)
    }
}

/// Above a conversation Claude has not finished with: what is happening and what can be done about it.
struct TriagePanel: View {
    @Environment(AppModel.self) private var model
    let row: ThreadRow

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            switch row.jobStatus {
            case "running":
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude čte konverzaci").fontWeight(.semibold)
                    Text("Za chvíli tu bude shrnutí, stav, složka a návrh dalšího kroku.").foregroundStyle(Theme.sec)
                }
            case "failed":
                Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.warn).font(.system(size: 15))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Třídění se nepovedlo").fontWeight(.semibold)
                    if let e = row.jobError { Text(e).foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true) }
                    Button("Zkusit znovu") { model.retryTriage(row.id) }.buttonStyle(PillButtonStyle(small: true))
                }
            case "pending":
                Image(systemName: "clock").foregroundStyle(Theme.sec).font(.system(size: 15))
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.jobError == nil ? "Čeká na Clauda" : "Čeká na nový pokus").fontWeight(.semibold)
                    if Keychain.apiKey == nil && !model.isDemo {
                        Text("Chybí klíč Claude API.").foregroundStyle(Theme.sec)
                        SettingsLink { Text("Otevřít Nastavení") }.buttonStyle(PillButtonStyle(small: true))
                    } else {
                        Text("Ve frontě: \(plural(model.queue["pending"] ?? 0, "konverzace", "konverzace", "konverzací")).").foregroundStyle(Theme.sec)
                        if !model.isTriaging { Button("Roztřídit teď") { model.runTriage() }.buttonStyle(PillButtonStyle(small: true)) }
                    }
                }
            default:
                Image(systemName: "tray").foregroundStyle(Theme.sec).font(.system(size: 15))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Claude tuhle konverzaci netřídil").fontWeight(.semibold)
                    Text("Starší pošta se jen ukládá a prohledává, Claudovi se posílá jen nová.").foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true)
                    Button("Roztřídit") { model.retryTriage(row.id) }.buttonStyle(PillButtonStyle(small: true))
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// A one-point separator whose wider invisible edge drags the panel to its right, or to its left with `leftPanel`.
/// The contact panel beside the mail, from the top of the window to the bottom: the bar above the mail ends where
/// the conversation ends, so its buttons sit over the conversation they act on.
struct ContactSide: View {
    @Environment(AppModel.self) private var model
    /// Width of the main area, the mail and this panel together.
    let available: CGFloat
    /// Width of the contact panel; the user drags its left edge, the value is remembered.
    @AppStorage("contactWidth") private var contactWidth = 340.0

    var body: some View {
        let hidden = (model.box == .drafts && !model.isSearching) || model.picked.count > 1 || model.detailClosed
        if !hidden, model.showContact, let person = model.contact {
            // The conversation keeps at least 380 points; the panel gives way first.
            let width = min(contactWidth, max(240, available - 351 - 380))
            ResizeHandle(width: $contactWidth, shown: width, range: 280...520)
            ContactPanel(person: person).frame(width: width)
        }
    }
}

struct ResizeHandle: View {
    @Binding var width: Double
    let shown: Double
    let range: ClosedRange<Double>
    var leftPanel = false
    /// Off where the two sides already differ in colour and need no line.
    var line = true
    @State private var start: Double?

    var body: some View {
        (line ? Theme.sep : Color.clear).frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let from = start ?? shown
                            start = from
                            let moved = leftPanel ? drag.translation.width : -drag.translation.width
                            width = min(max(from + moved, range.lowerBound), range.upperBound)
                        }
                        .onEnded { _ in start = nil })
            }
            .zIndex(1)
    }
}

/// One message of the conversation, shown in full: who wrote it, to whom, when, and the text.
struct MessageCard: View {
    let message: MessageRow
    var rich = true

    private var name: String {
        message.isSent ? "Ty" : message.fromName.isEmpty ? message.fromAddr : message.fromName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Text(message.isSent ? "Ty" : ContactPanel.initials(name))
                    .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(message.isSent ? Color(hex: 0x8E8E93) : ContactPanel.avatarColor(message.fromAddr), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if !message.isSent, !message.fromName.isEmpty {
                            Text(message.fromAddr).font(.system(size: 12)).foregroundStyle(Theme.ter).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 10)
                        Text(when).font(.system(size: 12)).foregroundStyle(Theme.sec).fixedSize()
                    }
                    if !message.recipients.isEmpty {
                        Text("Komu: \(message.recipients)").font(.system(size: 12)).foregroundStyle(Theme.sec).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
            MessageBody(message: message, rich: rich).padding(.top, 12)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(0.09), lineWidth: 0.5))
    }

    private var when: String {
        Date(timeIntervalSince1970: TimeInterval(message.date))
            .formatted(Date.FormatStyle(locale: Theme.cs).weekday(.abbreviated).day().month(.defaultDigits).hour().minute())
    }
}
