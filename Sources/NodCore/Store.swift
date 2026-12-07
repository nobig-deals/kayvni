import Foundation
import GRDB

/// The local mail database. All reads and writes of the app go through here.
public final class Store: Sendable {
    public let db: any DatabaseWriter

    /// Opens (and migrates) the database file.
    public init(path: String) throws {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            try db.execute(sql: "PRAGMA cache_size = -65536")
            try db.execute(sql: "PRAGMA mmap_size = 1073741824")
        }
        db = try DatabasePool(path: path, configuration: config)
        try Schema.migrator.migrate(db)
    }

    /// In-memory database for tests.
    public init() throws {
        db = try DatabaseQueue()
        try Schema.migrator.migrate(db)
    }

    // MARK: Accounts

    @discardableResult
    public func addAccount(_ account: Account) throws -> Account {
        try db.write { db in var a = account; try a.insert(db); return a }
    }

    /// Removes an account with all its mail, including the full-text index entries.
    public func removeAccount(_ id: Int64) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM message_fts WHERE rowid IN (SELECT id FROM message WHERE accountId = ?)", arguments: [id])
            try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [id])
        }
    }

    public func accounts() throws -> [Account] {
        try db.read { try Account.order(sql: "id").fetchAll($0) }
    }

    // MARK: Ingest

    public struct IngestResult: Sendable, Equatable {
        public var inserted = 0
        public var updated = 0
        public var queuedForTriage = 0
    }

    /// Stores a batch of messages from a provider. Safe to call again with the same messages:
    /// known ones only get their flags refreshed.
    ///
    /// Threads that received a new inbound message dated at or after `triageSince` are queued
    /// for Claude. Older mail is stored and searchable but never sent to the model, which is
    /// what keeps an archive of hundreds of thousands of messages affordable.
    @discardableResult
    public func ingest(_ batch: [IncomingMessage], triageSince: Int64 = .max) throws -> IngestResult {
        try db.write { db in
            let upsertThread = try db.cachedStatement(sql: """
                INSERT INTO thread(accountId, providerThreadId, subject) VALUES (?, ?, ?)
                ON CONFLICT(accountId, providerThreadId) DO UPDATE SET subject = thread.subject
                RETURNING id
                """)
            let insertMessage = try db.cachedStatement(sql: """
                INSERT INTO message(accountId, threadId, providerId, messageIdHeader, date, fromName, fromAddr,
                                    recipients, subject, snippet, flags, size, unsubscribe, invite, scanned)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, \(Self.scanVersion))
                ON CONFLICT(accountId, providerId) DO NOTHING
                RETURNING id
                """)
            let updateFlags = try db.cachedStatement(sql: "UPDATE message SET flags = ? WHERE accountId = ? AND providerId = ?")
            let insertBody = try db.cachedStatement(sql: "INSERT INTO message_body(messageId, text, html) VALUES (?, ?, ?)")
            let insertFTS = try db.cachedStatement(sql: "INSERT INTO message_fts(rowid, subject, sender, body) VALUES (?, ?, ?, ?)")
            let rule = try db.cachedStatement(sql: "SELECT category FROM sender_rule WHERE address = ?")
            var ruled: [Int64: MailCategory] = [:]
            var hinted: [Int64: MailCategory] = [:]

            var result = IngestResult()
            var touched: [Int64: Bool] = [:]   // threadId -> still in inbox
            var toTriage = Set<Int64>()
            var arrived = Set<Int64>()         // threads with a new message from the other side

            for m in batch {
                guard let threadId = try Int64.fetchOne(upsertThread, arguments: [m.accountId, m.providerThreadId, m.subject]) else { continue }
                let recipients = m.recipients.joined(separator: ", ")
                let newId = try Int64.fetchOne(insertMessage, arguments: [
                    m.accountId, threadId, m.providerId, m.messageIdHeader, m.date, m.fromName, m.fromAddr,
                    recipients, m.subject, m.snippet, m.flags.rawValue, m.size, m.unsubscribe?.json, m.invite?.json,
                ])
                touched[threadId] = (touched[threadId] ?? false) || m.inInbox
                if let hint = m.hint, !m.flags.contains(.sent) { hinted[threadId] = hint }
                guard let messageId = newId else {
                    try updateFlags.execute(arguments: [m.flags.rawValue, m.accountId, m.providerId])
                    result.updated += 1
                    continue
                }
                result.inserted += 1
                if !m.flags.contains(.sent) { arrived.insert(threadId) }
                if !m.bodyText.isEmpty || m.bodyHTML != nil {
                    try insertBody.execute(arguments: [messageId, m.bodyText, m.bodyHTML])
                }
                try insertFTS.execute(arguments: [messageId, m.subject, "\(m.fromName) \(m.fromAddr)", m.bodyText])
                if !m.flags.contains(.sent), let c = try String.fetchOne(rule, arguments: [m.fromAddr.lowercased()]).flatMap(MailCategory.init(rawValue:)) {
                    ruled[threadId] = c
                }
                if m.date >= triageSince, m.inInbox, !m.flags.contains(.draft) { toTriage.insert(threadId) }
            }

            let refresh = try db.cachedStatement(sql: """
                UPDATE thread SET
                  lastDate = (SELECT MAX(date) FROM message WHERE threadId = thread.id),
                  messageCount = (SELECT COUNT(*) FROM message WHERE threadId = thread.id),
                  unreadCount = (SELECT COUNT(*) FROM message WHERE threadId = thread.id AND flags & 1),
                  snippet = (SELECT snippet FROM message WHERE threadId = thread.id ORDER BY date DESC LIMIT 1),
                  participants = (SELECT group_concat(n, ', ') FROM (
                      SELECT DISTINCT CASE WHEN fromName != '' THEN fromName ELSE fromAddr END AS n
                      FROM message WHERE threadId = thread.id LIMIT 4)),
                  inInbox = ?
                WHERE id = ?
                """)
            for (threadId, inInbox) in touched { try refresh.execute(arguments: [inInbox, threadId]) }
            // New mail from the other side ends a snooze and the note about why the thread came back.
            for threadId in arrived {
                try db.execute(sql: "UPDATE thread SET snoozedUntil = NULL, note = NULL WHERE id = ? AND (snoozedUntil IS NOT NULL OR note IS NOT NULL)", arguments: [threadId])
            }
            for (threadId, category) in hinted {
                try db.execute(sql: "UPDATE thread SET category = ? WHERE id = ? AND categoryByUser = 0", arguments: [category.rawValue, threadId])
                if category.skipsTriage { toTriage.remove(threadId) }
            }
            for (threadId, category) in ruled {
                try db.execute(sql: "UPDATE thread SET category = ?, categoryByUser = 1 WHERE id = ?", arguments: [category.rawValue, threadId])
                if category.skipsTriage { toTriage.remove(threadId) }
            }

            let enqueue = try db.cachedStatement(sql: """
                INSERT INTO ai_job(kind, threadId, priority) VALUES ('triage', ?, 0)
                ON CONFLICT(kind, threadId) DO UPDATE SET status = 'pending', attempts = 0, runAfter = 0, error = NULL
                """)
            for threadId in toTriage { try enqueue.execute(arguments: [threadId]) }
            result.queuedForTriage = toTriage.count
            return result
        }
    }

    // MARK: Lists

    private static let threadColumns = """
        t.id, t.accountId, t.subject, t.snippet, t.participants, t.lastDate, t.messageCount, t.unreadCount,
        t.state, t.topic, t.category, t.trashed, g.chip, g.gist, CASE WHEN g.actedAt IS NULL THEN g.proposal END AS proposal, g.actedAt,
        j.status AS jobStatus, j.error AS jobError, t.snoozedUntil, t.note
        """
    private static let joins = "LEFT JOIN triage g ON g.threadId = t.id LEFT JOIN ai_job j ON j.threadId = t.id AND j.kind = 'triage'"

    /// One page of a thread list, newest first. Pass the last row's cursor to get the next page.
    public func threads(_ filter: ThreadFilter = .init(), after cursor: ThreadCursor? = nil, limit: Int = 60) throws -> [ThreadRow] {
        var conditions: [String] = []
        var args: [(any DatabaseValueConvertible)?] = []
        if let a = filter.accountId { conditions.append("t.accountId = ?"); args.append(a) }
        if let s = filter.state { conditions.append("t.state = ?"); args.append(s.rawValue) }
        if let p = filter.topic { conditions.append("t.topic = ?"); args.append(p) }
        conditions.append(filter.trashed ? "t.trashed = 1" : "t.trashed = 0")
        if let c = filter.category { conditions.append("t.category = ?"); args.append(c.rawValue) }
        else if !filter.trashed { conditions.append("COALESCE(t.category, '') != 'spam'") }
        if filter.snoozed { conditions.append("t.snoozedUntil IS NOT NULL") }
        else if filter.state != nil || filter.topic != nil || filter.category != nil || filter.queue { conditions.append("t.snoozedUntil IS NULL") }
        if let c = cursor { conditions.append("(t.lastDate, t.id) < (?, ?)"); args.append(c.lastDate); args.append(c.id) }
        args.append(limit)
        if filter.queue {
            // Start from the queue, which is small, rather than scanning every thread.
            conditions.append(Self.inQueue)
            let sql = """
                SELECT \(Self.threadColumns) FROM ai_job j JOIN thread t ON t.id = j.threadId LEFT JOIN triage g ON g.threadId = t.id
                WHERE j.kind = 'triage' AND \(conditions.joined(separator: " AND "))
                ORDER BY t.lastDate DESC, t.id DESC LIMIT ?
                """
            return try db.read { try ThreadRow.fetchAll($0, sql: sql, arguments: StatementArguments(args)) }
        }
        let sql = """
            SELECT \(Self.threadColumns) FROM thread t \(Self.joins)
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY t.lastDate DESC, t.id DESC LIMIT ?
            """
        return try db.read { try ThreadRow.fetchAll($0, sql: sql, arguments: StatementArguments(args)) }
    }

    public func thread(_ id: Int64) throws -> ThreadRow? {
        try db.read {
            try ThreadRow.fetchOne($0, sql: "SELECT \(Self.threadColumns) FROM thread t \(Self.joins) WHERE t.id = ?", arguments: [id])
        }
    }

    /// How many open threads are in each state, for the sidebar.
    public func stateCounts(accountId: Int64? = nil) throws -> [ThreadState: Int] {
        try db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT state, COUNT(*) AS n FROM thread
                WHERE state IS NOT NULL AND state != 'done' AND trashed = 0 AND snoozedUntil IS NULL AND COALESCE(category, '') != 'spam'
                  \(accountId == nil ? "" : "AND accountId = ?")
                GROUP BY state
                """, arguments: accountId.map { [$0] } ?? [])
            var out: [ThreadState: Int] = [:]
            for r in rows { if let s = ThreadState(rawValue: r["state"]) { out[s] = r["n"] } }
            return out
        }
    }

    /// Topics that still have open threads, most active first.
    public func topics(accountId: Int64? = nil) throws -> [(name: String, open: Int)] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT topic, COUNT(*) AS n FROM thread
                WHERE topic IS NOT NULL AND state IS NOT NULL AND state != 'done' AND trashed = 0 AND snoozedUntil IS NULL AND COALESCE(category, '') != 'spam'
                  \(accountId == nil ? "" : "AND accountId = ?")
                GROUP BY topic ORDER BY n DESC, topic
                """, arguments: accountId.map { [$0] } ?? []).map { (name: $0["topic"], open: $0["n"]) }
        }
    }

    public func messages(inThread threadId: Int64) throws -> [MessageRow] {
        try db.read {
            try MessageRow.fetchAll($0, sql: """
                SELECT m.id, m.threadId, m.date, m.fromName, m.fromAddr, m.recipients, m.subject, m.flags, b.text,
                       COALESCE(b.html IS NOT NULL, 0) AS hasHTML
                FROM message m LEFT JOIN message_body b ON b.messageId = m.id
                WHERE m.threadId = ? ORDER BY m.date
                """, arguments: [threadId])
        }
    }

    /// The HTML a message came with, nil when it came as plain text only.
    public func messageHTML(_ messageId: Int64) throws -> String? {
        try db.read {
            try Data.fetchOne($0, sql: "SELECT html FROM message_body WHERE messageId = ?", arguments: [messageId])
        }.map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: Search

    /// Full-text search over subject, sender and body. Returns threads, best match first.
    public func search(_ text: String, accountId: Int64? = nil, limit: Int = 50) throws -> [ThreadRow] {
        guard let match = Self.ftsQuery(text) else { return [] }
        return try db.read {
            try ThreadRow.fetchAll($0, sql: """
                WITH hits AS (
                  SELECT m.threadId AS threadId, MIN(f.rank) AS score
                  FROM message_fts f JOIN message m ON m.id = f.rowid
                  WHERE message_fts MATCH ? \(accountId == nil ? "" : "AND m.accountId = ?")
                  GROUP BY m.threadId ORDER BY score LIMIT ?
                )
                SELECT \(Self.threadColumns) FROM hits h JOIN thread t ON t.id = h.threadId
                \(Self.joins) WHERE t.trashed = 0 ORDER BY h.score
                """, arguments: StatementArguments([match] + (accountId.map { [$0] } ?? []) + [limit]))
        }
    }

    /// Turns what a person typed into an FTS5 query: every word must match, the last one as a prefix.
    static func ftsQuery(_ text: String) -> String? {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !words.isEmpty else { return nil }
        return words.enumerated().map { i, w in "\"\(w)\"" + (i == words.count - 1 ? "*" : "") }.joined(separator: " ")
    }

    // MARK: Triage

    /// Saves Claude's conclusion and moves the thread into its state.
    public func saveTriage(_ record: TriageRecord) throws {
        try db.write { db in
            try record.save(db)
            try db.execute(sql: """
                UPDATE thread SET state = ?, topic = ?,
                  category = CASE WHEN categoryByUser = 1 THEN category ELSE COALESCE(?, category) END
                WHERE id = ?
                """, arguments: [record.state.rawValue, record.topic, record.category, record.threadId])
            try db.execute(sql: "UPDATE ai_job SET status = 'done', error = NULL WHERE kind = 'triage' AND threadId = ?", arguments: [record.threadId])
        }
    }

    public func triage(forThread id: Int64) throws -> TriageRecord? {
        try db.read { try TriageRecord.fetchOne($0, key: id) }
    }

    /// Records that the user confirmed (or dismissed) the proposal and moves the thread on.
    public func markActed(threadId: Int64, newState: ThreadState, chip: String? = nil) throws {
        try db.write { db in
            let now = Int64(Date().timeIntervalSince1970)
            try db.execute(sql: "UPDATE triage SET actedAt = ?, state = ?, chip = COALESCE(?, chip) WHERE threadId = ?", arguments: [now, newState.rawValue, chip, threadId])
            try db.execute(sql: "UPDATE thread SET state = ?, note = NULL WHERE id = ?", arguments: [newState.rawValue, threadId])
        }
    }

    // MARK: Mailing lists

    /// Version of what is read from a message beyond its text (`message.scanned`). Raise it when more is read,
    /// and older mail is read again when its conversation is opened.
    public static let scanVersion = 2

    /// Messages of the conversation worth reading again from the provider: stored before the current
    /// `scanVersion` and likely to hold something. That is the newest message from the other side (mailing-list
    /// headers) and the ones with an attachment (an invitation comes with one).
    public func messagesToScan(inThread threadId: Int64) throws -> [String] {
        try db.read {
            try String.fetchAll($0, sql: """
                SELECT providerId FROM message m WHERE threadId = ? AND flags & 8 = 0 AND scanned < \(Self.scanVersion)
                  AND (flags & 16 != 0 OR date = (SELECT MAX(date) FROM message WHERE threadId = m.threadId AND flags & 8 = 0))
                ORDER BY date DESC LIMIT 3
                """, arguments: [threadId])
        }
    }

    /// Stores what a second reading of messages found. Every message of the batch counts as read, found or not.
    public func saveScan(_ batch: [IncomingMessage]) throws {
        try db.write { db in
            for m in batch {
                try db.execute(sql: "UPDATE message SET unsubscribe = ?, invite = ?, scanned = \(Self.scanVersion) WHERE accountId = ? AND providerId = ?",
                               arguments: [m.unsubscribe?.json, m.invite?.json, m.accountId, m.providerId])
            }
        }
    }

    /// A message that could not be read again counts as read, so it is not asked for every time.
    public func markScanned(accountId: Int64, providerId: String) throws {
        try db.write { try $0.execute(sql: "UPDATE message SET scanned = \(Self.scanVersion) WHERE accountId = ? AND providerId = ?", arguments: [accountId, providerId]) }
    }

    /// The conversation's way out of its mailing list: from the newest message that says how.
    public func unsubscribeOffer(forThread threadId: Int64) throws -> UnsubscribeOffer? {
        try db.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT m.unsubscribe, m.fromAddr, m.fromName, u.at FROM message m LEFT JOIN unsubscribed u ON u.address = lower(m.fromAddr)
                WHERE m.threadId = ? AND m.unsubscribe IS NOT NULL AND m.flags & 8 = 0 ORDER BY m.date DESC LIMIT 1
                """, arguments: [threadId]), let how = Unsubscribe(json: row["unsubscribe"]) else { return nil }
            return UnsubscribeOffer(how: how, address: row["fromAddr"], name: row["fromName"], doneAt: row["at"])
        }
    }

    public func markUnsubscribed(_ address: String, at: Int64 = Int64(Date().timeIntervalSince1970)) throws {
        try db.write { try $0.execute(sql: "INSERT OR REPLACE INTO unsubscribed(address, at) VALUES (?, ?)", arguments: [address.lowercased(), at]) }
    }

    /// Conversations still in the inbox with mail from this sender, newest first.
    public func inboxThreads(fromSender address: String) throws -> [Int64] {
        try db.read {
            try Int64.fetchAll($0, sql: """
                SELECT t.id FROM thread t WHERE t.inInbox = 1 AND t.trashed = 0
                  AND EXISTS(SELECT 1 FROM message m WHERE m.threadId = t.id AND m.fromAddr = ? COLLATE NOCASE AND m.flags & 8 = 0)
                ORDER BY t.lastDate DESC
                """, arguments: [address])
        }
    }

    // MARK: Invitations

    /// The newest invitation in the conversation: a later update or cancellation replaces what came before.
    public func invite(forThread threadId: Int64) throws -> Invite? {
        try db.read {
            Invite(json: try String.fetchOne($0, sql: "SELECT invite FROM message WHERE threadId = ? AND invite IS NOT NULL ORDER BY date DESC LIMIT 1",
                                             arguments: [threadId]))
        }
    }

    /// The account's event an invitation is about. Google names its own events "<event id>@google.com",
    /// which finds events mirrored before their shared id was stored.
    public func event(icalUID uid: String, accountId: Int64) throws -> CalendarEvent? {
        try db.read { db in
            let own = uid.hasSuffix("@google.com") ? String(uid.dropLast("@google.com".count)) : "\u{0}"
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM event WHERE deleted = 0 AND accountId = ? AND (icalUID = ? OR providerId LIKE '%|' || ?) ORDER BY start LIMIT 1
                """, arguments: [accountId, uid, own])
            return try Self.events(rows, db).first
        }
    }

    /// Records the owner's answer to an invitation; the provider is told separately.
    public func setMyResponse(_ eventId: Int64, _ response: String) throws {
        try db.write {
            try $0.execute(sql: "UPDATE event SET myResponse = ?, status = ? WHERE id = ?",
                           arguments: [response, response == "needsAction" ? "tentative" : "confirmed", eventId])
        }
    }

    // MARK: Snooze and reply reminders

    /// Takes the conversation out of its lists until `until`.
    public func snooze(_ threadId: Int64, until: Int64) throws {
        try db.write { try $0.execute(sql: "UPDATE thread SET snoozedUntil = ?, note = NULL WHERE id = ?", arguments: [until, threadId]) }
    }

    /// Brings a snoozed conversation back now, where it was.
    public func unsnooze(_ threadId: Int64) throws {
        try db.write { try $0.execute(sql: "UPDATE thread SET snoozedUntil = NULL WHERE id = ?", arguments: [threadId]) }
    }

    public func snoozedCount(accountId: Int64? = nil) throws -> Int {
        try db.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM thread WHERE snoozedUntil IS NOT NULL AND trashed = 0 \(accountId == nil ? "" : "AND accountId = ?")",
                             arguments: accountId.map { [$0] } ?? []) ?? 0
        }
    }

    /// Conversations whose snooze ran out come back to the top of their list, marked as returned. Returns how many.
    @discardableResult
    public func wakeSnoozed(now: Int64 = Int64(Date().timeIntervalSince1970)) throws -> Int {
        try db.write { db in
            try db.execute(sql: "UPDATE thread SET snoozedUntil = NULL, note = 'woke', lastDate = ? WHERE snoozedUntil <= ?", arguments: [now, now])
            return db.changesCount
        }
    }

    /// Asks for the conversation back at `dueAt` unless the other side answers after `sentAt`.
    public func setReplyReminder(accountId: Int64, providerThreadId: String, dueAt: Int64, sentAt: Int64 = Int64(Date().timeIntervalSince1970)) throws {
        try db.write {
            try $0.execute(sql: """
                INSERT INTO reply_reminder(accountId, providerThreadId, dueAt, sentAt) VALUES (?, ?, ?, ?)
                ON CONFLICT(accountId, providerThreadId) DO UPDATE SET dueAt = excluded.dueAt, sentAt = excluded.sentAt
                """, arguments: [accountId, providerThreadId, dueAt, sentAt])
        }
    }

    /// When the conversation's reminder is due, nil when it has none.
    public func replyReminder(threadId: Int64) throws -> Int64? {
        try db.read {
            try Int64.fetchOne($0, sql: """
                SELECT r.dueAt FROM reply_reminder r JOIN thread t ON t.accountId = r.accountId AND t.providerThreadId = r.providerThreadId
                WHERE t.id = ?
                """, arguments: [threadId])
        }
    }

    public func clearReplyReminder(threadId: Int64) throws {
        try db.write {
            try $0.execute(sql: """
                DELETE FROM reply_reminder WHERE (accountId, providerThreadId) IN (SELECT accountId, providerThreadId FROM thread WHERE id = ?)
                """, arguments: [threadId])
        }
    }

    /// Goes through the reminders: an answered one is dropped, a due one without an answer puts its conversation
    /// on top of "waiting for me", marked as unanswered. Returns how many conversations came back.
    @discardableResult
    public func fireReplyReminders(now: Int64 = Int64(Date().timeIntervalSince1970)) throws -> Int {
        try db.write { db in
            var fired = 0
            for r in try Row.fetchAll(db, sql: "SELECT accountId, providerThreadId, dueAt, sentAt FROM reply_reminder") {
                let accountId: Int64 = r["accountId"], provider: String = r["providerThreadId"], dueAt: Int64 = r["dueAt"], sentAt: Int64 = r["sentAt"]
                let drop = { try db.execute(sql: "DELETE FROM reply_reminder WHERE accountId = ? AND providerThreadId = ?", arguments: [accountId, provider]) }
                guard let threadId = try Int64.fetchOne(db, sql: "SELECT id FROM thread WHERE accountId = ? AND providerThreadId = ?", arguments: [accountId, provider]) else {
                    // The sent message has not been read back from the provider yet; a week past due it never will be.
                    if dueAt + 7 * 86_400 < now { try drop() }
                    continue
                }
                let answered = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM message WHERE threadId = ? AND date > ? AND flags & 8 = 0)",
                                                 arguments: [threadId, sentAt]) ?? false
                if answered { try drop(); continue }
                guard dueAt <= now else { continue }
                try db.execute(sql: "UPDATE thread SET state = 'me', note = 'noReply', snoozedUntil = NULL, lastDate = ? WHERE id = ? AND trashed = 0", arguments: [now, threadId])
                try db.execute(sql: "UPDATE triage SET state = 'me' WHERE threadId = ?", arguments: [threadId])
                try drop()
                fired += 1
            }
            return fired
        }
    }

    // MARK: Folders and the owner's changes

    /// Unread threads per kind of mail, for the folder badges.
    public func unreadByCategory(accountId: Int64? = nil) throws -> [MailCategory: Int] {
        try db.read { db in
            var out: [MailCategory: Int] = [:]
            for r in try Row.fetchAll(db, sql: """
                SELECT category, COUNT(*) AS n FROM thread
                WHERE trashed = 0 AND unreadCount > 0 AND category IS NOT NULL AND snoozedUntil IS NULL \(accountId == nil ? "" : "AND accountId = ?")
                GROUP BY category
                """, arguments: accountId.map { [$0] } ?? []) {
                if let c = MailCategory(rawValue: r["category"]) { out[c] = r["n"] }
            }
            return out
        }
    }

    public func snapshot(_ threadId: Int64) throws -> ThreadSnapshot? {
        try db.read { try ThreadSnapshot.fetchOne($0, sql: "SELECT id, state, category, categoryByUser, trashed, inInbox, snoozedUntil, note FROM thread WHERE id = ?", arguments: [threadId]) }
    }

    public func restore(_ s: ThreadSnapshot) throws {
        try db.write {
            try $0.execute(sql: """
                UPDATE thread SET state = ?, category = ?, categoryByUser = ?, trashed = ?, inInbox = ?, snoozedUntil = ?, note = ? WHERE id = ?
                """, arguments: [s.state, s.category, s.categoryByUser, s.trashed, s.inInbox, s.snoozedUntil, s.note, s.id])
        }
    }

    /// The owner moved a thread to another state.
    public func setState(_ threadId: Int64, _ state: ThreadState) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE thread SET state = ?, note = NULL WHERE id = ?", arguments: [state.rawValue, threadId])
            try db.execute(sql: "UPDATE triage SET state = ? WHERE threadId = ?", arguments: [state.rawValue, threadId])
        }
    }

    /// Files a thread under a kind of mail. `byUser` keeps later triage from changing it back.
    public func setCategory(_ threadId: Int64, _ category: MailCategory?, byUser: Bool) throws {
        try db.write { try $0.execute(sql: "UPDATE thread SET category = ?, categoryByUser = ? WHERE id = ?", arguments: [category?.rawValue, byUser, threadId]) }
    }

    /// Out of the inbox and done.
    public func archive(_ threadId: Int64) throws {
        try db.write { db in
            let now = Int64(Date().timeIntervalSince1970)
            try db.execute(sql: "UPDATE thread SET inInbox = 0, state = 'done', note = NULL, snoozedUntil = NULL WHERE id = ?", arguments: [threadId])
            try db.execute(sql: "UPDATE triage SET state = 'done', actedAt = COALESCE(actedAt, ?) WHERE threadId = ?", arguments: [now, threadId])
        }
    }

    /// Gives stored bodies their letters back where an earlier version read UTF-8 as windows-1250 (`Mojibake`),
    /// and puts the fixed text in the search index. Returns how many bodies changed.
    @discardableResult
    static func repairMojibake(_ db: Database) throws -> Int {
        let rows = try Row.fetchAll(db, sql: """
            SELECT b.messageId, b.text, b.html, m.subject, m.fromName, m.fromAddr FROM message_body b JOIN message m ON m.id = b.messageId
            WHERE instr(b.text, 'Ă') OR instr(b.text, 'Ä') OR instr(b.text, 'Ĺ') OR instr(b.text, 'Â') OR instr(b.text, 'Ã') OR instr(b.text, 'Å')
               OR instr(CAST(b.html AS TEXT), 'Ă') OR instr(CAST(b.html AS TEXT), 'Ä') OR instr(CAST(b.html AS TEXT), 'Ĺ')
               OR instr(CAST(b.html AS TEXT), 'Â') OR instr(CAST(b.html AS TEXT), 'Ã') OR instr(CAST(b.html AS TEXT), 'Å')
            """)
        var changed = 0
        for row in rows {
            let id: Int64 = row["messageId"]
            let text: String = row["text"]
            let html = (row["html"] as Data?).flatMap { String(data: $0, encoding: .utf8) }
            let fixedText = Mojibake.repair(text)
            let fixedHTML = html.flatMap(Mojibake.repair)
            guard fixedText != nil || fixedHTML != nil else { continue }
            try db.execute(sql: "UPDATE message_body SET text = ?, html = ? WHERE messageId = ?",
                           arguments: [fixedText ?? text, (fixedHTML ?? html).map { Data($0.utf8) }, id])
            if let fixedText {
                let sender = "\(row["fromName"] as String) \(row["fromAddr"] as String)"
                try db.execute(sql: "DELETE FROM message_fts WHERE rowid = ?", arguments: [id])
                try db.execute(sql: "INSERT INTO message_fts(rowid, subject, sender, body) VALUES (?, ?, ?, ?)",
                               arguments: [id, row["subject"] as String, sender, fixedText])
            }
            changed += 1
        }
        return changed
    }

    public func setTrashed(_ threadId: Int64, _ trashed: Bool) throws {
        try db.write { try $0.execute(sql: "UPDATE thread SET trashed = ? WHERE id = ?", arguments: [trashed, threadId]) }
    }

    /// Read marks every message; unread marks only the newest, the way mail apps do.
    public func setRead(_ threadId: Int64, _ read: Bool) throws {
        try db.write { db in
            if read {
                try db.execute(sql: "UPDATE message SET flags = flags & ~1 WHERE threadId = ?", arguments: [threadId])
            } else {
                try db.execute(sql: "UPDATE message SET flags = flags | 1 WHERE id = (SELECT id FROM message WHERE threadId = ? ORDER BY date DESC LIMIT 1)", arguments: [threadId])
            }
            try db.execute(sql: "UPDATE thread SET unreadCount = (SELECT COUNT(*) FROM message WHERE threadId = thread.id AND flags & 1) WHERE id = ?", arguments: [threadId])
        }
    }

    @discardableResult
    public func addFeedback(_ feedback: Feedback) throws -> Feedback {
        try db.write { db in var f = feedback; try f.insert(db); return f }
    }

    /// The owner's latest corrections, newest first.
    public func corrections(limit: Int = 40) throws -> [Feedback] {
        try db.read { try Feedback.fetchAll($0, sql: "SELECT * FROM feedback ORDER BY createdAt DESC, id DESC LIMIT ?", arguments: [limit]) }
    }

    /// Files all future mail from this address. Nil removes the rule.
    public func setSenderRule(_ address: String, _ category: MailCategory?) throws {
        try db.write { db in
            if let category {
                try db.execute(sql: "INSERT INTO sender_rule(address, category) VALUES (?, ?) ON CONFLICT(address) DO UPDATE SET category = excluded.category",
                               arguments: [address.lowercased(), category.rawValue])
            } else {
                try db.execute(sql: "DELETE FROM sender_rule WHERE address = ?", arguments: [address.lowercased()])
            }
        }
    }

    /// Every "always file mail from this address" rule, by address.
    public func senderRules() throws -> [(address: String, category: MailCategory)] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT address, category FROM sender_rule ORDER BY address").compactMap { row in
                MailCategory(rawValue: row["category"]).map { (address: row["address"], category: $0) }
            }
        }
    }

    public func correctionCount() throws -> Int {
        try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM feedback") ?? 0 }
    }

    /// Forgets the owner's corrections; Claude's prompt no longer includes them.
    public func clearCorrections() throws {
        try db.write { try $0.execute(sql: "DELETE FROM feedback") }
    }

    /// Who the newest message not written by the owner came from.
    // MARK: Senders without a reply

    /// Domains where each address is a different person, so a rule for the whole domain makes no sense.
    public static let sharedMailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "seznam.cz", "email.cz", "post.cz", "centrum.cz", "volny.cz", "atlas.cz", "outlook.com",
        "hotmail.com", "live.com", "icloud.com", "me.com", "yahoo.com", "proton.me", "protonmail.com",
    ]

    /// "example.com" for "info@mail.example.com": the part a rule for the whole sender uses. Nil for shared mail domains.
    public static func ownDomain(of address: String) -> String? {
        guard let host = address.lowercased().split(separator: "@").last.map(String.init), address.contains("@"), host.contains(".") else { return nil }
        return sharedMailDomains.contains(host) ? nil : host
    }

    /// The owner does not answer this sender by mail: a full address, or a domain for every address under it.
    /// Turning it on also takes back the replies Claude has proposed to that sender and the owner has not used.
    /// Returns the results as they were, so the change can be taken back with `saveTriage`.
    @discardableResult
    public func setNoReply(_ sender: String, _ on: Bool, at: Int64 = Int64(Date().timeIntervalSince1970)) throws -> [TriageRecord] {
        let rule = sender.lowercased()
        return try db.write { db in
            guard on else {
                try db.execute(sql: "DELETE FROM no_reply_sender WHERE address = ?", arguments: [rule])
                return []
            }
            try db.execute(sql: "INSERT OR REPLACE INTO no_reply_sender(address, at) VALUES (?, ?)", arguments: [rule, at])
            var changed: [TriageRecord] = []
            let open = try TriageRecord.fetchAll(db, sql: "SELECT * FROM triage WHERE actedAt IS NULL AND json_extract(proposal, '$.kind') IN ('reply', 'remind')")
            for record in open {
                guard let from = try String.fetchOne(db, sql: Self.lastIncoming, arguments: [record.threadId]), Self.noReply(rule, covers: from) else { continue }
                changed.append(record)
                try db.execute(sql: "UPDATE triage SET proposal = NULL WHERE threadId = ?", arguments: [record.threadId])
            }
            return changed
        }
    }

    public func noReplySenders() throws -> [String] {
        try db.read { try String.fetchAll($0, sql: "SELECT address FROM no_reply_sender ORDER BY address") }
    }

    /// The rule that covers the newest message from the other side, nil when the owner answers this sender.
    public func noReplyRule(forThread threadId: Int64) throws -> String? {
        try db.read { db in
            guard let from = try String.fetchOne(db, sql: Self.lastIncoming, arguments: [threadId]) else { return nil }
            return try String.fetchAll(db, sql: "SELECT address FROM no_reply_sender").first { Self.noReply($0, covers: from) }
        }
    }

    private static let lastIncoming = "SELECT fromAddr FROM message WHERE threadId = ? AND (flags & 8) = 0 ORDER BY date DESC LIMIT 1"

    static func noReply(_ rule: String, covers address: String) -> Bool {
        let address = address.lowercased()
        return rule.contains("@") ? address == rule : address.hasSuffix("@" + rule) || address.hasSuffix("." + rule)
    }

    public func lastSender(_ threadId: Int64) throws -> (name: String, address: String)? {
        try db.read { db in
            try Row.fetchOne(db, sql: "SELECT fromName, fromAddr FROM message WHERE threadId = ? AND (flags & 8) = 0 ORDER BY date DESC LIMIT 1", arguments: [threadId])
                .map { (name: $0["fromName"], address: $0["fromAddr"]) }
        }
    }

    // MARK: People

    /// What the mail and the calendar say about one address. Uses the sender index, so it stays fast
    /// with hundreds of thousands of messages.
    public func contactProfile(_ address: String, now: Int64 = Int64(Date().timeIntervalSince1970)) throws -> ContactProfile? {
        let found: (ContactProfile, [Int64])? = try db.read { db in
            guard let head = try Row.fetchOne(db, sql: """
                SELECT MAX(fromName) AS name, COUNT(*) AS n, MIN(date) AS first, MAX(date) AS last, group_concat(DISTINCT accountId) AS accounts
                FROM message WHERE fromAddr = ? COLLATE NOCASE AND (flags & 8) = 0
                """, arguments: [address]) else { return nil }
            let received: Int = head["n"]
            guard received > 0 else { return nil }
            let threadIds = try Int64.fetchAll(db, sql: "SELECT DISTINCT threadId FROM message WHERE fromAddr = ? COLLATE NOCASE AND (flags & 8) = 0", arguments: [address])
            let list = threadIds.map(String.init).joined(separator: ",")
            let sent = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message WHERE threadId IN (\(list)) AND (flags & 8) != 0") ?? 0
            let open = try ThreadRow.fetchAll(db, sql: """
                SELECT \(Self.threadColumns) FROM thread t \(Self.joins)
                WHERE t.id IN (\(list)) AND t.trashed = 0 AND t.state IN ('me', 'them') ORDER BY t.lastDate DESC LIMIT 5
                """)
            let topics = try String.fetchAll(db, sql: """
                SELECT topic FROM thread WHERE id IN (\(list)) AND topic IS NOT NULL GROUP BY topic ORDER BY COUNT(*) DESC, MAX(lastDate) DESC LIMIT 4
                """)
            let eventIds = try Int64.fetchAll(db, sql: """
                SELECT * FROM (SELECT e.id FROM event e JOIN event_attendee a ON a.eventId = e.id
                               WHERE a.email = ? COLLATE NOCASE AND e.deleted = 0 AND e.myResponse != 'declined' AND e.end >= ? ORDER BY e.start LIMIT 3)
                UNION ALL
                SELECT * FROM (SELECT e.id FROM event e JOIN event_attendee a ON a.eventId = e.id
                               WHERE a.email = ? COLLATE NOCASE AND e.deleted = 0 AND e.myResponse != 'declined' AND e.end < ? ORDER BY e.start DESC LIMIT 1)
                """, arguments: [address, now, address, now])
            let note = try ContactNote.fetchOne(db, key: address.lowercased())
            let accounts = ((head["accounts"] as String?) ?? "").split(separator: ",").compactMap { Int64($0) }
            let profile = ContactProfile(name: head["name"] ?? address, email: address.lowercased(), received: received, sent: sent,
                                         first: head["first"], last: head["last"], accountIds: accounts, open: open, topics: topics,
                                         events: [], note: note)
            return (profile, eventIds)
        }
        guard var (profile, ids) = found else { return nil }
        if !ids.isEmpty {
            let all = try events(from: 0, to: .max)
            profile.events = ids.compactMap { id in all.first { $0.id == id } }
        }
        profile.stats = try contactStats(address, now: now)
        return profile
    }

    /// Frequency, reply times, who starts, when they write, ty or vy, phone, mood and colleagues.
    public func contactStats(_ address: String, now: Int64 = Int64(Date().timeIntervalSince1970)) throws -> ContactStats {
        try db.read { db in
            var s = ContactStats()
            let threadIds = try Int64.fetchAll(db, sql: "SELECT DISTINCT threadId FROM message WHERE fromAddr = ? COLLATE NOCASE AND (flags & 8) = 0", arguments: [address])
            guard !threadIds.isEmpty else { return s }
            let list = threadIds.map(String.init).joined(separator: ",")
            // At most the latest 2,000 messages: enough for every figure here, cheap for a very busy sender.
            let rows = try Row.fetchAll(db, sql: """
                SELECT m.threadId, m.date, m.flags, m.fromAddr, b.text FROM message m LEFT JOIN message_body b ON b.messageId = m.id
                WHERE m.threadId IN (\(list)) ORDER BY m.date DESC LIMIT 2000
                """)
            let me = address.lowercased()
            struct M { var thread: Int64; var date: Int64; var owner: Bool; var theirs: Bool; var text: String }
            let messages = rows.map { r -> M in
                let flags: Int = r["flags"]
                let from: String = r["fromAddr"]
                return M(thread: r["threadId"], date: r["date"], owner: flags & MessageFlags.sent.rawValue != 0,
                         theirs: from.lowercased() == me, text: r["text"] ?? "")
            }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            let nowDate = Date(timeIntervalSince1970: TimeInterval(now))
            let thisMonth = cal.dateComponents([.year, .month], from: nowDate)
            var weekdays: [Int: Int] = [:], hours: [Int: Int] = [:]
            for m in messages {
                let d = Date(timeIntervalSince1970: TimeInterval(m.date))
                let c = cal.dateComponents([.year, .month, .weekday, .hour], from: d)
                let back = ((thisMonth.year ?? 0) - (c.year ?? 0)) * 12 + ((thisMonth.month ?? 0) - (c.month ?? 0))
                if (0..<12).contains(back) { s.monthly[11 - back] += 1 }
                if m.theirs {
                    weekdays[((c.weekday ?? 1) + 5) % 7 + 1, default: 0] += 1
                    hours[c.hour ?? 0, default: 0] += 1
                    s.lastFromThem = max(s.lastFromThem ?? 0, m.date)
                }
                if m.owner { s.lastFromYou = max(s.lastFromYou ?? 0, m.date) }
            }
            s.usualWeekday = weekdays.max { $0.value < $1.value }?.key
            s.usualHour = hours.max { $0.value < $1.value }?.key
            let byThread = Dictionary(grouping: messages.filter { $0.owner || $0.theirs }, by: \.thread)
            for (_, ms) in byThread {
                guard let first = ms.min(by: { $0.date < $1.date }) else { continue }
                if first.owner { s.startedByYou += 1 } else { s.startedByThem += 1 }
            }
            let times = People.replyTimes(byThread.values.map { $0.map { (date: $0.date, fromOwner: $0.owner) } })
            s.theirReply = times.theirs
            s.yourReply = times.yours
            s.phone = messages.filter(\.theirs).prefix(30).lazy.compactMap { People.phone(in: $0.text) }.first
            s.formality = Formality.read(messages.filter { $0.owner || $0.theirs }.prefix(40).map { (text: $0.text, fromOwner: $0.owner) })
            s.tones = try String.fetchAll(db, sql: """
                SELECT g.tone FROM triage g JOIN thread t ON t.id = g.threadId
                WHERE g.threadId IN (\(list)) AND g.tone IS NOT NULL ORDER BY t.lastDate DESC LIMIT 8
                """).reversed().compactMap(Tone.init(rawValue:))
            if let domain = People.domain(of: address) {
                s.domain = domain
                s.colleagues = try Contact.fetchAll(db, sql: """
                    SELECT MAX(fromName) AS name, lower(fromAddr) AS email, COUNT(*) AS messages FROM message
                    WHERE fromDomain = ? AND fromAddr != ? COLLATE NOCASE AND (flags & 8) = 0
                    GROUP BY lower(fromAddr) ORDER BY messages DESC LIMIT 5
                    """, arguments: [domain, address])
            }
            return s
        }
    }

    /// The latest messages to and from a person, as material for Claude's summary.
    public func personMessages(_ address: String, limit: Int = 15) throws -> [PersonMessage] {
        try db.read { db in
            try PersonMessage.fetchAll(db, sql: """
                SELECT m.date, m.fromName, m.fromAddr, m.subject, m.flags, b.text FROM message m LEFT JOIN message_body b ON b.messageId = m.id
                WHERE m.threadId IN (SELECT DISTINCT threadId FROM message WHERE fromAddr = ? COLLATE NOCASE)
                ORDER BY m.date DESC LIMIT ?
                """, arguments: [address, limit])
        }
    }

    public func clearContactNotes() throws {
        _ = try db.write { try ContactNote.deleteAll($0) }
    }

    /// Removes notes about addresses ending with `suffix`, such as the demo's ".example" people.
    public func clearContactNotes(emailSuffix suffix: String) throws {
        try db.write { try $0.execute(sql: "DELETE FROM contact_note WHERE address LIKE ?", arguments: ["%" + suffix]) }
    }

    public func saveContactNote(_ note: ContactNote) throws {
        try db.write { try note.save($0) }
    }

    // MARK: Calendar

    /// Inserts or updates an event with its attendees and marks it as not yet synced.
    @discardableResult
    public func saveEvent(_ event: CalendarEvent) throws -> CalendarEvent {
        try db.write { db in
            var e = event
            let args: StatementArguments = [e.accountId, e.providerId, e.title, e.start, e.end, e.location, e.latitude, e.longitude,
                                            e.notes, e.video, e.videoURL, e.status, e.threadId, e.kind.rawValue, e.allDay, e.icalUID, e.myResponse]
            if let id = e.id {
                try db.execute(sql: """
                    UPDATE event SET accountId = ?, providerId = ?, title = ?, start = ?, end = ?, location = ?, latitude = ?, longitude = ?,
                                     notes = ?, video = ?, videoURL = ?, status = ?, threadId = ?, kind = ?, allDay = ?, icalUID = ?, myResponse = ?, dirty = 1 WHERE id = ?
                    """, arguments: args + [id])
                try db.execute(sql: "DELETE FROM event_attendee WHERE eventId = ?", arguments: [id])
            } else {
                try db.execute(sql: """
                    INSERT INTO event(accountId, providerId, title, start, end, location, latitude, longitude, notes, video, videoURL, status, threadId,
                                      kind, allDay, icalUID, myResponse)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: args)
                e.id = db.lastInsertedRowID
            }
            for (i, a) in e.attendees.enumerated() {
                try db.execute(sql: "INSERT INTO event_attendee(eventId, position, name, email, response) VALUES (?, ?, ?, ?, ?)",
                               arguments: [e.id, i, a.name, a.email, a.response])
            }
            return e
        }
    }

    /// Deletes an event. One that already exists at the provider is kept as a tombstone until the deletion is synced.
    public func deleteEvent(_ id: Int64) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE event SET deleted = 1, dirty = 1 WHERE id = ? AND providerId IS NOT NULL", arguments: [id])
            try db.execute(sql: "DELETE FROM event WHERE id = ? AND providerId IS NULL", arguments: [id])
        }
    }

    /// Events that overlap the given time range, earliest first.
    public func events(from: Int64, to: Int64, accountId: Int64? = nil) throws -> [CalendarEvent] {
        try db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM event WHERE deleted = 0 AND myResponse != 'declined' AND start < ? AND end > ? \(accountId == nil ? "" : "AND accountId = ?")
                ORDER BY start, id
                """, arguments: StatementArguments([to, from] + (accountId.map { [$0] } ?? [])))
            return try Self.events(rows, db)
        }
    }

    /// Events added from this conversation's proposal, earliest first.
    public func events(forThread threadId: Int64) throws -> [CalendarEvent] {
        try db.read { db in
            try Self.events(Row.fetchAll(db, sql: "SELECT * FROM event WHERE deleted = 0 AND threadId = ? ORDER BY start, id", arguments: [threadId]), db)
        }
    }

    /// Events from `SELECT * FROM event` rows, with their attendees.
    static func events(_ rows: [Row], _ db: Database) throws -> [CalendarEvent] {
            try rows.map { r in
                let id: Int64 = r["id"]
                let attendees = try Row.fetchAll(db, sql: "SELECT name, email, response FROM event_attendee WHERE eventId = ? ORDER BY position", arguments: [id])
                    .map { Attendee(name: $0["name"], email: $0["email"], response: $0["response"]) }
                return CalendarEvent(id: id, accountId: r["accountId"], providerId: r["providerId"], title: r["title"], start: r["start"], end: r["end"],
                                     location: r["location"], latitude: r["latitude"], longitude: r["longitude"], notes: r["notes"],
                                     video: r["video"], videoURL: r["videoURL"], status: r["status"], attendees: attendees, threadId: r["threadId"],
                                     kind: CalendarEvent.Kind(rawValue: r["kind"]) ?? .event, allDay: r["allDay"],
                                     icalUID: r["icalUID"], myResponse: r["myResponse"])
            }
    }

    /// People the user gets mail from whose name or address contains `text`, most frequent first.
    public func contacts(matching text: String, limit: Int = 8) throws -> [Contact] {
        let pattern = "%" + text.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "_", with: "") + "%"
        return try db.read {
            try Contact.fetchAll($0, sql: """
                SELECT MAX(fromName) AS name, lower(fromAddr) AS email, COUNT(*) AS messages FROM message
                WHERE (flags & 8) = 0 AND fromAddr != '' AND (fromName LIKE ? OR fromAddr LIKE ?)
                GROUP BY lower(fromAddr) ORDER BY messages DESC, name LIMIT ?
                """, arguments: [pattern, pattern, limit])
        }
    }

    // MARK: Writing mail

    /// Inserts or updates a draft and stamps it with the current time.
    @discardableResult
    public func saveDraft(_ draft: Draft) throws -> Draft {
        try db.write { db in
            var d = draft
            d.updatedAt = Int64(Date().timeIntervalSince1970)
            try d.save(db)
            return d
        }
    }

    /// Messages marked for sending that never left (the app quit first) are drafts again.
    public func unqueueDrafts() throws {
        try db.write { try $0.execute(sql: "UPDATE draft SET state = 'draft' WHERE state = 'queued'") }
    }

    public func deleteDraft(_ id: Int64) throws {
        _ = try db.write { try Draft.deleteOne($0, key: id) }
    }

    /// Drafts and queued messages, most recently touched first.
    public func drafts(accountId: Int64? = nil) throws -> [Draft] {
        try db.read {
            try Draft.fetchAll($0, sql: "SELECT * FROM draft \(accountId == nil ? "" : "WHERE accountId = ?") ORDER BY updatedAt DESC, id DESC",
                               arguments: accountId.map { [$0] } ?? [])
        }
    }

    public func signature(accountId: Int64) throws -> String {
        try db.read { try String.fetchOne($0, sql: "SELECT text FROM signature WHERE accountId = ?", arguments: [accountId]) ?? "" }
    }

    public func setSignature(_ text: String, accountId: Int64) throws {
        try db.write {
            try $0.execute(sql: "INSERT INTO signature(accountId, text) VALUES (?, ?) ON CONFLICT(accountId) DO UPDATE SET text = excluded.text", arguments: [accountId, text])
        }
    }

    // MARK: Job queue

    /// Takes up to `limit` pending triage jobs and marks them as running.
    public func claimTriageJobs(limit: Int, now: Int64 = Int64(Date().timeIntervalSince1970)) throws -> [Int64] {
        try db.write { db in
            let ids = try Int64.fetchAll(db, sql: """
                SELECT threadId FROM ai_job WHERE kind = 'triage' AND status = 'pending' AND runAfter <= ?
                ORDER BY priority DESC, id DESC LIMIT ?
                """, arguments: [now, limit])
            for id in ids {
                try db.execute(sql: "UPDATE ai_job SET status = 'running', attempts = attempts + 1 WHERE kind = 'triage' AND threadId = ?", arguments: [id])
            }
            return ids
        }
    }

    /// Puts a job back after a failure. After `maxAttempts` it stays failed with the error text.
    public func failTriageJob(threadId: Int64, error: String, retryAfter seconds: Int64, maxAttempts: Int = 5) throws {
        try db.write { db in
            let now = Int64(Date().timeIntervalSince1970)
            try db.execute(sql: """
                UPDATE ai_job SET status = CASE WHEN attempts >= ? THEN 'failed' ELSE 'pending' END, runAfter = ?, error = ?
                WHERE kind = 'triage' AND threadId = ?
                """, arguments: [maxAttempts, now + seconds, error, threadId])
        }
    }

    /// What the Incoming folder holds: mail waiting for Claude or being read, and mail whose sorting failed.
    /// A failed one the owner archived is settled, so it leaves.
    static let inQueue = "(j.status IN ('pending', 'running') OR (j.status = 'failed' AND t.inInbox = 1))"

    /// Queue sizes by status ("pending", "running", "failed"), for the Incoming folder.
    public func queueCounts(accountId: Int64? = nil) throws -> [String: Int] {
        try db.read { db in
            var out: [String: Int] = [:]
            for r in try Row.fetchAll(db, sql: """
                SELECT j.status, COUNT(*) AS n FROM ai_job j JOIN thread t ON t.id = j.threadId
                WHERE j.kind = 'triage' AND \(Self.inQueue) AND t.trashed = 0
                  \(accountId == nil ? "" : "AND t.accountId = ?")
                GROUP BY j.status
                """, arguments: accountId.map { [$0] } ?? []) { out[r["status"]] = r["n"] }
            return out
        }
    }

    /// Puts a thread in front of Claude's queue: a failed one again, or an old one that was never sent.
    public func enqueueTriage(_ threadId: Int64) throws {
        try db.write {
            try $0.execute(sql: """
                INSERT INTO ai_job(kind, threadId, priority) VALUES ('triage', ?, 10)
                ON CONFLICT(kind, threadId) DO UPDATE SET status = 'pending', attempts = 0, runAfter = 0, error = NULL, priority = 10
                """, arguments: [threadId])
        }
    }

    /// Results Claude left blank (no gist and no step) go back to the queue; the cleared hash makes the next run ask again.
    @discardableResult
    public func requeueBlankTriage() throws -> Int {
        try db.write { db in
            // Blank means no gist and no step to propose; spam with only "Archivovat" is a real answer.
            let ids = try Int64.fetchAll(db, sql: """
                SELECT threadId FROM triage WHERE gist = ''
                AND (proposal IS NULL OR json_extract(proposal, '$.kind') = 'none' OR COALESCE(json_extract(proposal, '$.label'), '') = '')
                """)
            // Answers turned down as blank before that rule, the spam among them, get another try.
            try db.execute(sql: """
                UPDATE ai_job SET status = 'pending', attempts = 0, runAfter = 0, error = NULL
                WHERE kind = 'triage' AND status = 'failed' AND error LIKE '%blank triage%'
                """)
            for id in ids {
                try db.execute(sql: "UPDATE triage SET inputHash = '' WHERE threadId = ?", arguments: [id])
                try db.execute(sql: """
                    INSERT INTO ai_job(kind, threadId, priority) VALUES ('triage', ?, 10)
                    ON CONFLICT(kind, threadId) DO UPDATE SET status = 'pending', attempts = 0, runAfter = 0, error = NULL, priority = 10
                    """, arguments: [id])
            }
            return ids.count
        }
    }

    /// Jobs left as running by a run that did not finish (the app quit mid-call) go back to the queue.
    public func requeueInterrupted() throws {
        try db.write { try $0.execute(sql: "UPDATE ai_job SET status = 'pending' WHERE status = 'running'") }
    }

    public func threadId(accountId: Int64, providerThreadId: String) throws -> Int64? {
        try db.read { try Int64.fetchOne($0, sql: "SELECT id FROM thread WHERE accountId = ? AND providerThreadId = ?", arguments: [accountId, providerThreadId]) }
    }

    public func pendingTriageCount() throws -> Int {
        try db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM ai_job WHERE kind = 'triage' AND status IN ('pending', 'running')") ?? 0 }
    }
}

