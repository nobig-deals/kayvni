import NodCore
import SwiftUI

/// The whole window: account rail, sidebar, and the mail or calendar pane with its bar.
struct RootView: View {
    @Environment(AppModel.self) private var model

    @AppStorage("skipTrashConfirm") private var skipTrashConfirm = false
    /// The left column, rail included; the owner drags its right edge to see longer folder and account names.
    @AppStorage("sidebarWidth") private var sidebarWidth = 260.0
    @Environment(\.openSettings) private var openSettings

    private var trashTitle: String {
        guard let ids = model.confirmTrash, let id = ids.first else { return "Smazat konverzaci?" }
        if ids.count > 1 { return "Smazat \(plural(ids.count, "konverzaci", "konverzace", "konverzací"))?" }
        let row = model.detail?.row.id == id ? model.detail?.row : model.rows.first { $0.id == id }
        return row.map { "Smazat konverzaci „\($0.subject)“?" } ?? "Smazat konverzaci?"
    }

    var body: some View {
        let side = min(max(sidebarWidth, 220), 400)
        HStack(spacing: 0) {
            // The status and the spend run under both the rail and the sidebar, with the room of both.
            VStack(spacing: 0) {
                // The account switcher shows only with more than one account, and the owner can fold it away.
                HStack(spacing: 0) {
                    if model.showsRail { RailView().frame(width: 56).transition(.move(edge: .leading).combined(with: .opacity)) }
                    SidebarView().frame(width: side - (model.showsRail ? 56 : 0))
                }
                VStack(spacing: 0) {
                    SidebarSyncLine()
                    SpendFooter()
                }
                .padding(.horizontal, 12).padding(.bottom, 10)
            }
            .frame(width: side)
            ResizeHandle(width: $sidebarWidth, shown: side, range: 220...400, leftPanel: true, line: false)
            GeometryReader { geo in
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        TopBar(mainWidth: geo.size.width)
                        Theme.sep.frame(height: 1)
                        switch model.view {
                        case .today: TodayView()
                        case .mail: MailView()
                        case .calendar: CalendarView()
                        }
                    }
                    if model.view == .mail { ContactSide(available: geo.size.width) }
                }
            }
            .background(Color.white)
        }
        .background(Theme.side)
        .ignoresSafeArea()
        .sheet(isPresented: Binding(get: { model.showOnboarding }, set: { model.showOnboarding = $0 })) {
            OnboardingView().environment(model).interactiveDismissDisabled()
        }
        .sheet(isPresented: Binding(get: { model.composing != nil }, set: { if !$0 { model.composing = nil } })) {
            if let draft = model.composing { ComposeView(draft: draft).environment(model) }
        }
        .sheet(isPresented: Binding(get: { model.feedbackFor != nil }, set: { if !$0 { model.feedbackFor = nil } })) {
            if let id = model.feedbackFor { FeedbackSheet(threadId: id).environment(model) }
        }
        .confirmationDialog("Odhlásit z rozesílky?", isPresented: Binding(get: { model.unsubscribeAsking != nil }, set: { if !$0 { model.unsubscribeAsking = nil } }),
                            titleVisibility: .visible) {
            Button("Odhlásit") {
                if let id = model.unsubscribeAsking { model.unsubscribe(id) }
                model.unsubscribeAsking = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Zrušit", role: .cancel) { model.unsubscribeAsking = nil }
        } message: {
            Text(model.unsubscribeAsking.map(model.unsubscribeExplanation) ?? "")
        }
        .sheet(isPresented: Binding(get: { model.snoozeAsking != nil }, set: { if !$0 { model.snoozeAsking = nil } })) {
            if let ids = model.snoozeAsking { SnoozeSheet(ids: ids).environment(model) }
        }
        .confirmationDialog(trashTitle, isPresented: Binding(get: { model.confirmTrash != nil }, set: { if !$0 { model.confirmTrash = nil } }),
                            titleVisibility: .visible) {
            Button("Smazat", role: .destructive) {
                if let ids = model.confirmTrash { model.trash(ids) }
                model.confirmTrash = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Zrušit", role: .cancel) { model.confirmTrash = nil }
        } message: {
            Text("Konverzace se přesune do Koše, odkud ji můžeš vrátit.")
        }
        .dialogSuppressionToggle("Neptat se znovu", isSuppressed: $skipTrashConfirm)
        .task {
            Snapshot.scheduleSettingsIfAsked(openSettings)
            model.installShortcuts()
            if model.pendingOnboarding {
                model.pendingOnboarding = false
                try? await Task.sleep(for: .milliseconds(300))
                model.showOnboarding = true
            }
        }
        .frame(minWidth: 1020, minHeight: 640)
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        // The design is light. A dark variant is not drawn yet.
        .preferredColorScheme(.light)
    }
}

struct RailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            chip(id: nil, badge: 0, help: "Všechny účty") {
                Image(systemName: "square.stack.3d.up").font(.system(size: 14)).foregroundStyle(Theme.text)
                    .frame(width: 34, height: 34).background(Color.black.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
            ForEach(model.accounts) { account in
                chip(id: account.id, badge: model.badges[account.id ?? 0] ?? 0, help: account.name) { AccountAvatar(account: account) }
                    .contextMenu {
                        Button("Změnit fotku…", systemImage: "photo") { model.pickPhoto(for: account.id ?? 0) }
                        if model.photos[account.id ?? 0] != nil { Button("Odebrat fotku", systemImage: "trash") { model.removePhoto(for: account.id ?? 0) } }
                    }
            }
            Spacer()
            Button { withAnimation(.easeOut(duration: 0.2)) { model.railFolded = true } } label: {
                Image(systemName: "chevron.left.2").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.sec)
                    .frame(width: 34, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Schovat přepínač účtů. Vrátíš ho kliknutím na název účtu nahoře.")
        }
        .padding(.top, 50).padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    private func chip(id: Int64?, badge: Int, help: String, @ViewBuilder label: () -> some View) -> some View {
        Button { model.accountId = id } label: {
            label()
                .overlay {
                    if model.accountId == id {
                        RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.accent, lineWidth: 2).padding(-4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                            .background(Theme.text, in: Capsule())
                            .offset(x: 5, y: -5)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AccountHeader()
                .padding(.bottom, 12)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())

            // Dnes comes first in both sidebars: it draws from the mail and the calendar alike.
            Button { model.view = .today } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sun.max").font(.system(size: 13)).foregroundStyle(Theme.accent).frame(width: 16)
                    Text("Dnes")
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 8).frame(height: 30)
                .background(model.view == .today ? Theme.pick : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut("0", modifiers: .command).help("Dnes (⌘0)")
            .padding(.bottom, model.view == .calendar ? 10 : 0)

            if model.view != .calendar {
                QueueRow()
                row(.state(.me), ThreadState.me.symbol, model.counts[.me])
                row(.state(.them), ThreadState.them.symbol, model.counts[.them])
                row(.state(.fyi), ThreadState.fyi.symbol, model.counts[.fyi])
                row(.state(.done), ThreadState.done.symbol, nil)
                if model.snoozedCount > 0 || model.box == .snoozed { row(.snoozed, "moon.zzz", model.snoozedCount, tint: Theme.sec) }
                heading("Složky")
                row(.category(.important), MailCategory.important.symbol, model.unreadByCategory[.important])
                row(.category(.newsletter), MailCategory.newsletter.symbol, model.unreadByCategory[.newsletter])
                row(.category(.notification), MailCategory.notification.symbol, model.unreadByCategory[.notification])
                row(.drafts, "doc", model.drafts.count)
                row(.all, "envelope", nil)
                row(.category(.spam), MailCategory.spam.symbol, model.unreadByCategory[.spam], tint: Theme.sec)
                row(.trash, "trash", nil, tint: Theme.sec)
                if !model.topics.isEmpty {
                    heading("Témata")
                    ForEach(model.topics) { row(.topic($0.name), "number", $0.open, tint: Theme.ter) }
                }
            } else {
                CalendarSidebar()
            }
            Spacer()
        }
        .padding(.top, 50).padding(.horizontal, 8).padding(.bottom, 10)
    }

    /// The account on top of the sidebar. With more accounts it opens a list to switch, and folds or unfolds the switcher.
    private struct AccountHeader: View {
        @Environment(AppModel.self) private var model
        @State private var choosing = false

        var body: some View {
            // With one account there is nothing to switch: the header names it.
            let shown = model.account ?? (model.accounts.count == 1 ? model.accounts.first : nil)
            let label = HStack(spacing: 9) {
                if !model.showsRail, let shown { AccountAvatar(account: shown, size: 28) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(shown?.name ?? "Všechny účty").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(shown.map { $0.kind == "demo" ? "Ukázkový účet" : $0.email } ?? plural(model.accounts.count, "účet", "účty", "účtů"))
                        .font(.system(size: 11.5)).foregroundStyle(Theme.sec).lineLimit(1)
                }
                Spacer(minLength: 4)
                if model.accounts.count > 1 {
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.sec)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)

            if model.accounts.count > 1 {
                Button { choosing = true } label: { label.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .popover(isPresented: $choosing, arrowEdge: .bottom) { list }
            } else {
                label
            }
        }

        private var list: some View {
            VStack(alignment: .leading, spacing: 2) {
                pick(nil) {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 12)).frame(width: 24, height: 24)
                        .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    Text("Všechny účty")
                }
                ForEach(model.accounts) { account in
                    pick(account.id) {
                        AccountAvatar(account: account, size: 24)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(account.name)
                            Text(account.email).font(.system(size: 11)).foregroundStyle(Theme.sec)
                        }
                        Spacer(minLength: 8)
                        if let badge = model.badges[account.id ?? 0], badge > 0 { Text("\(badge)").foregroundStyle(Theme.sec) }
                    }
                }
                Divider().padding(.vertical, 4)
                Button {
                    choosing = false
                    withAnimation(.easeOut(duration: 0.2)) { model.railFolded.toggle() }
                } label: {
                    Label(model.railFolded ? "Ukázat přepínač účtů vlevo" : "Schovat přepínač účtů vlevo",
                          systemImage: model.railFolded ? "sidebar.left" : "chevron.left.2")
                        .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(8).frame(width: 260)
        }

        private func pick(_ id: Int64?, @ViewBuilder content: () -> some View) -> some View {
            Button {
                model.accountId = id
                choosing = false
            } label: {
                HStack(spacing: 9) { content() }
                    .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .background(model.accountId == id ? Theme.pick : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// "Příchozí": new mail on its way through Claude, with a spinner while Claude reads.
    private struct QueueRow: View {
        @Environment(AppModel.self) private var model
        var body: some View {
            Button { model.openBox(.queue) } label: {
                HStack(spacing: 8) {
                    Group {
                        if model.isTriaging { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "tray.and.arrow.down").font(.system(size: 13)).foregroundStyle(Theme.accent) }
                    }
                    .frame(width: 16)
                    Text("Příchozí")
                    Spacer(minLength: 4)
                    if (model.queue["failed"] ?? 0) > 0 { Circle().fill(Theme.warn).frame(width: 6, height: 6) }
                    if model.queueTotal > 0 { Text("\(model.queueTotal)").font(.system(size: 12)).foregroundStyle(Theme.sec) }
                }
                .padding(.horizontal, 8).frame(height: 30)
                .background(model.box == .queue && !model.isSearching && model.view == .mail ? Theme.pick : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.sec)
            .padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 5)
    }

    private func row(_ box: Box, _ icon: String, _ count: Int?, tint: Color = Theme.accent) -> some View {
        Button { model.openBox(box) } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 13)).foregroundStyle(tint).frame(width: 16)
                Text(box.title).lineLimit(1)
                Spacer(minLength: 4)
                if let count, count > 0 { Text("\(count)").font(.system(size: 12)).foregroundStyle(Theme.sec) }
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(model.box == box && !model.isSearching && model.view == .mail ? Theme.pick : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct TopBar: View {
    @Environment(AppModel.self) private var model
    @FocusState private var searchFocused: Bool
    /// Width of everything right of the sidebar. The view switch keeps its words by this width, the same in every
    /// view, so it does not change shape when the owner clicks it.
    let mainWidth: CGFloat

    var body: some View {
        GeometryReader { geo in bar(width: geo.size.width) }
            .frame(height: 52)
            .background(Color.white.contentShape(Rectangle()).gesture(WindowDragGesture()))
    }

    private func bar(width: CGFloat) -> some View {
        let words = mainWidth >= 900
        // What the fixed pieces take: the switch, the paddings and the gaps. The bar drops what does not fit: first
        // the status line, then Odpovědět všem and Přeposlat, and last the words on Nová zpráva.
        let base: CGFloat = 28 + (words ? 190 : 88) + 40
        let roomy = width >= base + 132 + 140 + 278
        let composeWords = roomy || width >= base + 132 + 130 + 206
        return HStack(spacing: 10) {
            HStack(spacing: 0) {
                // Dnes is a row of the sidebar and belongs to the mail side of the switch.
                segment("Pošta", "envelope", .mail, words: words).keyboardShortcut("1", modifiers: .command).help("Pošta (⌘1)")
                segment("Kalendář", "calendar", .calendar, words: words).keyboardShortcut("2", modifiers: .command).help("Kalendář (⌘2)")
            }
            .padding(2)
            .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

            switch model.view {
            case .mail:
                // Writing and searching sit on the left, above the list they belong to; the buttons on the right act
                // on the open conversation.
                compose(words: composeWords)
                searchField
                if roomy, width >= base + 132 + 260 + 278 + 160, !status.isEmpty {
                    Text(status).font(.system(size: 12.5)).foregroundStyle(Theme.sec).lineLimit(1).layoutPriority(-1)
                }
                Spacer(minLength: 0)
                if (model.queue["pending"] ?? 0) > 0, !model.isTriaging {
                    Button("Roztřídit \(model.queue["pending"] ?? 0)") { model.runTriage() }
                        .buttonStyle(PillButtonStyle(prominent: false, small: true))
                }
                ThreadActions(compact: !roomy)
            case .today:
                compose(words: width >= base + 132 + 140)
                searchField
                if !status.isEmpty { Text(status).font(.system(size: 12.5)).foregroundStyle(Theme.sec).lineLimit(1).layoutPriority(-1) }
                Spacer(minLength: 0)
            case .calendar:
                CalendarBar(words: width >= base + 700, status: width >= base + 860)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
    }

    private func compose(words: Bool) -> some View {
        BarPrimaryButton(title: "Nová zpráva", symbol: "square.and.pencil", words: words) { model.newMessage() }
            .help(model.titled(.newMessage)).disabled(model.accounts.isEmpty)
    }

    private var searchField: some View {
        @Bindable var model = model
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.ter)
            TextField("Hledat v poště", text: $model.search).textFieldStyle(.plain).focused($searchFocused)
                .onChange(of: model.focusSearch) { _, asked in if asked { searchFocused = true; model.focusSearch = false } }
            if !model.search.isEmpty {
                Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.ter).help("Zrušit hledání")
            }
        }
        .padding(.horizontal, 10).frame(minWidth: 120, idealWidth: 260, maxWidth: 260).frame(height: 32)
        .background(Color.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
    }

    /// What is going on right now: a download, the triage, a notice or an error. Empty when nothing is.
    private var status: String {
        if let p = model.google.progress.values.first, p.total > 0 { return "Stahuju poštu z Gmailu: \(p.done) z \(p.total)." }
        if !model.notice.isEmpty { return model.notice }
        if let error = model.google.errors.values.first { return error }
        if model.isTriaging {
            let left = (model.queue["pending"] ?? 0) + (model.queue["running"] ?? 0)
            return "Claude třídí, zbývá \(left)."
        }
        return ""
    }

    private func segment(_ title: String, _ symbol: String, _ view: MainView, words: Bool) -> some View {
        let on = view == .calendar ? model.view == .calendar : model.view != .calendar
        return Button { model.view = view } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(on ? Theme.accent : Theme.sec)
                if words { Text(title).font(.system(size: 13, weight: .medium)).fixedSize() }
            }
                .foregroundStyle(on ? Theme.text : Theme.sec)
                .padding(.horizontal, 13).frame(height: 28)
                .background {
                    if on {
                        RoundedRectangle(cornerRadius: 6).fill(.white).shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The one filled button of the bar: Nová zpráva in the mail, Nová událost in the calendar, both in the same place.
struct BarPrimaryButton: View {
    let title: String
    let symbol: String
    /// False in a narrow bar: only the symbol stays.
    let words: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                // The pencil of square.and.pencil sticks out at the top, so the symbol sits a point higher than its box.
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).offset(y: symbol == "square.and.pencil" ? -1 : 0)
                if words { Text(title).font(.system(size: 13, weight: .semibold)).fixedSize() }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, words ? 13 : 0).frame(minWidth: 32).frame(height: 32)
            .background(Theme.accent.opacity(enabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// What Claude cost today and this month. A click opens the Spotřeba tab with the breakdown.
private struct SpendFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if Keychain.apiKey != nil || model.spentMonth > 0 {
            Button {
                UserDefaults.standard.set("usage", forKey: "settingsTab")
                openSettings()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkle").font(.system(size: 11)).foregroundStyle(Theme.accent)
                        Text("Claude dnes").foregroundStyle(Theme.sec)
                        Spacer(minLength: 4)
                        Text(Usage.usd(model.spentToday)).monospacedDigit()
                    }
                    HStack(spacing: 6) {
                        Color.clear.frame(width: 11, height: 1)
                        Text("Tento měsíc").foregroundStyle(Theme.sec)
                        Spacer(minLength: 4)
                        Text(Usage.usd(model.spentMonth)).monospacedDigit()
                    }
                }
                .font(.system(size: 11.5))
                .padding(.horizontal, 8).padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Kolik stálo volání Clauda. Klikni pro rozpis podle úloh a modelů.")
            .overlay(alignment: .top) { Rectangle().fill(Theme.sep).frame(height: 1) }
        }
    }
}
