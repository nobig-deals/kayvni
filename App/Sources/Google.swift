import AppKit
import os
import NodCore
import NodSync
import SwiftUI

/// Google accounts in the app: sign-in, the regular sync of mail and calendars, and sending changes back.
/// Mail is checked every minute and calendars every five; local changes go out right away.
@MainActor @Observable
final class GoogleService {
    private let store: Store
    /// Called after a sync brought something new, so the windows reload.
    var onChange: (@MainActor (_ initial: Bool) -> Void)?
    /// Called as a long first read stores each batch, so the lists fill while it runs.
    var onProgress: (@MainActor () -> Void)?
    /// When each account's calendars last came in.
    var calendarSync: [Int64: Date] = [:]

    private(set) var config: GoogleClientConfig?
    var signingIn = false
    /// First read of a mailbox: messages done and total, per account.
    var progress: [Int64: GmailSync.Progress] = [:]
    var lastSync: [Int64: Date] = [:]
    var errors: [Int64: String] = [:]
    /// Accounts whose project still has the Gmail or Calendar API off, with the page that turns them on.
    var apisOff: [Int64: URL] = [:]
    private var sessions: [Int64: GoogleSession] = [:]
    private var syncing: Set<Int64> = []
    private var loop: Task<Void, Never>?

    init(store: Store) {
        self.store = store
        config = Keychain.get("google-client").flatMap { try? JSONDecoder().decode(GoogleClientConfig.self, from: Data($0.utf8)) }
    }

    // MARK: Setup

    /// Reads the OAuth client file downloaded from Google Cloud Console and keeps it in the Keychain.
    /// It is the client for the next sign-in; each account keeps the client it signed in with.
    func importClient(_ url: URL) throws {
        let config = try GoogleClientConfig(downloaded: Data(contentsOf: url))
        Keychain.set("google-client", String(decoding: try JSONEncoder().encode(config), as: UTF8.self))
        self.config = config
    }

    /// The client an account signed in with. A client made in Google's Personal mode works only for the
    /// account that made it, so each account can have its own; accounts from before fall back to the shared one.
    private func client(for email: String) -> GoogleClientConfig? {
        Keychain.get("google-client:\(email.lowercased())").flatMap { try? JSONDecoder().decode(GoogleClientConfig.self, from: Data($0.utf8)) } ?? config
    }

    /// Signs in in the browser and adds the account, or renews the sign-in of one already added.
    /// The hint preselects that address in Google's account picker.
    func signIn(hint: String? = nil) async throws -> Account {
        guard let config else { throw GoogleError.auth("Nejdřív načti soubor, který ti Google stáhl.") }
        signingIn = true
        defer { signingIn = false }
        let grant = try await GoogleOAuth.authorize(config: config, loginHint: hint) { url in
            Task { @MainActor in NSWorkspace.shared.open(url) }
        }
        guard !grant.email.isEmpty else { throw GoogleError.auth("Google neřekl, kdo se přihlásil.") }
        Keychain.set("google:\(grant.email.lowercased())", grant.refreshToken)
        Keychain.set("google-client:\(grant.email.lowercased())", String(decoding: try JSONEncoder().encode(config), as: UTF8.self))
        let existing = try store.accounts().first { $0.kind == "gmail" && $0.email.caseInsensitiveCompare(grant.email) == .orderedSame }
        let account: Account
        if let existing {
            account = existing
        } else {
            let palette = ["#2F6FED", "#9A5BD0", "#2E9D6A", "#D9730D", "#C2410C", "#0E7490"]
            let used = try store.accounts().filter { $0.kind != "demo" }.count
            let domain = grant.email.split(separator: "@").last.map(String.init) ?? "Google"
            account = try store.addAccount(Account(kind: "gmail", email: grant.email, name: domain == "gmail.com" ? "Gmail" : domain,
                                                   color: palette[used % palette.count]))
        }
        let id = account.id!
        sessions[id] = GoogleSession(config: config, refreshToken: grant.refreshToken, accessToken: grant.accessToken, expiresAt: grant.expiresAt)
        errors[id] = nil
        await check(account)
        return account
    }

    /// Reads the signature and calendars of a freshly signed-in account. A project with the Gmail or Calendar
    /// API off fails here first, so the onboarding can offer to turn them on.
    func check(_ account: Account) async {
        guard let id = account.id else { return }
        do {
            try await prepare(account)
            apisOff[id] = nil
            if errors[id] != nil { errors[id] = nil }
        } catch {
            note(error, for: account)
        }
    }

    /// Keeps a sync error for the account, in words that say what to do.
    private func note(_ error: Error, for account: Account) {
        guard let id = account.id else { return }
        if let google = error as? GoogleError, google.isAPIDisabled, let client = client(for: account.email) {
            apisOff[id] = client.enableAPIs
            errors[id] = "V Google Cloud je ještě vypnutý Gmail nebo Kalendář. Zapni je a Kayvni to za minutu zkusí znovu."
        } else {
            errors[id] = error.localizedDescription
        }
    }

    /// First things after sign-in: the Gmail signature and which calendars to show.
    private func prepare(_ account: Account) async throws {
        guard let id = account.id, let session = session(for: account) else { return }
        if (try? store.signature(accountId: id))?.isEmpty ?? true,
           let primary = try await GmailAPI(session: session).sendAs().first(where: { $0.isPrimary == true }),
           let html = primary.signature, !html.isEmpty {
            try store.setSignature(HTMLText.plain(html), accountId: id)
        }
        let calendars = try await GoogleCalendarAPI(session: session).calendars()
        cachedCalendars[id] = calendars
        if chosenCalendars(id) == nil {
            setChosenCalendars(calendars.filter { $0.primary == true }.map(\.id), for: id)
        }
    }

    func session(for account: Account) -> GoogleSession? {
        guard let id = account.id else { return nil }
        if let s = sessions[id] { return s }
        guard let config = client(for: account.email), let token = Keychain.get("google:\(account.email.lowercased())") else { return nil }
        let s = GoogleSession(config: config, refreshToken: token)
        sessions[id] = s
        return s
    }

    /// Forgets the account: its mail and events go from this Mac, the sign-in from the Keychain. Nothing changes in Gmail.
    func disconnect(_ account: Account) throws {
        guard let id = account.id else { return }
        try store.removeAccount(id)
        Keychain.set("google:\(account.email.lowercased())", nil)
        Keychain.set("google-client:\(account.email.lowercased())", nil)
        sessions[id] = nil
        errors[id] = nil
        apisOff[id] = nil
        progress[id] = nil
        UserDefaults.standard.removeObject(forKey: "calendars.\(account.email.lowercased())")
    }

    // MARK: Calendars to show

    var cachedCalendars: [Int64: [GoogleCalendarAPI.CalendarInfo]] = [:]

    func calendars(for account: Account) async -> [GoogleCalendarAPI.CalendarInfo] {
        guard let id = account.id else { return [] }
        if let cached = cachedCalendars[id] { return cached }
        guard let session = session(for: account), let list = try? await GoogleCalendarAPI(session: session).calendars() else { return [] }
        cachedCalendars[id] = list
        return list
    }

    func chosenCalendars(_ accountId: Int64) -> [String]? {
        guard let email = try? store.account(accountId)?.email.lowercased() else { return nil }
        return UserDefaults.standard.stringArray(forKey: "calendars.\(email)")
    }

    func setChosenCalendars(_ ids: [String], for accountId: Int64) {
        guard let email = try? store.account(accountId)?.email.lowercased() else { return }
        UserDefaults.standard.set(ids, forKey: "calendars.\(email)")
    }

    // MARK: Sync

    var googleAccounts: [Account] { ((try? store.accounts()) ?? []).filter { $0.kind == "gmail" } }

    /// Starts the background loop: mail every minute, calendars every fifth round.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                guard let self else { return }
                await self.syncAll(calendars: round % 5 == 0)
                round += 1
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func syncAll(calendars: Bool = true) async {
        for account in googleAccounts { await sync(account, calendars: calendars) }
    }

    func sync(_ account: Account, calendars: Bool = true) async {
        guard let id = account.id, !syncing.contains(id), let session = session(for: account) else { return }
        syncing.insert(id)
        defer { syncing.remove(id) }
        let initial = (try? store.account(id))?.syncState == nil
        // Calendars first: they are quick, and a long or failing first mail read must not keep the week empty.
        var calendarError: Error?
        if calendars {
            do { try await syncCalendars(account); calendarSync[id] = Date(); onChange?(false) }
            catch { calendarError = error; Self.log.error("calendar sync failed: \(String(describing: error), privacy: .public)") }
        }
        do {
            var mail = GmailSync(api: GmailAPI(session: session), store: store, accountId: id, ownAddress: account.email)
            mail.parallel = 8
            let started = Date()
            let new = try await mail.run { p in
                Self.log.info("mail \(p.done, privacy: .public)/\(p.total, privacy: .public) after \(Int(-started.timeIntervalSinceNow), privacy: .public) s")
                Task { @MainActor [weak self] in
                    self?.progress[id] = p
                    if p.done > 0 { self?.onProgress?() }
                }
            }
            progress[id] = nil
            lastSync[id] = Date()
            if let calendarError { note(calendarError, for: account) } else { errors[id] = nil; apisOff[id] = nil }
            if new > 0 || initial { onChange?(initial) }
        } catch {
            // A stale bar would hide the error, and the next round starts over anyway.
            progress[id] = nil
            Self.log.error("mail sync failed: \(String(describing: error), privacy: .public)")
            note(error, for: account)
        }
    }

    nonisolated private static let log = Logger(subsystem: "deals.nobig.kayvni", category: "sync")

    func syncCalendars(_ account: Account) async throws {
        guard let id = account.id, let session = session(for: account) else { return }
        let chosen = chosenCalendars(id) ?? []
        let all = await calendars(for: account)
        let target = all.first { $0.primary == true }?.id ?? chosen.first ?? "primary"
        let sync = GoogleCalendarSync(api: GoogleCalendarAPI(session: session), store: store, accountId: id, calendarIds: chosen, defaultCalendar: target)
        try await sync.push()
        try await sync.pull()
    }

    /// Sends local calendar changes of the account now.
    func pushCalendar(_ accountId: Int64) {
        guard let account = googleAccounts.first(where: { $0.id == accountId }) else { return }
        Task {
            do { try await syncCalendars(account); onChange?(false) }
            catch { note(error, for: account) }
        }
    }

    /// Tells Google the owner's answer to an invitation; Google tells the organizer.
    func respond(_ event: CalendarEvent, _ response: String) async throws {
        guard let account = googleAccounts.first(where: { $0.id == event.accountId }), let session = session(for: account),
              let remote = event.providerId.flatMap(GoogleEventMapper.split) else { throw GoogleError.auth("Událost není v Google kalendáři.") }
        try await GoogleCalendarAPI(session: session).respond(calendarId: remote.calendarId, eventId: remote.eventId, response: response)
    }

    // MARK: Mail actions

    /// Conversations being read again right now, so one is not asked for twice.
    private var scanning: Set<Int64> = []

    /// Runs a Gmail change for a thread when it belongs to a Google account. Returns false for other accounts.
    @discardableResult
    func onThread(_ threadId: Int64, _ action: @escaping @Sendable (GmailAPI, String) async throws -> Void) -> Bool {
        guard let ref = try? store.providerThread(threadId), let account = googleAccounts.first(where: { $0.id == ref.accountId }),
              let session = session(for: account) else { return false }
        Task {
            do { try await action(GmailAPI(session: session), ref.providerThreadId) }
            catch { errors[ref.accountId] = "Gmail: \(error.localizedDescription)" }
        }
        return true
    }

    /// Reads again from Gmail the messages of the conversation that were stored before the app looked for more
    /// in them (`Store.messagesToScan`). Returns whether anything was read.
    func scan(_ threadId: Int64) async -> Bool {
        guard !scanning.contains(threadId), let ids = try? store.messagesToScan(inThread: threadId), !ids.isEmpty,
              let ref = try? store.providerThread(threadId), let account = googleAccounts.first(where: { $0.id == ref.accountId }),
              let session = session(for: account) else { return false }
        scanning.insert(threadId)
        defer { scanning.remove(threadId) }
        let api = GmailAPI(session: session)
        var read = false
        for id in ids {
            // A message Gmail no longer has, or one in Spam or Trash, has nothing to offer and is not asked for again.
            guard let message = try? await api.message(id) else { continue }
            if let incoming = GmailMapper.incoming(message, accountId: ref.accountId, ownAddress: account.email) {
                try? store.saveScan([incoming])
            } else {
                try? store.markScanned(accountId: ref.accountId, providerId: id)
            }
            read = true
        }
        return read
    }

    /// Sends a message from a Google account. Throws when Gmail refuses it.
    /// Returns Gmail's id of the conversation the message is in.
    @discardableResult
    func send(accountId: Int64, to: [String], cc: [String], subject: String, body: String, replyTo threadId: Int64?) async throws -> String {
        guard let account = googleAccounts.first(where: { $0.id == accountId }), let session = session(for: account) else {
            throw GoogleError.auth("Účet není připojený ke Googlu.")
        }
        var references: [String] = []
        var providerThread: String?
        if let threadId {
            references = (try? store.messageIds(inThread: threadId)) ?? []
            providerThread = try? store.providerThread(threadId)?.providerThreadId
        }
        let sender = try await GmailAPI(session: session).sendAs().first { $0.isPrimary == true }
        let mail = MailComposer(fromName: sender?.displayName ?? "", fromAddress: account.email, to: to, cc: cc, subject: subject, body: body,
                                inReplyTo: references.last, references: references)
        let sent = try await GmailAPI(session: session).send(raw: mail.raw, threadId: providerThread)
        await sync(account, calendars: false)
        return sent.threadId
    }
}
