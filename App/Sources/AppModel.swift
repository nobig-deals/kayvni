import Foundation
import NodAI
import AppKit
import NodCore
import NodSync
import Observation

/// What the sidebar can show.
enum Box: Hashable {
    /// New mail on its way through Claude.
    case queue
    case state(ThreadState)
    case all
    case drafts
    case topic(String)
    case category(MailCategory)
    case trash
    /// Conversations put away until a chosen time.
    case snoozed

    var title: String {
        switch self {
        case .queue: "Příchozí"
        case .state(let s): s.title
        case .all: "Všechna pošta"
        case .drafts: "Koncepty"
        case .topic(let name): name
        case .category(let c): c.title
        case .trash: "Koš"
        case .snoozed: "Odložené"
        }
    }
    /// Lists that mix states are shown in groups.
    var isMixed: Bool {
        switch self {
        case .all, .topic, .category(.important): true
        default: false
        }
    }
}

extension ThreadState {
    var title: String {
        switch self {
        case .me: "Čeká na tebe"
        case .them: "Čekáš na odpověď"
        case .fyi: "Na vědomí"
        case .done: "Vyřízeno"
        }
    }
}

enum MainView: String { case today, mail, calendar }

struct Topic: Hashable, Identifiable { var name: String; var open: Int; var id: String { name } }

struct Detail {
    var row: ThreadRow
    var triage: TriageRecord?
    var messages: [MessageRow]
    /// Events this conversation's proposal put in the calendar.
    var addedEvents: [CalendarEvent] = []
    /// When the conversation comes back if nobody answers, nil without a reminder.
    var reminderDue: Int64?
    /// The way out of the mailing list the conversation came from.
    var unsubscribe: UnsubscribeOffer?
    /// The invitation the conversation carries.
    var invite: InviteCard?
}

/// The last change, kept so it can be taken back.
struct Undo {
    let id = UUID()
    var message: String
    /// Nil when the notice has nothing to take back.
    var revert: (@MainActor () -> Void)?
    /// Thread to select again after taking the change back.
    var threadId: Int64?
    /// A second button beside "Vrátit", such as showing what was just added.
    var follow: (title: String, action: @MainActor () -> Void)?
    /// What the change was made to, on a second line: the conversation's sender and title.
    var detail: String?
    /// A notice with a key takes the place of the one shown under the same key, like the steps of one send.
    var key: String?
    /// Seconds until the notice closes by itself; nil for the usual time.
    var life: Double?
}

@MainActor @Observable
final class AppModel {
    let store: Store
    let rulesURL: URL
    let calendar: CalendarModel
    let google: GoogleService
    let dictation = Dictation()
    /// Shown on launch until a real account is connected or the owner chooses the demo.
    var showOnboarding = false
    var onboardingStep: OnboardingStep = .welcome
    var pendingOnboarding = false
    /// Opened to add one more account: only the Google sign-in, none of the first-run setup.
    var addingAccount = false
    var hasDemo: Bool { accounts.contains { $0.kind == "demo" } }

    func finishOnboarding(removeDemo: Bool) {
        if removeDemo {
            try? Demo.remove(store)
            accountId = nil
        }
        UserDefaults.standard.set(true, forKey: "onboardingDone")
        addingAccount = false
        showOnboarding = false
        onboardingStep = .welcome
        reload(selectFirst: true)
    }

    /// Opens the Google sign-in, from Settings. With an account in already, calendars, signature and the Claude key
    /// are set, so only the sign-in shows; the first account still gets the whole setup.
    func addGoogleAccount() {
        addingAccount = !google.googleAccounts.isEmpty
        onboardingStep = .google
        showOnboarding = true
        NSApp.activate()
        NSApp.windows.first { $0.identifier?.rawValue == "main" || $0.title == "Kayvni" }?.makeKeyAndOrderFront(nil)
    }
    /// Closes the add-account sheet. The new account's calendar and signature come from Google and can be changed in Settings.
    func finishAdding() {
        addingAccount = false
        showOnboarding = false
        onboardingStep = .welcome
        reload()
    }
    /// A message waiting out its few seconds before it is sent, so "Vrátit" can still stop it.
    /// The message counting down to its sending: the countdown, and the sending itself.
    private var waitingSend: (timer: Task<Void, Never>, deliver: @MainActor () async -> Void)?

    /// The app opens on Dnes: what to handle first, before the lists.
    var view: MainView = .today { didSet { if view == .today, oldValue != .today { loadToday(); briefIfNeeded() } } }
    /// What the Dnes page shows: the open conversations, the events of today and tomorrow, and Claude's brief.
    var today = TodayData()
    var isBriefing = false
    var briefProblem = ""
    /// Subjects of threads that still wait for the user; the calendar ties events to them.
    var waitingSubjects: Set<String> = []
    var accounts: [Account] = [] { didSet { if accounts.map(\.id) != oldValue.map(\.id) { loadPhotos() } } }
    /// Pictures the owner picked for the account switcher, by account id (AccountPhotos.swift).
    var photos: [Int64: NSImage] = [:]
    /// The owner folded the account switcher away. With a single account it is not shown at all.
    var railFolded = UserDefaults.standard.bool(forKey: "railFolded") {
        didSet { UserDefaults.standard.set(railFolded, forKey: "railFolded") }
    }
    var showsRail: Bool { accounts.count > 1 && !railFolded }
    /// Per account: how many threads wait for the user.
    var badges: [Int64: Int] = [:]
    var accountId: Int64? { didSet { if oldValue != accountId { reload(selectFirst: true) } } }
    var box: Box = .state(.me) { didSet { if oldValue != box { reload(selectFirst: true) } } }
    var rows: [ThreadRow] = []
    var counts: [ThreadState: Int] = [:]
    var unreadByCategory: [MailCategory: Int] = [:]
    /// Claude's queue by status: pending, running, failed.
    var queue: [String: Int] = [:]
    var queueTotal: Int { queue.values.reduce(0, +) }
    /// Thread whose sorting the owner is correcting in the feedback sheet.
    var feedbackFor: Int64?
    /// Conversations waiting for the owner to confirm the move to the trash.
    var confirmTrash: [Int64]?
    /// The conversation whose mailing list the owner is about to leave, while the app asks first.
    var unsubscribeAsking: Int64?
    /// Conversations whose snooze time is being picked in a sheet.
    var snoozeAsking: [Int64]?
    var snoozedCount = 0
    private var ticker: Task<Void, Never>?
    /// The person behind the selected conversation, for the contact panel.
    var contact: ContactProfile?
    var summarizing: String?
    var showContact: Bool = UserDefaults.standard.object(forKey: "showContact") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showContact, forKey: "showContact") }
    }
    var topics: [Topic] = []
    /// The conversation pane is closed: the list takes the whole width as a table, one conversation a line.
    /// A click on a line opens the conversation again.
    var detailClosed = UserDefaults.standard.bool(forKey: "detailClosed") {
        didSet { UserDefaults.standard.set(detailClosed, forKey: "detailClosed") }
    }
    var selection: Int64? { didSet { if oldValue != selection { loadDetail() } } }
    /// Conversations picked with ⌘ or ⇧ in the list. Two or more: actions from the bar, the menu and the keys go to all of them.
    var picked: Set<Int64> = []
    /// Key shortcuts the owner changed in Settings; an empty key means they took the shortcut away.
    var shortcutOverrides: [String: Shortcut] = Shortcut.saved() { didSet { Shortcut.save(shortcutOverrides) } }
    @ObservationIgnored var keyMonitor: Any?
    /// Set by the Hledat shortcut; the search field takes the cursor and clears it.
    var focusSearch = false
    var detail: Detail?
    var draft = ""
    var search = "" {
        didSet {
            guard oldValue != search else { return }
            // Searching from Dnes shows the results where the mail is.
            if isSearching, view == .today { view = .mail }
            reload(selectFirst: true)
        }
    }
    var notice = ""
    /// The notices at the bottom of the list, oldest first. Each closes by itself after a while.
    var toasts: [Undo] = []
    /// The notice under the pointer, which stays open while it is there.
    var hoveredToast: UUID?
    /// The newest notice. Setting one adds it to the stack.
    var undo: Undo? {
        get { toasts.last }
        set { if let newValue { show(newValue) } else if !toasts.isEmpty { toasts.removeLast() } }
    }
    var drafts: [Draft] = []
    /// The message open in the compose sheet.
    var composing: Draft?
    var isTriaging = false
    var pending = 0
    // Each task has the model it needs: sorting every conversation is high-volume and simple, so the small
    // model; a reply the owner sends needs good writing; notes about people and calendar sentences sit between.
    var triageModel: String = UserDefaults.standard.string(forKey: "model.triage") ?? "claude-haiku-5-5" {
        didSet { UserDefaults.standard.set(triageModel, forKey: "model.triage") }
    }
    var draftModel: String = UserDefaults.standard.string(forKey: "model.draft") ?? "claude-sonnet-5-5" {
        didSet { UserDefaults.standard.set(draftModel, forKey: "model.draft") }
    }
    var assistModel: String = UserDefaults.standard.string(forKey: AppModel.assistModelKey) ?? "claude-sonnet-5-5" {
        didSet { UserDefaults.standard.set(assistModel, forKey: AppModel.assistModelKey) }
    }
    /// Read by the calendar too, for the sentences it asks Claude to turn into events.
    static let assistModelKey = "model.assist"

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // -dataDir <folder> runs on a copy of the data, so a snapshot of real mail never writes to the real database.
        let launch = ProcessInfo.processInfo.arguments
        let custom = launch.firstIndex(of: "-dataDir").flatMap { $0 + 1 < launch.count ? URL(fileURLWithPath: launch[$0 + 1]) : nil }
        let dir = custom ?? support.appending(path: "Kayvni")
        // The app was called justnod before; its data folder moves over once.
        let old = support.appending(path: "justnod")
        if custom == nil, !FileManager.default.fileExists(atPath: dir.path), FileManager.default.fileExists(atPath: old.path) {
            try? FileManager.default.moveItem(at: old, to: dir)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        rulesURL = dir.appending(path: "pokyny.md")
        do { store = try Store(path: dir.appending(path: "mail.sqlite").path) }
        catch { fatalError("Databázi se nepodařilo otevřít: \(error)") }
        try? store.requeueInterrupted()
        try? store.requeueBlankTriage()
        // Nothing counts down to its sending after a restart, so a message caught mid-way is a draft again.
        try? store.unqueueDrafts()
        calendar = CalendarModel(store: store)
        google = GoogleService(store: store)
        AppDelegate.beforeQuit = { [weak self] in self?.sendWaitingNow() }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-demo") {
            do { try Demo.reset(store) } catch { notice = "Ukázková data se nepodařilo načíst: \(error)" }
        }
        // Launch arguments for checking a state without clicking: -startView calendar, -addText "…", -select <event id>
        func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        if let v = value("-startView").flatMap(MainView.init(rawValue:)) { view = v }
        if let t = value("-addText") { calendar.addText = t }
        if let b = value("-box"), b == "all" { box = .all }
        reload(selectFirst: true)
        if view == .today { loadToday() }
        google.onChange = { [weak self] initial in self?.afterSync(initial: initial) }
        // The first read takes long; the lists fill as it goes, and Claude waits for the end (see afterSync).
        google.onProgress = { [weak self] in self?.reload() }
        calendar.onChange = { [weak self] accountId in self?.google.pushCalendar(accountId) }
        // A snapshot only draws what is stored; syncing from it would spend the account's Gmail quota a second time.
        if !google.googleAccounts.isEmpty, !args.contains("-snapshot") { google.start() }
        // Presented once the window is on screen; a sheet asked for before that keeps the window from opening.
        pendingOnboarding = (google.googleAccounts.isEmpty && !UserDefaults.standard.bool(forKey: "onboardingDone")
            && !args.contains("-snapshot") && !args.contains("-snapshotSettings")) || args.contains("-onboarding")
        Snapshot.scheduleIfAsked(self)
        briefIfNeeded()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.wake()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        if args.contains("-incoming") { box = .queue; simulateIncoming() }
        if args.contains("-compose") { newMessage(to: "Radka Lípová <radka@lipa-a-syn.example>", subject: "Harmonogram e-shopu") }
        if let s = value("-select"), let e = calendar.events.first(where: { $0.title.hasPrefix(s) }), let id = e.id { calendar.selected = "e\(id)" }
        // -thread <subject start> selects a conversation; with -confirm its proposal is confirmed after a moment
        // and the conversation is selected again, to see what the confirmation left behind.
        if let t = value("-thread"), let row = rows.first(where: { $0.subject.hasPrefix(t) }) {
            selection = row.id
            // With -archive, on the demo data only: it and the conversation that takes its place are archived,
            // to see where the selection lands and how the notices stack.
            if args.contains("-archive"), args.contains("-demo") {
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    archive(row.id)
                    if let next = selection { archive(next) }
                }
            }
            if args.contains("-confirm") {
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    confirm(row.id)
                    try? await Task.sleep(for: .seconds(1.5))
                    selection = row.id
                }
            }
        }
    }

    var filter: ThreadFilter {
        switch box {
        case .queue: ThreadFilter(accountId: accountId, queue: true)
        case .state(let s): ThreadFilter(accountId: accountId, state: s)
        case .topic(let t): ThreadFilter(accountId: accountId, topic: t)
        case .category(let c): ThreadFilter(accountId: accountId, category: c)
        case .trash: ThreadFilter(accountId: accountId, trashed: true)
        case .snoozed: ThreadFilter(accountId: accountId, snoozed: true)
        case .all, .drafts: ThreadFilter(accountId: accountId)
        }
    }
    var account: Account? { accounts.first { $0.id == accountId } }
    /// Calendar that a new event goes to unless something says otherwise.
    var defaultAccount: Int64 { accountId ?? accounts.first?.id ?? 0 }
    var waiting: Int { counts[.me] ?? 0 }
    var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }
    var isDemo: Bool { !accounts.isEmpty && accounts.allSatisfy { $0.kind == "demo" } }
    var rules: String {
        get { (try? String(contentsOf: rulesURL, encoding: .utf8)) ?? "" }
        set { try? newValue.write(to: rulesURL, atomically: true, encoding: .utf8) }
    }

    /// What Claude cost today and this month, for the sidebar. Demo answers are free and not counted.
    var spentToday = 0.0
    var spentMonth = 0.0

    func refreshSpend() {
        let today = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        spentToday = (try? store.usage(from: today, to: Usage.far).cost) ?? 0
        spentMonth = (try? store.usage(from: Usage.monthStart(), to: Usage.far).cost) ?? 0
    }

    /// `fallback`: the conversation to show when the shown one is no longer in the list; else the first one.
    func reload(selectFirst: Bool = false, fallback: Int64? = nil) {
        do {
            accounts = try store.accounts()
            calendar.accounts = accounts
            calendar.reload()
            counts = try store.stateCounts(accountId: accountId)
            unreadByCategory = try store.unreadByCategory(accountId: accountId)
            queue = try store.queueCounts(accountId: accountId)
            snoozedCount = try store.snoozedCount(accountId: accountId)
            badges = [:]
            for a in accounts { if let id = a.id { badges[id] = try store.stateCounts(accountId: id)[.me] ?? 0 } }
            topics = try store.topics(accountId: accountId).map { Topic(name: $0.name, open: $0.open) }
            pending = try store.pendingTriageCount()
            refreshSpend()
            drafts = try store.drafts(accountId: accountId)
            waitingSubjects = Set(try store.threads(ThreadFilter(state: .me), limit: 200).map(\.subject))
            rows = isSearching ? try store.search(search, accountId: accountId) : try store.threads(filter, limit: 80)
            if !picked.isEmpty { picked.formIntersection(rows.map(\.id)); if picked.count < 2 { picked = [] } }
            if selectFirst || selection == nil || !rows.contains(where: { $0.id == selection }) {
                selection = (selectFirst ? nil : fallback).flatMap { id in rows.contains { $0.id == id } ? id : nil } ?? rows.first?.id
            }
            loadDetail()
            if view == .today { loadToday() }
        } catch { notice = "Chyba databáze: \(error)" }
    }

    /// Called when the last visible row appears: fetches the next page.
    func loadMore() {
        guard !isSearching, let last = rows.last, rows.count % 80 == 0 else { return }
        if let more = try? store.threads(filter, after: ThreadCursor(after: last), limit: 80) { rows += more }
    }

    func loadDetail() {
        guard let id = selection, let row = try? store.thread(id) else { detail = nil; return }
        let triage = try? store.triage(forThread: id)
        if detail?.row.id != id || detail?.triage != triage { draft = triage?.proposalValue?.draft ?? "" }
        detail = Detail(row: row, triage: triage, messages: (try? store.messages(inThread: id)) ?? [],
                        addedEvents: (try? store.events(forThread: id)) ?? [], reminderDue: try? store.replyReminder(threadId: id))
        // Spam is never offered a way out: answering it tells its sender that the address is read.
        if row.category != .spam, !row.trashed { detail?.unsubscribe = try? store.unsubscribeOffer(forThread: id) }
        detail?.invite = inviteCard(forThread: id, accountId: row.accountId)
        scanIfNeeded(id)
    }

    /// Moves the selection in the list with the arrow keys.
    func move(_ delta: Int) {
        guard let i = rows.firstIndex(where: { $0.id == selection }) else { if let id = rows.first?.id { point(id) }; return }
        point(rows[max(0, min(rows.count - 1, i + delta))].id)
    }

    /// The arrows show the conversation they land on. In the table nothing is shown, so the line is only marked
    /// and stays unread.
    private func point(_ id: Int64) {
        guard detailClosed else { show(id); return }
        picked = []
        selection = id
    }

    /// Opens the conversation from the table: the pane comes back and the list returns to its column.
    func open(_ id: Int64) {
        detailClosed = false
        show(id)
    }

    /// A click in the list. Alone it shows the conversation; with ⌘ it adds it to the picked ones or takes it out,
    /// with ⇧ it picks everything from the shown one to this one, in the order the list shows them.
    func click(_ id: Int64, order: [Int64]) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor = selection, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) {
            let range = Set(order[min(a, b)...max(a, b)])
            picked = range.count > 1 ? range : []
        } else if flags.contains(.command) {
            var set = picked.isEmpty ? Set(selection.map { [$0] } ?? []) : picked
            if set.contains(id) { set.remove(id) } else { set.insert(id) }
            if set.count > 1 {
                picked = set
            } else {
                picked = []
                if let only = set.first, only != selection { show(only) }
            }
        } else {
            open(id)
        }
    }

    /// Whether Claude sorted any of these, so "Vyřídím sám" has something to close.
    func triaged(_ ids: [Int64]) -> Bool { ids.contains { (try? store.triage(forThread: $0)) != nil } }

    /// What the bar and the keys act on: the picked conversations, or the one shown.
    var selectedIds: [Int64] { picked.count > 1 ? rows.map(\.id).filter(picked.contains) : selection.map { [$0] } ?? [] }
    func isPicked(_ id: Int64) -> Bool { picked.count > 1 ? picked.contains(id) : selection == id }

    /// The owner picked a conversation: show it and mark it read, here and in Gmail.
    /// The automatic pick after a reload or an archive does not count, so nothing turns read unseen.
    func show(_ id: Int64) {
        picked = []
        selection = id
        if let row = try? store.thread(id), row.unreadCount > 0 { setRead(id, true) }
    }

    /// The user confirmed Claude's proposal for this thread.
    func confirm(_ threadId: Int64, events chosen: [ProposedEvent]? = nil) {
        guard let record = try? store.triage(forThread: threadId), record.actedAt == nil, let proposal = record.proposalValue else { return }
        if proposal.kind == .calendar, let events = chosen ?? proposal.events, !events.isEmpty {
            addToCalendar(threadId, events, record: record)
            return
        }
        let next = proposal.after ?? (proposal.kind == .remind ? .them : .done)
        let chip: String? = next == .them ? (proposal.kind == .remind ? "Připomenuto dnes" : "Odesláno dnes") : nil
        let text = detail?.row.id == threadId ? draft : (proposal.draft ?? "")
        let row = try? store.thread(threadId)
        let isGoogle = row.map { r in accounts.first { $0.id == r.accountId }?.kind == "gmail" } ?? false
        let about = named([threadId])
        advance(from: threadId) { try store.markActed(threadId: threadId, newState: next, chip: chip) }
        if isGoogle, (proposal.kind == .reply || proposal.kind == .remind), !text.isEmpty, let row,
           let sender = try? store.lastSender(threadId) {
            let to = sender.name.isEmpty ? sender.address : "\(sender.name) <\(sender.address)>"
            let subject = row.subject.lowercased().hasPrefix("re:") ? row.subject : "Re: \(row.subject)"
            sendLater(accountId: row.accountId, to: [to], cc: [], subject: subject, body: text, replyTo: threadId,
                      what: "Odpověď pro \(sender.name.isEmpty ? sender.address : sender.name)",
                      revert: { [store] in try? store.saveTriage(record) })
            return
        }
        undo = Undo(message: isGoogle ? "\(proposal.label): hotovo" : "\(proposal.label): zaznamenáno, ukázkový účet nic neodesílá",
                    revert: { [store] in try? store.saveTriage(record) }, threadId: threadId, detail: about)
    }

    /// How long a message waits before it leaves, so "Vrátit" can still take it back.
    static let sendDelay = 10

    /// Sends after `sendDelay` seconds; until then the bar offers "Vrátit". A failure puts things back and says why.
    private func sendLater(accountId: Int64, to: [String], cc: [String], subject: String, body: String, replyTo: Int64?,
                           what: String, remindDays: Int? = nil, revert: @escaping @MainActor () -> Void, onSent: (@MainActor () -> Void)? = nil) {
        // Only the newest message can be taken back; the one before it leaves now.
        sendWaitingNow()
        let deliver: @MainActor () async -> Void = { [weak self] in
            guard let self else { return }
            do {
                let thread = try await self.google.send(accountId: accountId, to: to, cc: cc, subject: subject, body: body, replyTo: replyTo)
                if let remindDays {
                    let now = Int64(Date().timeIntervalSince1970)
                    try? self.store.setReplyReminder(accountId: accountId, providerThreadId: thread, dueAt: now + Int64(remindDays) * 86_400, sentAt: now)
                }
                onSent?()
                // A newer message may be counting down by now; its "Vrátit" stays.
                if self.waitingSend == nil { self.undo = Undo(message: "\(what): odesláno.", key: "send") }
            } catch {
                revert()
                self.undo = Undo(message: "\(what) se neodeslala: \(error.localizedDescription)", key: "send", life: 15)
            }
            self.reload()
        }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.sendDelay))
            guard let self, !Task.isCancelled else { return }
            self.waitingSend = nil
            // From here it cannot be taken back, and the notice says so.
            self.undo = Undo(message: "\(what): odesílám…", key: "send", life: 60)
            await deliver()
        }
        waitingSend = (timer, deliver)
        undo = Undo(message: "\(what) odejde za \(Self.sendDelay) s.", revert: { [weak self] in
            timer.cancel()
            self?.waitingSend = nil
            revert()
        }, threadId: replyTo, key: "send", life: 60)
    }

    /// Sends the message that is still counting down, without waiting for the rest of its delay.
    @discardableResult
    func sendWaitingNow() -> Task<Void, Never>? {
        guard let waiting = waitingSend else { return nil }
        waitingSend = nil
        waiting.timer.cancel()
        return Task { await waiting.deliver() }
    }

    /// After Gmail or Google Calendar brought changes. New mail goes to Claude on its own; a big first backlog waits for a click.
    private func afterSync(initial: Bool) {
        reload()
        if let id = selection { _ = id; loadDetail() }
        guard Keychain.apiKey != nil, !isTriaging else { return }
        let pending = queue["pending"] ?? 0
        if pending > 0, pending <= 30 { runTriage() }
        else if pending > 30 { notice = "Ke třídění čeká \(pending) konverzací. Spustíš to tlačítkem Roztřídit." }
    }

    /// Writes the chosen events to the local calendar, files the thread, and says exactly what was added.
    private func addToCalendar(_ threadId: Int64, _ events: [ProposedEvent], record: TriageRecord) {
        guard let row = try? store.thread(threadId) else { return }
        var added: [CalendarEvent] = []
        advance(from: threadId) {
            for e in events {
                guard let span = e.interval() else { continue }
                let notes = [e.note, e.guessed ? "Čas odhadl Claude, zkontroluj ho." : ""].filter { !$0.isEmpty }.joined(separator: "\n")
                added.append(try store.saveEvent(CalendarEvent(accountId: row.accountId, title: e.title, start: span.start, end: span.end,
                                                               location: e.location, notes: notes, threadId: threadId)))
            }
            try store.markActed(threadId: threadId, newState: .done)
        }
        calendar.reload()
        google.pushCalendar(row.accountId)
        let names = added.map { "\($0.title) \(Self.shortDate($0.start))" }.joined(separator: ", ")
        undo = Undo(message: added.count == 1 ? "Přidáno do kalendáře: \(names)" : "Přidány \(added.count) události: \(names)",
                    revert: { [store, calendar] in
                        for e in added { if let id = e.id { try? store.deleteEvent(id) } }
                        try? store.saveTriage(record)
                        calendar.reload()
                    },
                    threadId: threadId,
                    follow: added.first.map { first in ("Ukázat", { @MainActor [weak self] in self?.openEvent(first) }) })
    }

    static func shortDate(_ ts: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(ts)).formatted(Date.FormatStyle(locale: Theme.cs).day().month(.defaultDigits).hour().minute())
    }

    /// Confirms the proposal of the waiting thread with this subject. Used from the calendar.
    func confirmThread(subject: String) {
        guard let row = (try? store.threads(ThreadFilter(state: .me), limit: 200))?.first(where: { $0.subject == subject }) else { return }
        confirm(row.id)
    }

    /// The user will handle it themselves.
    func dismiss(_ threadId: Int64) { dismiss([threadId]) }
    func dismiss(_ ids: [Int64]) {
        let records = ids.compactMap { try? store.triage(forThread: $0) }
        guard !records.isEmpty else { return }
        let detail = named(records.map(\.threadId))
        advance(from: records.map(\.threadId)) { for r in records { try store.markActed(threadId: r.threadId, newState: .done) } }
        undo = Undo(message: counted("Označeno jako vyřízené", records.count),
                    revert: { [store] in for r in records { try? store.saveTriage(r) } }, threadId: records[0].threadId, detail: detail)
    }

    /// Adds a notice to the stack and closes it after its time: longer when it offers to take something back.
    func show(_ toast: Undo) {
        if let key = toast.key { toasts.removeAll { $0.key == key } }
        toasts.append(toast)
        if toasts.count > 4 { toasts.removeFirst(toasts.count - 4) }
        // A notice that offers a next step stays longest, one that only says what happened the shortest.
        let id = toast.id, life = toast.life ?? (toast.follow != nil ? 12 : toast.revert == nil ? 5 : 8)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(life))
            while self?.hoveredToast == id { try? await Task.sleep(for: .seconds(1)) }
            self?.closeToast(id)
        }
    }

    func closeToast(_ id: UUID) {
        toasts.removeAll { $0.id == id }
        if hoveredToast == id { hoveredToast = nil }
    }

    /// Takes back the newest change that can be taken back.
    func undoLast() {
        if let toast = toasts.last(where: { $0.revert != nil }) { revertToast(toast.id) }
    }

    func revertToast(_ id: UUID) {
        guard let u = toasts.first(where: { $0.id == id }) else { return }
        closeToast(id)
        u.revert?()
        reload()
        if let id = u.threadId, rows.contains(where: { $0.id == id }) { selection = id }
    }

    /// "Radka Lípová: Přístupy do Shoptetu" for one conversation, the titles in a row for several.
    func named(_ ids: [Int64]) -> String? {
        let found = ids.compactMap { id in rows.first { $0.id == id } ?? (try? store.thread(id)) }
        guard let first = found.first else { return nil }
        guard found.count == 1 else { return found.map(\.title).joined(separator: ", ") }
        let who = first.participants.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return who.isEmpty ? first.title : "\(who): \(first.title)"
    }

    // MARK: Acting on a thread

    /// Runs a change and offers to take it back: the thread's place and Claude's result are restored together.
    /// The same change in Gmail, and how to take it back there.
    typealias Remote = (forward: @Sendable (GmailAPI, String) async throws -> Void, back: @Sendable (GmailAPI, String) async throws -> Void)

    private func change(_ threadId: Int64, _ message: String, remote: Remote? = nil, _ body: () throws -> Void) {
        change([threadId], message, remote: remote) { _ in try body() }
    }

    /// Applies one change to each conversation, mirrors it to Gmail, and offers one "Vrátit" for all of them.
    func change(_ ids: [Int64], _ message: String, remote: Remote? = nil, _ body: (Int64) throws -> Void) {
        guard let first = ids.first else { return }
        let saved = ids.map { id in (id: id, snapshot: try? store.snapshot(id), record: try? store.triage(forThread: id)) }
        let detail = named(ids)
        advance(from: ids) { for id in ids { try body(id) } }
        if let remote { for id in ids { google.onThread(id, remote.forward) } }
        undo = Undo(message: counted(message, ids.count), revert: { [store, google] in
            for item in saved {
                if let record = item.record { try? store.saveTriage(record) }
                if let snapshot = item.snapshot { try? store.restore(snapshot) }
                if let remote { google.onThread(item.id, remote.back) }
            }
        }, threadId: first, detail: detail)
    }

    /// "Archivováno", or "Archivováno: 3 konverzace" when it was more than one.
    private func counted(_ message: String, _ n: Int) -> String {
        n > 1 ? "\(message): \(plural(n, "konverzace", "konverzace", "konverzací"))" : message
    }

    /// What an action on this conversation applies to: all the picked ones when it is among them, else just this one.
    func targets(_ id: Int64) -> [Int64] {
        picked.count > 1 && picked.contains(id) ? rows.map(\.id).filter(picked.contains) : [id]
    }

    func archive(_ id: Int64) { archive([id]) }
    func archive(_ ids: [Int64]) {
        change(ids, "Archivováno", remote: ({ try await $0.modifyThread($1, remove: ["INBOX"]) }, { try await $0.modifyThread($1, add: ["INBOX"]) })) {
            try store.archive($0)
        }
    }
    func trash(_ ids: [Int64]) {
        change(ids, "Přesunuto do koše", remote: ({ try await $0.trashThread($1) }, { try await $0.untrashThread($1) })) { try store.setTrashed($0, true) }
    }
    /// Asks first, unless the owner ticked "Neptat se znovu".
    func askTrash(_ ids: [Int64]) {
        if UserDefaults.standard.bool(forKey: "skipTrashConfirm") { trash(ids) } else { confirmTrash = ids }
    }
    func restoreFromTrash(_ id: Int64) { restoreFromTrash([id]) }
    func restoreFromTrash(_ ids: [Int64]) {
        change(ids, "Vráceno z koše", remote: ({ try await $0.untrashThread($1) }, { try await $0.trashThread($1) })) { try store.setTrashed($0, false) }
    }

    func setRead(_ id: Int64, _ read: Bool) { setRead([id], read) }
    func setRead(_ ids: [Int64], _ read: Bool) {
        for id in ids {
            try? store.setRead(id, read)
            google.onThread(id) { api, thread in
                try await api.modifyThread(thread, add: read ? [] : ["UNREAD"], remove: read ? ["UNREAD"] : [])
            }
        }
        reload()
    }

    /// The owner moved a thread to another state. When Claude chose differently, it learns from it.
    func move(_ id: Int64, to state: ThreadState) { move([id], to: state) }
    func move(_ ids: [Int64], to state: ThreadState) {
        for id in ids { learn(id, state: state, category: nil) }
        change(ids, "Přesunuto: \(state.title)") { try store.setState($0, state) }
    }

    /// The owner filed a thread under a kind of mail. Spam and newsletters apply to the sender's future mail too.
    func file(_ ids: [Int64], as category: MailCategory, wholeSender: Bool? = nil) {
        guard ids.count > 1 else { if let id = ids.first { file(id, as: category, wholeSender: wholeSender) }; return }
        for id in ids { learn(id, state: nil, category: category) }
        let remember = wholeSender ?? (category == .spam || category == .newsletter)
        let senders = remember ? Dictionary(ids.compactMap { id in (try? store.lastSender(id)).map { (id, $0.address) } }, uniquingKeysWith: { a, _ in a }) : [:]
        let fromSpam = Set(ids.filter { (try? store.thread($0))?.category == .spam })
        change(ids, "Přesunuto: \(category.title)") { id in
            try store.setCategory(id, category, byUser: true)
            if let address = senders[id] { try store.setSenderRule(address, category) }
        }
        for id in ids {
            if category == .spam { google.onThread(id) { try await $0.modifyThread($1, add: ["SPAM"], remove: ["INBOX"]) } }
            else if fromSpam.contains(id) { google.onThread(id) { try await $0.modifyThread($1, add: ["INBOX"], remove: ["SPAM"]) } }
        }
    }

    func file(_ id: Int64, as category: MailCategory, wholeSender: Bool? = nil) {
        learn(id, state: nil, category: category)
        let sender = try? store.lastSender(id)
        let remember = wholeSender ?? (category == .spam || category == .newsletter)
        let wasSpam = (try? store.thread(id))?.category == .spam
        let remote: Remote? = category == .spam
            ? ({ try await $0.modifyThread($1, add: ["SPAM"], remove: ["INBOX"]) }, { try await $0.modifyThread($1, add: ["INBOX"], remove: ["SPAM"]) })
            : wasSpam ? ({ try await $0.modifyThread($1, add: ["INBOX"], remove: ["SPAM"]) }, { try await $0.modifyThread($1, add: ["SPAM"], remove: ["INBOX"]) }) : nil
        change(id, remember && sender != nil ? "\(category.title): i další pošta od \(sender!.name.isEmpty ? sender!.address : sender!.name)" : "Přesunuto: \(category.title)", remote: remote) {
            try store.setCategory(id, category, byUser: true)
            if remember, let sender { try store.setSenderRule(sender.address, category) }
        }
    }

    /// Saves a correction from the feedback sheet and applies it.
    func correct(_ id: Int64, state: ThreadState, category: MailCategory, note: String, wholeSender: Bool) {
        feedbackFor = nil
        learn(id, state: state, category: category, note: note, force: true)
        let sender = try? store.lastSender(id)
        change(id, "Díky, Claude si to zapamatuje") {
            try store.setState(id, state)
            try store.setCategory(id, category, byUser: true)
            if wholeSender, let sender { try store.setSenderRule(sender.address, category) }
        }
    }

    /// Records what the owner changed against what Claude had chosen.
    private func learn(_ id: Int64, state: ThreadState?, category: MailCategory?, note: String = "", force: Bool = false) {
        guard let row = try? store.thread(id) else { return }
        let ai = try? store.triage(forThread: id)
        let aiState = ai?.state.rawValue, aiCategory = ai?.category
        let stateChanged = state.map { $0.rawValue != aiState } ?? false
        let categoryChanged = category.map { $0.rawValue != aiCategory } ?? false
        guard ai != nil, force || stateChanged || categoryChanged else { return }
        let sender = (try? store.lastSender(id)).map { $0.name.isEmpty ? $0.address : "\($0.name) <\($0.address)>" } ?? row.participants
        _ = try? store.addFeedback(Feedback(threadId: id, sender: sender, subject: row.subject, aiState: aiState, aiCategory: aiCategory,
                                            userState: stateChanged || force ? state?.rawValue : nil,
                                            userCategory: categoryChanged || force ? category?.rawValue : nil, note: note))
    }

    private func advance(from threadId: Int64, _ change: () throws -> Void) { advance(from: [threadId], change) }

    /// Makes the change and, when the shown conversation left the list, shows the one that took its place.
    private func advance(from ids: [Int64], _ change: () throws -> Void) {
        // The next one down takes the place of the shown conversation, so the owner stays where they were in the list;
        // at the end of the list it is the one above.
        var next: Int64?
        if let shown = selection, ids.contains(shown), let index = rows.firstIndex(where: { $0.id == shown }) {
            next = rows[index...].first { !ids.contains($0.id) }?.id ?? rows[..<index].last { !ids.contains($0.id) }?.id
        }
        do { try change() } catch { notice = "Chyba: \(error)"; return }
        picked = []
        reload(fallback: next)
    }

    // MARK: Writing mail

    /// Opens a new message with the account's signature already in place.
    func newMessage(to recipients: String = "", subject: String = "") {
        let account = defaultAccount
        let signature = (try? store.signature(accountId: account)) ?? ""
        composing = Draft(accountId: account, recipients: recipients, subject: subject, body: signature.isEmpty ? "" : "\n\n\(signature)")
    }

    func reply(_ id: Int64, all: Bool = false) {
        guard let row = try? store.thread(id), let account = accounts.first(where: { $0.id == row.accountId }) else { return }
        let messages = (try? store.messages(inThread: id)) ?? []
        let me = account.email.lowercased()
        let last = messages.last { !$0.isSent } ?? messages.last
        var to: [String] = []
        if let last {
            if last.isSent { to = last.recipients.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            else { to = [last.fromName.isEmpty ? last.fromAddr : "\(last.fromName) <\(last.fromAddr)>"] }
        }
        var cc: [String] = []
        if all, let last {
            cc = last.recipients.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.lowercased().contains(me) && !to.contains($0) && !$0.isEmpty }
        }
        let subject = row.subject.lowercased().hasPrefix("re:") ? row.subject : "Re: \(row.subject)"
        open(Draft(accountId: account.id ?? defaultAccount, recipients: to.joined(separator: ", "), cc: cc.joined(separator: ", "),
                   subject: subject, replyToThreadId: id), quoting: last)
    }

    func forward(_ id: Int64) {
        guard let row = try? store.thread(id) else { return }
        let last = ((try? store.messages(inThread: id)) ?? []).last
        open(Draft(accountId: row.accountId, subject: row.subject.lowercased().hasPrefix("fwd:") ? row.subject : "Fwd: \(row.subject)"), quoting: last)
    }

    /// Opens a reply or forward with the signature and the quoted message below it.
    private func open(_ base: Draft, quoting message: MessageRow?) {
        var d = base
        let signature = (try? store.signature(accountId: d.accountId)) ?? ""
        var body = "\n\n" + (signature.isEmpty ? "" : "\(signature)\n\n")
        if let m = message {
            let when = Date(timeIntervalSince1970: TimeInterval(m.date)).formatted(Date.FormatStyle(date: .long, time: .shortened, locale: Theme.cs))
            body += "Dne \(when) \(m.fromName.isEmpty ? m.fromAddr : m.fromName) napsal(a):\n"
            body += (m.text ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        }
        d.body = body
        composing = d
    }

    /// Closes the compose sheet. A draft with nothing in it is not kept.
    func closeComposer(_ draft: Draft, send: Bool = false, discard: Bool = false) {
        composing = nil
        if discard || (draft.isBlank && !send) {
            if let id = draft.id { try? store.deleteDraft(id) }
        } else {
            var d = draft
            if send { d.state = "queued" }
            let saved = try? store.saveDraft(d)
            if send, accounts.first(where: { $0.id == d.accountId })?.kind == "gmail", let saved {
                let to = Address.list(d.recipients), cc = Address.list(d.cc)
                sendLater(accountId: d.accountId, to: to, cc: cc, subject: d.subject, body: d.body, replyTo: d.replyToThreadId,
                          what: "Zpráva pro \(to.first.map { Address.parse($0).name.isEmpty ? Address.parse($0).address : Address.parse($0).name } ?? "?")",
                          remindDays: d.remindDays,
                          // Taken back, the message opens again as the draft it was.
                          revert: { [weak self, store] in
                              var back = saved
                              back.state = "draft"
                              self?.composing = (try? store.saveDraft(back)) ?? back
                          },
                          onSent: { [store] in if let id = saved.id { try? store.deleteDraft(id) } })
            } else if send {
                undo = Undo(message: "Zpráva čeká v Konceptech. Ukázkový účet nic neodesílá.")
            }
        }
        reload()
    }

    /// Sends queued conversations to Claude. Sample mail without an API key goes through a scripted
    /// stand-in, so the way through the queue can be seen; its results say they did not come from Claude.
    func runTriage() {
        guard !isTriaging else { return }
        var settings = TriageSettings()
        settings.model = triageModel
        settings.draftModel = draftModel
        settings.userRules = rules
        settings.corrections = TriageEngine.correctionLines((try? store.corrections(limit: 40)) ?? [])
        var client: ClaudeClient
        if let key = Keychain.apiKey {
            client = ClaudeClient.metered(key: key, purpose: "triage", store: store)
        } else if isDemo {
            client = ClaudeClient(apiKey: "demo")
            client.transport = DemoTransport()
            settings.draftModel = nil   // the scripted answers carry their drafts
            settings.parallel = 1
        } else {
            notice = "Chybí klíč Claude API. Zadej ho v Nastavení."
            return
        }
        let engine = TriageEngine(store: store, client: client, settings: settings)
        isTriaging = true
        notice = ""
        // Refreshes the lists while Claude works, so each conversation is seen moving through the queue.
        Task {
            while isTriaging {
                try? await Task.sleep(for: .milliseconds(400))
                reload()
            }
        }
        Task {
            var total = TriageEngine.RunSummary()
            while true {
                let s = await engine.runPending(limit: 20)
                if s == .init() { break }
                total.saved += s.saved; total.unchanged += s.unchanged; total.failed += s.failed
                reload()
                if s.saved == 0 && s.unchanged == 0 { break }   // nothing is getting through, stop spending
            }
            isTriaging = false
            notice = total.failed > 0 ? "Roztříděno \(total.saved), nepovedlo se \(total.failed)." : ""
            reload()
        }
    }

    /// Drops a few new sample messages into the inbox and lets them go through triage.
    func simulateIncoming() {
        guard let studio = accounts.first(where: { $0.kind == "demo" && $0.name == "Studio" })?.id else { return }
        let now = Int64(Date().timeIntervalSince1970)
        let stamp = String(now)
        let mail: [(String, String, String, String)] = [
            ("Tomáš Beran", "tomas@beran-marketing.example", "Analytics na novém e-shopu",
             "Dobrý den,\npotřebuju do pátku přístup do Google Analytics nového e-shopu, jinak nestihnu nastavit prosincové kampaně.\nDíky, Tomáš Beran"),
            ("Rohlík.cz", "objednavky@rohlik.example", "Objednávka doručena",
             "Vaše objednávka č. 48213 byla doručena. Děkujeme za nákup."),
            ("Petr Hruška", "petr.hruska@stavby-hruska.example", "Posun prezentace",
             "Dobrý den,\nmůžeme dnešní prezentaci posunout na 15:00? Jana se zdrží na stavbě.\n\nIng. Petr Hruška\njednatel, Stavby Hruška s.r.o.\n+420 123 112 445"),
        ]
        _ = try? store.ingest(mail.enumerated().map { i, m in
            IncomingMessage(accountId: studio, providerId: "in-\(stamp)-\(i)", providerThreadId: "in-\(stamp)-\(i)", date: now - Int64(i),
                            fromName: m.0, fromAddr: m.1, recipients: ["michal@studio.example"], subject: m.2,
                            snippet: String(m.3.replacingOccurrences(of: "\n", with: " ").prefix(120)), bodyText: m.3, flags: [.unread])
        }, triageSince: 0)
        reload()
        runTriage()
    }

    func retryTriage(_ id: Int64) {
        try? store.enqueueTriage(id)
        reload()
        runTriage()
    }

    // MARK: People

    /// Loads what the local data says about the sender of the selected conversation, off the main thread.
    func loadContact() async {
        guard let id = selection else { contact = nil; return }
        let store = store
        let profile = await Task.detached { () -> ContactProfile? in
            guard let sender = try? store.lastSender(id) else { return nil }
            return try? store.contactProfile(sender.address)
        }.value
        guard selection == id else { return }
        contact = profile
        if let p = profile, p.note == nil, Keychain.apiKey != nil { summarize(p) }
    }

    /// Asks Claude for a short note about the person, from the latest mail with them.
    func summarize(_ person: ContactProfile) {
        guard summarizing == nil, let key = Keychain.apiKey else { return }
        var summarizer = PersonSummarizer(client: ClaudeClient.metered(key: key, purpose: "person", store: store))
        summarizer.model = assistModel
        let messages = (try? store.personMessages(person.email)) ?? []
        summarizing = person.email
        Task {
            defer { summarizing = nil }
            do {
                let (out, model) = try await summarizer.summarize(name: person.name, address: person.email, messages: messages)
                try store.saveContactNote(ContactNote(address: person.email, summary: out.summary, facts: out.facts, messageCount: person.received, model: model,
                                                      company: out.company, role: out.role, formality: out.formality,
                                                      sentiment: out.sentiment, sentimentNote: out.sentimentNote))
                if contact?.email == person.email { await loadContact() }
            } catch {
                notice = "Shrnutí se nepovedlo: \(error)"
            }
        }
    }

    /// Opens a conversation from somewhere else (the contact panel).
    func openThread(_ id: Int64) {
        view = .mail
        search = ""
        box = .all
        open(id)
    }

    func openEvent(_ event: CalendarEvent) {
        view = .calendar
        calendar.show(Date(timeIntervalSince1970: TimeInterval(event.start)))
        if let id = event.id { calendar.selected = "e\(id)" }
    }

    func loadDemo() {
        do { try Demo.reset(store); reload(selectFirst: true) }
        catch { notice = "Ukázková data se nepodařilo načíst: \(error)" }
    }
}
