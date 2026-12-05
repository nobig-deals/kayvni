import NodAI
import NodCore
import SwiftUI

/// What the Dnes page is drawn from. The lists come from the local database and are always there; Claude's brief
/// puts them in order and says why, and is written once a day or when the owner asks.
struct TodayData {
    /// "2026-12-06", the key the brief is stored under.
    var day = ""
    /// Conversations that wait for the owner, newest first.
    var waiting: [ThreadRow] = []
    /// Conversations where the owner waits for someone else.
    var others: [ThreadRow] = []
    /// Meetings and focus time of today and tomorrow.
    var events: [CalendarEvent] = []
    var stored: StoredDayBrief?
    /// Hash of the lists as they are now; differs from the stored one when something changed since the brief.
    var inputHash = ""
    var tones: [Int64: String] = [:]

    var brief: DayBrief? { stored?.brief }
    var isStale: Bool { stored.map { $0.inputHash != inputHash } ?? false }
}

extension AppModel {
    private static let dayKey: Date.ISO8601FormatStyle = .iso8601.year().month().day().dateSeparator(.dash)

    private func briefThread(_ row: ThreadRow) -> BriefThread {
        let proposal = row.proposal.flatMap { try? JSONDecoder().decode(Proposal.self, from: Data($0.utf8)) }
        return BriefThread(id: row.id, from: row.participants, subject: row.subject, gist: row.gist ?? "", chip: row.chip ?? "",
                           tone: today.tones[row.id] ?? "", proposal: proposal.map { $0.short ?? $0.label } ?? "", topic: row.topic ?? "",
                           category: row.category?.rawValue ?? "", lastDate: row.lastDate)
    }
    private func briefEvent(_ e: CalendarEvent) -> BriefEvent? {
        guard let id = e.id else { return nil }
        return BriefEvent(id: id, title: e.title, start: e.start, end: e.end, attendees: e.attendees.map { $0.name.isEmpty ? $0.email : $0.name },
                          location: e.location, unanswered: e.status == "tentative")
    }
    private var briefInput: (events: [BriefEvent], waiting: [BriefThread], others: [BriefThread]) {
        (today.events.compactMap(briefEvent), today.waiting.map(briefThread), today.others.map(briefThread))
    }

    /// Reads the lists of the Dnes page and the brief stored for today.
    func loadToday() {
        let now = Date()
        let start = Calendar.current.startOfDay(for: now)
        var formatter = Self.dayKey
        formatter.timeZone = .current
        var data = TodayData(day: start.formatted(formatter))
        data.waiting = (try? store.threads(ThreadFilter(accountId: accountId, state: .me), limit: DayBriefer.maxWaiting)) ?? []
        data.others = (try? store.threads(ThreadFilter(accountId: accountId, state: .them), limit: DayBriefer.maxOthers)) ?? []
        let from = Int64(start.timeIntervalSince1970)
        data.events = ((try? store.events(from: from, to: from + 2 * 86_400, accountId: accountId)) ?? [])
            .filter { !$0.allDay && $0.kind.takesTime && !calendar.hiddenAccounts.contains($0.accountId) }
            .sorted { $0.start < $1.start }
        data.tones = (try? store.tones(threadIds: (data.waiting + data.others).map(\.id))) ?? [:]
        data.stored = try? store.dayBrief(day: data.day, accountId: accountId ?? 0)
        today = data
        let input = briefInput
        today.inputHash = DayBriefer.inputHash(events: input.events, waiting: input.waiting, others: input.others)
        briefIfNeeded()
    }

    /// Asks for the brief on its own: the first time each day, and again when the lists changed and the brief is
    /// more than three hours old. Not while Claude is still sorting new mail, which would change the lists under it.
    func briefIfNeeded() {
        guard view == .today, !isBriefing, !isDemo, Keychain.apiKey != nil, !isTriaging, (queue["pending"] ?? 0) == 0,
              !today.waiting.isEmpty || !today.events.isEmpty else { return }
        // A snapshot draws what is stored and spends nothing, unless it is asked to with -brief.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-snapshot"), !args.contains("-brief") { return }
        if let stored = today.stored {
            guard today.isStale, Int64(Date().timeIntervalSince1970) - stored.createdAt > 3 * 3_600 else { return }
        }
        writeBrief()
    }

    /// Asks Claude for the brief now and stores it for today.
    func writeBrief() {
        guard !isBriefing, let key = Keychain.apiKey else { return }
        var briefer = DayBriefer(client: ClaudeClient.metered(key: key, purpose: "today", store: store))
        briefer.model = assistModel
        let input = briefInput
        let hash = today.inputHash, day = today.day, account = accountId ?? 0
        isBriefing = true
        briefProblem = ""
        Task {
            defer { isBriefing = false }
            do {
                let (brief, model) = try await briefer.brief(events: input.events, waiting: input.waiting, others: input.others)
                try store.saveDayBrief(brief, day: day, accountId: account, inputHash: hash, model: model)
                refreshSpend()
                if today.day == day, (accountId ?? 0) == account { today.stored = try? store.dayBrief(day: day, accountId: account) }
            } catch {
                briefProblem = "Přehled se nepovedlo napsat: \(error)"
            }
        }
    }

    /// Shows one of the mail lists, from Dnes or the sidebar.
    func openBox(_ box: Box) {
        search = ""
        self.box = box
        view = .mail
    }
}

/// The Dnes page, laid out as a board: the date with the day in one sentence, four numbers, and cards. Claude's
/// points and the conversations to handle first on the left, the calendar of today and tomorrow on the right.
/// Every row leads to the conversation or the event it is about.
struct TodayView: View {
    @Environment(AppModel.self) private var model

    private struct Entry: Identifiable {
        var row: ThreadRow
        var tag: String
        var why: String
        var id: Int64 { row.id }
    }

    private var data: TodayData { model.today }

    /// Claude's order while the conversations still wait; without a brief, the important ones first, then the newest.
    private var priorities: [Entry] {
        let byId = Dictionary(data.waiting.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let brief = data.brief {
            return brief.priorities.compactMap { item in byId[item.threadId].map { Entry(row: $0, tag: item.tag, why: item.why) } }
        }
        let people = data.waiting.filter { $0.category != .notification && $0.category != .newsletter }
        let sorted = (people.isEmpty ? data.waiting : people).sorted { (($0.category == .important) ? 1 : 0, $0.lastDate) > (($1.category == .important) ? 1 : 0, $1.lastDate) }
        return sorted.prefix(5).map { Entry(row: $0, tag: $0.chip ?? "", why: "") }
    }

    /// Whom Claude would remind; without a brief, whoever has been silent for three days or more, the longest first.
    private var followups: [Entry] {
        let byId = Dictionary(data.others.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func silent(_ row: ThreadRow) -> String { "Mlčí \(plural(days(since: row.lastDate), "den", "dny", "dní"))" }
        if let brief = data.brief {
            return brief.followups.compactMap { item in byId[item.threadId].map { Entry(row: $0, tag: item.tag.isEmpty ? silent($0) : item.tag, why: item.why) } }
        }
        return data.others.filter { days(since: $0.lastDate) >= 3 }.sorted { $0.lastDate < $1.lastDate }.prefix(5).map { Entry(row: $0, tag: silent($0), why: "") }
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    tiles.padding(.top, 20)
                    if geo.size.width >= 900 {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(spacing: 0) { claude; first; reminders }.frame(maxWidth: .infinity)
                            VStack(spacing: 0) { day("Dnes", todaysEvents, empty: "Dnes v kalendáři nic nemáš."); day(tomorrowTitle, tomorrowsEvents, empty: "Zítra zatím nic.") }
                                .frame(width: min(400, geo.size.width * 0.36))
                        }
                    } else {
                        claude
                        first
                        day("Dnes", todaysEvents, empty: "Dnes v kalendáři nic nemáš.")
                        day(tomorrowTitle, tomorrowsEvents, empty: "Zítra zatím nic.")
                        reminders
                    }
                }
                .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 60)
                .frame(maxWidth: 1240, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .bottomLeading) {
                if let undo = model.undo { UndoBar(undo: undo).frame(width: 420).padding(.leading, 20).padding(.bottom, 8) }
            }
        }
        .background(Color(hex: 0xF3F3F6))
    }

    // MARK: The date and who wrote the brief

    private var header: some View {
        HStack(alignment: .lastTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Date().formatted(Date.FormatStyle(locale: Theme.cs).weekday(.wide).day().month(.wide)).capitalizedFirst)
                    .font(.system(size: 26, weight: .bold))
                Text(data.brief.map(\.headline).flatMap { $0.isEmpty ? nil : $0 } ?? plainSummary)
                    .font(.system(size: 15)).foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                if model.isBriefing {
                    ProgressView().controlSize(.small)
                    Text("Claude píše přehled…")
                } else if let stored = data.stored {
                    Text("Claude v \(shortTime(stored.createdAt))" + (data.isStale ? ", od té doby přibyly změny" : ""))
                        .help("Napsal \(modelName(stored.model)).")
                    Button { model.writeBrief() } label: { Label("Aktualizovat", systemImage: "arrow.clockwise") }
                        .buttonStyle(PillButtonStyle(prominent: data.isStale, small: true))
                }
            }
            .font(.system(size: 12)).foregroundStyle(Theme.sec).fixedSize()
        }
    }

    /// What the page says before Claude wrote anything: only what the counts show.
    private var plainSummary: String {
        let meetings = todaysEvents.count
        let wait = model.counts[.me] ?? 0
        if wait == 0, meetings == 0 { return "Nic na tebe nečeká a v kalendáři dnes nic nemáš." }
        let a = wait == 0 ? "Nic na tebe nečeká" : (wait == 1 ? "Čeká na tebe 1 konverzace" : "Čeká na tebe \(plural(wait, "konverzace", "konverzace", "konverzací"))")
        let b = meetings == 0 ? "v kalendáři dnes nic nemáš" : "dnes máš \(plural(meetings, "schůzku", "schůzky", "schůzek"))"
        return "\(a), \(b)."
    }

    private func modelName(_ id: String) -> String {
        guard id.hasPrefix("claude-") else { return "Claude" }
        let parts = id.dropFirst(7).split(separator: "-")
        return "Claude \(parts.first.map { $0.capitalized } ?? "") \(parts.dropFirst().joined(separator: "."))".trimmingCharacters(in: .whitespaces)
    }

    // MARK: The four numbers

    private var tiles: some View {
        let meetings = todaysEvents.count
        return HStack(spacing: 12) {
            TodayTile(value: model.counts[.me] ?? 0, label: "Čeká na tebe", symbol: ThreadState.me.symbol, tint: Theme.accent) { model.openBox(.state(.me)) }
            TodayTile(value: model.counts[.them] ?? 0, label: "Čekáš na odpověď", symbol: ThreadState.them.symbol, tint: Theme.warn) { model.openBox(.state(.them)) }
            TodayTile(value: meetings, label: meetings == 1 ? "Schůzka dnes" : (2...4).contains(meetings) ? "Schůzky dnes" : "Schůzek dnes",
                      symbol: "calendar", tint: Theme.ok) { model.view = .calendar }
            TodayTile(value: invitations, label: invitations == 1 ? "Pozvánka bez odpovědi" : (2...4).contains(invitations) ? "Pozvánky bez odpovědi" : "Pozvánek bez odpovědi",
                      symbol: "envelope.badge", tint: Color(hex: 0x8E5BD9)) { model.view = .calendar }
        }
    }

    private var invitations: Int { data.events.filter { $0.status == "tentative" }.count }

    // MARK: Claude's points

    @ViewBuilder private var claude: some View {
        if let brief = data.brief, !brief.highlights.isEmpty {
            card("Co dnes nesmí uniknout", symbol: "sparkle", tinted: true) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(brief.highlights.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Circle().fill(Theme.accent).frame(width: 5, height: 5).offset(y: -2.5)
                            Text(point).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                }
                .padding(.vertical, 12)
            }
        } else if data.brief == nil, !model.isBriefing {
            card("Přehled od Clauda", symbol: "sparkle", tinted: true) {
                HStack(spacing: 10) {
                    if Keychain.apiKey == nil || model.isDemo {
                        Text(model.isDemo ? "Na ukázkových datech Claude přehled nepíše. Seznamy níž jsou seřazené podle data."
                             : "Claude ti každé ráno seřadí, co řešit první, a připraví tě na schůzky. Klíč přidáš v Nastavení → Claude.")
                    } else if !model.briefProblem.isEmpty {
                        Text(model.briefProblem).foregroundStyle(Theme.warnText).lineLimit(3)
                        Spacer(minLength: 8)
                        Button("Zkusit znovu") { model.writeBrief() }.buttonStyle(PillButtonStyle(small: true))
                    } else {
                        Text("Claude seřadí, co řešit první, a připraví tě na schůzky.")
                        Spacer(minLength: 8)
                        Button("Napsat přehled dne") { model.writeBrief() }.buttonStyle(PillButtonStyle(small: true))
                    }
                }
                .font(.system(size: 13)).padding(.vertical, 12)
            }
        }
    }

    // MARK: What to handle first

    @ViewBuilder private var first: some View {
        let entries = priorities
        let rest = (model.counts[.me] ?? 0) - entries.count
        card("Nejdřív tohle", link: rest > 0 ? ("Všech \(model.counts[.me] ?? 0)", { model.openBox(.state(.me)) }) : nil) {
            if entries.isEmpty {
                empty(data.waiting.isEmpty ? "Nic na tebe nečeká." : data.brief != nil ? "Z přehledu máš všechno vyřízené." : "Nic naléhavého.")
            } else {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Theme.sep.frame(height: 0.5).padding(.leading, 34) }
                    TodayThreadRow(row: entry.row, tag: entry.tag, why: entry.why, order: index + 1, urgent: urgent(entry.row), account: account(entry.row),
                                   action: proposal(entry.row).map { ($0, { model.openThread(entry.row.id) }) })
                }
            }
        }
    }

    @ViewBuilder private var reminders: some View {
        let entries = followups
        if !entries.isEmpty {
            card("Připomeň se", link: ("Všech \(model.counts[.them] ?? 0)", { model.openBox(.state(.them)) })) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Theme.sep.frame(height: 0.5).padding(.leading, 34) }
                    TodayThreadRow(row: entry.row, tag: entry.tag, why: entry.why, order: nil, urgent: true, account: account(entry.row),
                                   action: ("Připomenout", { model.reply(entry.row.id) }))
                }
            }
        }
    }

    private func urgent(_ row: ThreadRow) -> Bool { ["urgent", "tense", "negative"].contains(data.tones[row.id] ?? "") }

    private func proposal(_ row: ThreadRow) -> String? {
        guard let p = row.proposal.flatMap({ try? JSONDecoder().decode(Proposal.self, from: Data($0.utf8)) }), p.kind != .none else { return nil }
        let text = p.short ?? p.label
        return text.isEmpty ? nil : text.capitalizedFirst
    }

    /// Set when the page mixes accounts, so a row says which one it belongs to.
    private func account(_ row: ThreadRow) -> Account? {
        model.accountId == nil && model.accounts.count > 1 ? model.accounts.first { $0.id == row.accountId } : nil
    }

    private func days(since ts: Int64) -> Int {
        let cal = Calendar.current
        return max(0, cal.dateComponents([.day], from: cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(ts))), to: cal.startOfDay(for: Date())).day ?? 0)
    }

    // MARK: The calendar

    private var todaysEvents: [CalendarEvent] { data.events.filter { Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval($0.start))) } }
    private var tomorrowsEvents: [CalendarEvent] { data.events.filter { !Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval($0.start))) } }
    private var tomorrowTitle: String {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        return "Zítra, \(tomorrow.formatted(Date.FormatStyle(locale: Theme.cs).weekday(.wide)))"
    }

    private func day(_ title: String, _ list: [CalendarEvent], empty text: String) -> some View {
        let notes = Dictionary((data.brief?.meetings ?? []).map { ($0.eventId, $0) }, uniquingKeysWith: { a, _ in a })
        let threads = Dictionary((data.waiting + data.others).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return card(title, link: list.isEmpty ? nil : (plural(list.count, "schůzka", "schůzky", "schůzek"), { model.view = .calendar })) {
            if list.isEmpty {
                empty(text)
            } else {
                ForEach(Array(list.enumerated()), id: \.offset) { index, event in
                    if index > 0 { Theme.sep.frame(height: 0.5) }
                    let meeting = event.id.flatMap { notes[$0] }
                    TodayEventRow(event: event, note: meeting?.note ?? "", related: (meeting?.threadIds ?? []).compactMap { threads[$0] })
                }
            }
        }
    }

    // MARK: Pieces

    /// A titled white card, as in the contact panel; `tinted` marks what Claude wrote.
    private func card<Content: View>(_ title: String, symbol: String? = nil, tinted: Bool = false, link: (title: String, action: () -> Void)? = nil,
                                     @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Theme.accent) }
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(tinted ? Theme.accentText : Theme.sec)
                Spacer(minLength: 8)
                if let link {
                    Button(action: link.action) {
                        HStack(spacing: 3) { Text(link.title); Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)) }
                            .font(.system(size: 12)).foregroundStyle(Theme.sec).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tinted ? Theme.accent.opacity(0.07) : Color.white, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tinted ? Theme.accent.opacity(0.18) : Color.black.opacity(0.07), lineWidth: 0.5))
        }
        .padding(.top, 22)
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.ter).padding(.vertical, 14)
    }
}

/// One number of the day with what it counts; a click shows the list behind it.
private struct TodayTile: View {
    let value: Int
    let label: String
    let symbol: String
    let tint: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(value == 0 ? Theme.ter : tint)
                    .frame(width: 36, height: 36).background((value == 0 ? Color.black.opacity(0.05) : tint.opacity(0.12)), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(value)").font(.system(size: 24, weight: .semibold)).monospacedDigit().foregroundStyle(value == 0 ? Theme.ter : Theme.text)
                    Text(label).font(.system(size: 12)).foregroundStyle(Theme.sec).lineLimit(1).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(hover ? 0.18 : 0.07), lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// One conversation on Dnes, built like a row of the mail list: who, a label saying why it is here, when, and
/// what it is about. A click opens it in the mail.
private struct TodayThreadRow: View {
    @Environment(AppModel.self) private var model
    let row: ThreadRow
    /// A few words saying why the conversation is here.
    let tag: String
    /// The same as a sentence, shown on hover.
    let why: String
    /// Place in Claude's order; nil where the list has no order.
    let order: Int?
    let urgent: Bool
    let account: Account?
    /// The step offered at the right: its words and what the click does.
    let action: (title: String, run: () -> Void)?
    @State private var hover = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Group {
                if let order { Text("\(order)").font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.accentText) }
                else { Image(systemName: "clock").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.warnText) }
            }
            .frame(width: 22, height: 22).background((order == nil ? Theme.warn : Theme.accent).opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(row.participants).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if !tag.isEmpty {
                        Text(tag).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                            .foregroundStyle(urgent ? Theme.warnText : Theme.sec)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(urgent ? Theme.warn.opacity(0.14) : Color.black.opacity(0.06), in: Capsule())
                    }
                    Spacer(minLength: 4)
                    Text(([shortTime(row.lastDate)] + (account.map { [$0.name] } ?? [])).joined(separator: ", "))
                        .font(.system(size: 12)).foregroundStyle(Theme.sec).lineLimit(1).fixedSize()
                }
                Text(row.title).font(.system(size: 13)).lineLimit(2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Theme.text)
            }
            if let action {
                Button(action.title, action: action.run).buttonStyle(PillButtonStyle(prominent: false, small: true)).fixedSize()
                    .frame(minWidth: 150, alignment: .trailing)
            }
        }
        .padding(.vertical, 11)
        .background(hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8).inset(by: -6))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.openThread(row.id) }
        .contextMenu { ThreadMenu(row: row) }
        .help(why)
    }
}

/// One meeting on Dnes: when, what and with whom; under it what Claude would have ready and the conversations
/// that belong to it.
private struct TodayEventRow: View {
    @Environment(AppModel.self) private var model
    let event: CalendarEvent
    let note: String
    let related: [ThreadRow]
    @State private var hover = false

    var body: some View {
        let over = event.end < Int64(Date().timeIntervalSince1970)
        // Without a name, the part of the address before @ says who it is in less room.
        let people = event.attendees.map { $0.name.isEmpty ? $0.email : $0.name }.map { $0.contains("@") ? String($0.split(separator: "@").first ?? "") : $0 }
            .filter { !$0.isEmpty }.prefix(4).joined(separator: ", ")
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(clock(event.start)).font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(over ? Theme.ter : Theme.text)
                Text(clock(event.end)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.ter)
            }
            .frame(width: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(event.title).font(.system(size: 13, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(over ? Theme.sec : Theme.text)
                    if event.status == "tentative" {
                        Text("Bez odpovědi").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.warnText).fixedSize()
                            .padding(.horizontal, 8).padding(.vertical, 2).background(Theme.warn.opacity(0.14), in: Capsule())
                    }
                }
                if !people.isEmpty {
                    Text(people + (event.attendees.count > 4 ? " a další" : "")).font(.system(size: 12)).foregroundStyle(Theme.sec).lineLimit(1)
                }
                if !note.isEmpty || !related.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        if !note.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "sparkle").font(.system(size: 10)).foregroundStyle(Theme.accent)
                                Text(note).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                            }
                        }
                        ForEach(related) { row in
                            Button { model.openThread(row.id) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "envelope").font(.system(size: 10))
                                    Text(row.title).font(.system(size: 12)).lineLimit(1)
                                }
                                .foregroundStyle(Theme.accentText).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
        .background(hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8).inset(by: -6))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.openEvent(event) }
    }

    private func clock(_ ts: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(ts)).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Theme.cs))
    }
}

extension String {
    /// "neděle 6. prosince" as "Neděle 6. prosince".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
