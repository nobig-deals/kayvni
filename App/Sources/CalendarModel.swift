import Foundation
import NodAI
import NodCore
import Observation

struct Note: Hashable { var text: String; var source: String }

/// Something the event still waits for, tied to a mail thread by its subject.
struct Need: Hashable {
    var subject: String
    var label: String
    var open: Note
    var done: Note
}

/// What Claude knows around an event. Sample text until meeting briefs are generated.
struct EventExtras {
    var need: Need?
    var context: [Note] = []
}

/// A step Claude proposes, drawn into the week as a dashed block.
struct Suggestion: Identifiable, Hashable {
    enum Action: Hashable { case confirmThread(subject: String), add(place: String) }
    let id: String
    var day: Int
    var start: Int
    var end: Int
    var title: String
    var why: String
    var button: String
    var account: String
    var action: Action
}

/// An event built from a typed or dictated sentence, shown for confirmation before it exists.
struct EventOffer: Equatable {
    var event: CalendarEvent
    /// For attendee names that fit more than one contact: the alternatives.
    var alternatives: [String: [Contact]] = [:]
    /// The sentence gave no time, so the first free slot was used.
    var slotChosen = false
    var conflict: String?
    var freeAt: Int?
    var question = ""
    var byClaude = false
}

/// The week shown in the calendar, read from the local database.
@MainActor @Observable
final class CalendarModel {
    nonisolated static let dayStart = 8 * 60, dayEnd = 18 * 60
    static let dayNames = ["Po", "Út", "St", "Čt", "Pá", "So", "Ne"]

    let store: Store
    var accounts: [Account] = []
    var events: [CalendarEvent] = []
    var settled: Set<String> = []          // suggestions confirmed or thrown away
    var hiddenAccounts: Set<Int64> = []
    var selected: String? { didSet { if selected == nil, oldValue != nil { closedAt = .now } } }
    /// A new event being drawn or filled in, not saved yet.
    var draft: CalendarEvent? { didSet { if draft == nil, oldValue != nil { closedAt = .now } } }
    /// When an event's details last closed. A click outside them closes them and still reaches the grid underneath;
    /// that click only closes, it does not start a new event.
    @ObservationIgnored private var closedAt = Date.distantPast
    var justClosed: Bool { Date().timeIntervalSince(closedAt) < 0.6 }
    /// True while the user is still dragging out a new event; its details wait until they let go.
    var dragging = false
    var addText = "" { didSet { if addText != oldValue { claudeOffer = nil; problem = "" } } }
    /// Set once Claude has read the current sentence.
    var claudeOffer: EventOffer?
    var interpreting = false
    var problem = ""
    var lastDeleted: CalendarEvent?
    /// Called with the account after an event was saved or deleted, so a Google calendar gets the change.
    var onChange: (@MainActor (Int64) -> Void)?
    /// Saturday and Sunday in the week. On by default: a weekend birthday or trip should not go unseen.
    var showWeekend = UserDefaults.standard.object(forKey: "calendarWeekend") == nil ? true : UserDefaults.standard.bool(forKey: "calendarWeekend") {
        didSet { UserDefaults.standard.set(showWeekend, forKey: "calendarWeekend") }
    }
    var dayCount: Int { showWeekend ? 7 : 5 }

    /// Monday of the week on screen.
    var monday: Date
    private let thisMonday: Date
    /// Today's column in the week on screen: 0 = Monday. Outside 0...6 when another week is shown.
    var today: Int { Calendar.current.dateComponents([.day], from: monday, to: Calendar.current.startOfDay(for: Date())).day ?? 0 }
    var isThisWeek: Bool { monday == thisMonday }

    init(store: Store, now: Date = Date()) {
        self.store = store
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = .current
        let start = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        monday = start
        thisMonday = start
    }

    /// Moves the view by whole weeks; 0 returns to the current week.
    func showWeek(_ delta: Int) {
        monday = delta == 0 ? thisMonday : Calendar.current.date(byAdding: .day, value: 7 * delta, to: monday) ?? monday
        selected = nil
        draft = nil
        reload()
    }

    func reload() {
        let from = Int64(monday.timeIntervalSince1970)
        events = (try? store.events(from: from, to: from + 7 * 86_400)) ?? []
    }

    /// Shows the week that contains the given day.
    func show(_ date: Date) {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = .current
        monday = cal.dateInterval(of: .weekOfYear, for: date)?.start ?? monday
        selected = nil
        draft = nil
        reload()
    }

    // MARK: What deserves attention this week

    struct Insight: Identifiable, Hashable {
        enum Kind { case missing, invitation, clash, note }
        var id: String
        var kind: Kind
        var text: String
        /// Block to open when the row is clicked.
        var target: String?
    }

    /// Observations about the week on screen, worked out from its events: what is not ready,
    /// what waits for an answer, what collides, where the load and the free time are.
    func insights(waiting: Set<String>) -> [Insight] {
        // Out of office, working location and birthdays are no work to do, so they don't count as clashes or load.
        let all = events.filter { !hiddenAccounts.contains($0.accountId) && !$0.allDay }
        let shown = all.filter { $0.kind.takesTime }
        var out: [Insight] = []
        for e in shown {
            if let need = extras(e).need, waiting.contains(need.subject) {
                out.append(Insight(id: "need-\(e.id ?? 0)", kind: .missing, text: "\(e.title): \(need.label.prefix(1).lowercased() + need.label.dropFirst()).", target: "e\(e.id ?? 0)"))
            }
        }
        for e in shown where e.status == "tentative" {
            out.append(Insight(id: "inv-\(e.id ?? 0)", kind: .invitation, text: "Pozvánka čeká na odpověď: \(e.title).", target: "e\(e.id ?? 0)"))
        }
        let meetings = shown.filter { $0.kind != .focusTime }
        for (i, a) in meetings.enumerated() {
            for b in meetings.dropFirst(i + 1) where a.start < b.end && b.start < a.end {
                out.append(Insight(id: "clash-\(a.id ?? 0)-\(b.id ?? 0)", kind: .clash, text: "Kryjí se: \(a.title) a \(b.title).", target: "e\(b.id ?? 0)"))
            }
        }
        let inDay = ["v pondělí", "v úterý", "ve středu", "ve čtvrtek", "v pátek", "v sobotu", "v neděli"]
        let dayName = ["pondělí", "úterý", "středa", "čtvrtek", "pátek", "sobota", "neděle"]
        let byDay = (0..<7).map { d in shown.filter { day($0.start) == d } }
        let load = byDay.map { $0.reduce(0) { $0 + Int($1.end - $1.start) / 60 } }
        if let busiest = load.indices.max(by: { load[$0] < load[$1] }), load[busiest] > 0 {
            let h = load[busiest] / 60, m = load[busiest] % 60
            out.append(Insight(id: "busy", kind: .note, text: "Nejvíc toho máš \(inDay[busiest]): \(plural(byDay[busiest].count, "událost", "události", "událostí")), \(h > 0 ? "\(h) h " : "")\(m > 0 ? "\(m) min" : "")".trimmingCharacters(in: .whitespaces) + "."))
        }
        // Longest stretch without anything between 9:00 and 17:00 on a working day, from today on.
        // Time out of office is not free time.
        var best: (day: Int, from: Int, to: Int)?
        for d in 0..<5 where !isThisWeek || d >= today {
            var cursor = max(9 * 60, isThisWeek && d == today ? nowMinutes : 0)
            let away = all.filter { $0.kind == .outOfOffice && day($0.start) == d }
            let spans = (byDay[d] + away).map(span).sorted { $0.0 < $1.0 } + [(17 * 60, 17 * 60)]
            for (s, e) in spans {
                let gapEnd = min(s, 17 * 60)
                if gapEnd - cursor > (best.map { $0.to - $0.from } ?? 89) { best = (d, cursor, gapEnd) }
                cursor = max(cursor, e)
            }
        }
        if let best { out.append(Insight(id: "free", kind: .note, text: "Nejdelší volno: \(dayName[best.day]) \(Self.clock(best.from))–\(Self.clock(best.to)).")) }
        if let early = (0..<5).first(where: { d in byDay[d].contains { minutes($0.start) < 9 * 60 } }), let first = byDay[early].map({ minutes($0.start) }).min() {
            out.append(Insight(id: "early", kind: .note, text: "\(inDay[early].prefix(1).uppercased() + inDay[early].dropFirst()) začínáš už v \(Self.clock(first))."))
        }
        return out
    }

    // MARK: Time

    var nowMinutes: Int { minutes(Int64(Date().timeIntervalSince1970)) }
    func date(_ day: Int) -> Date { Calendar.current.date(byAdding: .day, value: day, to: monday) ?? monday }
    func timestamp(day: Int, minutes: Int) -> Int64 { Int64(date(day).timeIntervalSince1970) + Int64(minutes) * 60 }
    func day(_ ts: Int64) -> Int { Calendar.current.dateComponents([.day], from: monday, to: Date(timeIntervalSince1970: TimeInterval(ts))).day ?? 0 }
    func minutes(_ ts: Int64) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(ts)))
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
    func dayLabel(_ day: Int) -> String {
        "\(Self.dayNames[min(max(day, 0), 6)]) \(date(day).formatted(Date.FormatStyle(locale: Theme.cs).day().month(.defaultDigits)))"
    }
    func when(_ e: CalendarEvent) -> String { "\(dayLabel(day(e.start))), \(Self.clock(minutes(e.start)))–\(Self.clock(minutes(e.end)))" }
    var weekTitle: String {
        let f = Date.FormatStyle(locale: Theme.cs)
        let first = date(0), last = date(dayCount - 1)
        if Calendar.current.component(.month, from: first) != Calendar.current.component(.month, from: last) {
            return "\(first.formatted(f.day().month(.wide))) – \(last.formatted(f.day().month(.wide)))"
        }
        return "\(Calendar.current.component(.day, from: first)).–\(last.formatted(f.day().month(.wide)))"
    }
    static func clock(_ minutes: Int) -> String { "\(minutes / 60):" + String(format: "%02d", minutes % 60) }

    func account(_ id: Int64) -> Account? { accounts.first { $0.id == id } }
    func accountId(named name: String) -> Int64? { accounts.first { $0.name == name }?.id }

    // MARK: Claude's suggestions and notes

    func extras(_ e: CalendarEvent) -> EventExtras { Demo.extras[e.title] ?? EventExtras() }

    /// `waiting`: subjects of mail threads that still wait for the user.
    func suggestions(waiting: Set<String>) -> [Suggestion] {
        guard isThisWeek, accounts.contains(where: { $0.kind == "demo" }) else { return [] }
        var out: [Suggestion] = []
        if waiting.contains("Přístupy do Shoptetu") {
            out.append(Suggestion(id: "s-harmonogram", day: 1, start: 9 * 60 + 36, end: 10 * 60, title: "Poslat harmonogram",
                                  why: "Radka se na něj ráno ptala a kickoff je v 10:00. Koncept je hotový.", button: "Odeslat odpověď",
                                  account: "Studio", action: .confirmThread(subject: "Přístupy do Shoptetu")))
        }
        if waiting.contains("Nabídka na web a konfigurátor") {
            out.append(Suggestion(id: "s-nabidka", day: 1, start: 12 * 60, end: 12 * 60 + 30, title: "Odeslat nabídku Hruškovi",
                                  why: "Prezentace je ve 14:30 a nabídka leží v konceptech. Tady máš půl hodiny volno.", button: "Odeslat nabídku",
                                  account: "Studio", action: .confirmThread(subject: "Nabídka na web a konfigurátor")))
        }
        out.append(Suggestion(id: "s-cesta", day: 1, start: 12 * 60 + 44, end: 13 * 60, title: "Cesta na oběd",
                              why: "Do Bistra Na Kovárně je to 14 minut pěšky.", button: "Přidat cestu", account: "Osobní", action: .add(place: "14 minut pěšky")))
        out.append(Suggestion(id: "s-prace", day: 3, start: 9 * 60, end: 12 * 60, title: "Práce na Lípě & synovi",
                              why: "Jediné volné dopoledne v týdnu. Na Lípu & syna ti zbývají asi tři hodiny práce.", button: "Zablokovat čas",
                              account: "Studio", action: .add(place: "")))
        return out.filter { !settled.contains($0.id) }
    }

    func accept(_ s: Suggestion) {
        if case .add(let place) = s.action, let account = accountId(named: s.account) ?? accounts.first?.id {
            save(CalendarEvent(accountId: account, title: s.title, start: timestamp(day: s.day, minutes: s.start), end: timestamp(day: s.day, minutes: s.end), location: place))
        }
        settled.insert(s.id)
        selected = nil
    }

    var pendingInvitations: Int { events.filter { $0.status == "tentative" }.count }
    /// Today's meetings and focus time that have not started yet, soonest first.
    var restOfToday: [CalendarEvent] {
        let now = Int64(Date().timeIntervalSince1970)
        return events.filter { !$0.allDay && $0.kind.takesTime && day($0.start) == today && $0.start > now }
    }
    /// Today's status: where the owner works, time off, birthdays and other whole-day entries.
    var todayStatus: [CalendarEvent] {
        events.filter { e in (e.allDay || e.kind == .outOfOffice) && covers(e, day: today)
            && !(e.kind == .outOfOffice && !e.allDay && e.end <= Int64(Date().timeIntervalSince1970)) }
    }

    // MARK: Laying out the week

    /// Whole-day entries that cover the day, working location first, then the rest by title.
    func allDay(_ d: Int) -> [CalendarEvent] {
        events.filter { $0.allDay && covers($0, day: d) }
            .sorted { ($0.kind.isWorkingLocation ? 0 : 1, $0.title) < ($1.kind.isWorkingLocation ? 0 : 1, $1.title) }
    }

    func covers(_ e: CalendarEvent, day d: Int) -> Bool {
        let from = timestamp(day: d, minutes: 0), to = timestamp(day: d + 1, minutes: 0)
        return e.start < to && e.end > from
    }

    /// Start and end of a timed event in minutes of its first day; one that runs past midnight ends at 24:00.
    func span(_ e: CalendarEvent) -> (Int, Int) {
        let s = minutes(e.start)
        return (s, day(e.end) > day(e.start) ? 24 * 60 : max(minutes(e.end), s))
    }

    /// The hours the week grid shows: at least 8 to 18, stretched to whole hours around the earliest and latest event.
    var gridStart: Int {
        let starts = events.filter { !$0.allDay && day($0.start) >= 0 && day($0.start) < dayCount }.map { span($0).0 }
        return min(Self.dayStart, (starts.min() ?? Self.dayStart) / 60 * 60)
    }
    var gridEnd: Int {
        let ends = events.filter { !$0.allDay && day($0.start) >= 0 && day($0.start) < dayCount }.map { span($0).1 }
        return max(Self.dayEnd, min(24 * 60, ((ends.max() ?? Self.dayEnd) + 59) / 60 * 60))
    }

    /// Side-by-side places for overlapping blocks: for each key its lane and how many lanes its group needs.
    static func lanes(_ spans: [(key: String, start: Int, end: Int)]) -> [String: (lane: Int, of: Int)] {
        var out: [String: (lane: Int, of: Int)] = [:]
        var group: [(key: String, lane: Int)] = [], laneEnds: [Int] = [], groupEnd = Int.min
        func close() {
            for g in group { out[g.key] = (g.lane, laneEnds.count) }
            group = []; laneEnds = []
        }
        for s in spans.sorted(by: { ($0.start, -$0.end, $0.key) < ($1.start, -$1.end, $1.key) }) {
            if s.start >= groupEnd { close(); groupEnd = Int.min }
            // A block is drawn at least 20 minutes tall, so a shorter one still needs its own lane.
            let end = max(s.end, s.start + 20)
            let lane = laneEnds.firstIndex { $0 <= s.start } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(end) } else { laneEnds[lane] = end }
            group.append((s.key, lane))
            groupEnd = max(groupEnd, end)
        }
        close()
        return out
    }

    // MARK: Changing events

    @discardableResult
    func save(_ event: CalendarEvent) -> CalendarEvent? {
        let saved = try? store.saveEvent(event)
        reload()
        onChange?(event.accountId)
        return saved
    }

    func delete(_ event: CalendarEvent) {
        guard let id = event.id else { return }
        try? store.deleteEvent(id)
        lastDeleted = event
        selected = nil
        reload()
        onChange?(event.accountId)
    }

    func restoreDeleted() {
        guard var e = lastDeleted else { return }
        e.id = nil
        e.providerId = nil      // the original is gone at the provider; this creates it again
        save(e)
        lastDeleted = nil
    }

    func newDraft(day: Int, start: Int, end: Int, account: Int64) {
        selected = nil
        draft = CalendarEvent(accountId: account, title: "", start: timestamp(day: day, minutes: start), end: timestamp(day: day, minutes: end))
    }

    func overlap(day: Int, start: Int, end: Int) -> [CalendarEvent] {
        let a = timestamp(day: day, minutes: start), b = timestamp(day: day, minutes: end)
        return events.filter { $0.start < b && a < $0.end }
    }

    /// First half-hour slot on that day, at or after `from`, where nothing else is.
    func firstFree(day: Int, duration: Int, from: Int) -> Int? {
        var t = Int((Double(max(from, Self.dayStart)) / 30).rounded(.up)) * 30
        while t + duration <= Self.dayEnd {
            if overlap(day: day, start: t, end: t + duration).isEmpty { return t }
            t += 30
        }
        return nil
    }

    // MARK: From a sentence to an event

    /// Contacts whose first name fits a name as it was said ("petrem" fits Petr, "radkou" fits Radka).
    func people(said: String) -> [Contact] {
        let word = said.lowercased()
        guard word.count >= 3 else { return [] }
        return ((try? store.contacts(matching: String(word.prefix(3)), limit: 30)) ?? []).filter { contact in
            guard let first = contact.name.split(separator: " ").first?.lowercased() else { return false }
            let base = first.hasSuffix("a") ? String(first.dropLast()) : first
            return word.hasPrefix(base) && word.count - base.count <= 3
        }
    }

    private func accountGuess(_ title: String, fallback: Int64) -> Int64 {
        let t = title.lowercased()
        if ["oběd", "kafe", "káva", "zubař", "doktor", "školk", "rodi", "narozenin", "kino", "běh"].contains(where: t.contains), let id = accountId(named: "Osobní") { return id }
        if ["spolek", "spolku", "výbor", "brigád", "hřišt"].contains(where: t.contains), let id = accounts.first(where: { $0.name.hasPrefix("Spolek") })?.id { return id }
        return fallback
    }

    private func checked(_ offer: EventOffer) -> EventOffer {
        var o = offer
        let d = day(o.event.start), s = minutes(o.event.start), e = minutes(o.event.end)
        let clash = overlap(day: d, start: s, end: e).first
        o.conflict = clash?.title
        o.freeAt = clash == nil ? nil : firstFree(day: d, duration: e - s, from: s)
        return o
    }

    /// What the sentence in the add field would create, read locally without a network call.
    func localOffer(fallback: Int64) -> EventOffer? {
        guard !addText.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let p = EventParser.parse(addText, today: today)
        let d = p.day
        let duration = min(p.duration, Self.dayEnd - Self.dayStart)
        var start = p.start ?? firstFree(day: d, duration: duration, from: d == today ? nowMinutes : Self.dayStart) ?? Self.dayStart
        start = min(max(start, 0), 24 * 60 - 15)
        var title = p.title
        var attendees: [Attendee] = []
        var alternatives: [String: [Contact]] = [:]
        for said in p.people {
            let fits = people(said: said)
            guard let best = fits.first else { continue }
            attendees.append(Attendee(name: best.name, email: best.email))
            if fits.count > 1 { alternatives[best.name] = Array(fits.dropFirst()) }
            title = title.replacingOccurrences(of: said, with: said.prefix(1).uppercased() + said.dropFirst())
        }
        let event = CalendarEvent(accountId: accountGuess(title, fallback: fallback), title: title,
                                  start: timestamp(day: d, minutes: start), end: timestamp(day: d, minutes: start + duration),
                                  video: p.video ? "meet" : "", attendees: attendees)
        return checked(EventOffer(event: event, alternatives: alternatives, slotChosen: p.start == nil))
    }

    func offer(fallback: Int64) -> EventOffer? { claudeOffer ?? localOffer(fallback: fallback) }

    /// Asks Claude to read the sentence. Without an API key the local reading stays.
    func interpret(fallback: Int64) {
        let sentence = addText
        guard !sentence.trimmingCharacters(in: .whitespaces).isEmpty, !interpreting, let key = Keychain.apiKey else { return }
        let contacts = (try? store.contacts(matching: "", limit: 80)) ?? []
        var interpreter = EventInterpreter(client: ClaudeClient.metered(key: key, purpose: "event", store: store))
        interpreter.model = UserDefaults.standard.string(forKey: AppModel.assistModelKey) ?? "claude-sonnet-5-5"
        interpreting = true
        Task {
            defer { interpreting = false }
            do {
                let r = try await interpreter.interpret(sentence, contacts: contacts, calendars: accounts.map(\.name))
                guard sentence == addText else { return }
                let parts = r.start.split(separator: ":").compactMap { Int($0) }
                let dayDate = (try? Date(r.date, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day())) ?? date(today)
                let d = Calendar.current.dateComponents([.day], from: monday, to: dayDate).day ?? today
                let duration = max(15, r.durationMinutes)
                let start = parts.count == 2 ? parts[0] * 60 + parts[1] : firstFree(day: d, duration: duration, from: Self.dayStart) ?? Self.dayStart
                let event = CalendarEvent(accountId: accountId(named: r.calendar) ?? fallback, title: r.title,
                                          start: timestamp(day: d, minutes: start), end: timestamp(day: d, minutes: start + duration),
                                          location: r.location, video: r.video ? "meet" : "",
                                          attendees: r.attendees.map { Attendee(name: $0.name, email: $0.email) })
                claudeOffer = checked(EventOffer(event: event, slotChosen: parts.count != 2, question: r.question, byClaude: true))
            } catch {
                problem = "Claude větu nepřečetl: \(error)"
            }
        }
    }

    func add(_ offer: EventOffer, at start: Int? = nil) {
        var e = offer.event
        if let start {
            let length = e.end - e.start
            e.start = timestamp(day: day(e.start), minutes: start)
            e.end = e.start + length
        }
        if e.title.isEmpty { e.title = "Nová událost" }
        hiddenAccounts.remove(e.accountId)
        addText = ""
        draft = nil
        if let saved = save(e), let id = saved.id { justAdded = id }
    }
    /// Id of the event added last, so the grid can draw attention to it.
    var justAdded: Int64?
}
