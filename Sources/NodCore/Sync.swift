import Foundation
import GRDB

/// What a provider connection needs from the store: its cursor, the provider ids behind a thread,
/// and a way to mirror remote calendar events without overwriting the owner's unsent changes.
extension Store {
    // MARK: Accounts

    public func setSyncState(_ state: Data?, accountId: Int64) throws {
        try db.write { try $0.execute(sql: "UPDATE account SET syncState = ? WHERE id = ?", arguments: [state, accountId]) }
    }

    public func account(_ id: Int64) throws -> Account? {
        try db.read { try Account.fetchOne($0, key: id) }
    }

    // MARK: Mail

    /// The provider's id of a thread, for archiving or trashing it there too.
    public func providerThread(_ threadId: Int64) throws -> (accountId: Int64, providerThreadId: String)? {
        try db.read { db in
            try Row.fetchOne(db, sql: "SELECT accountId, providerThreadId FROM thread WHERE id = ?", arguments: [threadId])
                .map { (accountId: $0["accountId"], providerThreadId: $0["providerThreadId"]) }
        }
    }

    /// The thread's local id for a provider thread id.
    public func thread(accountId: Int64, providerThreadId: String) throws -> Int64? {
        try threadId(accountId: accountId, providerThreadId: providerThreadId)
    }

    /// Provider ids of the account's stored messages, so an interrupted first read picks up where it stopped.
    public func providerIds(accountId: Int64) throws -> Set<String> {
        try db.read { Set(try String.fetchAll($0, sql: "SELECT providerId FROM message WHERE accountId = ?", arguments: [accountId])) }
    }

    /// Message-ID headers of the thread, oldest first: the last one is answered, all of them go to References.
    public func messageIds(inThread threadId: Int64) throws -> [String] {
        try db.read { try String.fetchAll($0, sql: "SELECT messageIdHeader FROM message WHERE threadId = ? AND messageIdHeader IS NOT NULL ORDER BY date", arguments: [threadId]) }
    }

    // MARK: Calendar

    /// Replaces the account's copies of remote events between `from` and `to` with `remote`.
    /// Events with a local change not yet sent (`dirty`) are left alone, and so is every event without a provider id.
    /// Returns how many rows changed.
    @discardableResult
    public func mirrorEvents(_ remote: [CalendarEvent], accountId: Int64, providerPrefix: String, from: Int64, to: Int64) throws -> Int {
        try db.write { db in
            var changed = 0
            var seen = Set<String>()
            for var e in remote {
                guard let pid = e.providerId else { continue }
                seen.insert(pid)
                let existing = try Row.fetchOne(db, sql: "SELECT id, dirty FROM event WHERE accountId = ? AND providerId = ?", arguments: [accountId, pid])
                if let existing, (existing["dirty"] as Int) == 1 { continue }
                let args: StatementArguments = [accountId, pid, e.title, e.start, e.end, e.location, e.notes, e.video, e.videoURL, e.status]
                if let existing {
                    let id: Int64 = existing["id"]
                    try db.execute(sql: """
                        UPDATE event SET accountId = ?, providerId = ?, title = ?, start = ?, end = ?, location = ?, notes = ?, video = ?,
                                         videoURL = ?, status = ?, dirty = 0, deleted = 0 WHERE id = ?
                        """, arguments: args + [id])
                    e.id = id
                } else {
                    try db.execute(sql: """
                        INSERT INTO event(accountId, providerId, title, start, end, location, notes, video, videoURL, status, dirty)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
                        """, arguments: args)
                    e.id = db.lastInsertedRowID
                }
                try db.execute(sql: "DELETE FROM event_attendee WHERE eventId = ?", arguments: [e.id])
                for (i, a) in e.attendees.enumerated() {
                    try db.execute(sql: "INSERT INTO event_attendee(eventId, position, name, email, response) VALUES (?, ?, ?, ?, ?)",
                                   arguments: [e.id, i, a.name, a.email, a.response])
                }
                changed += db.changesCount > 0 ? 1 : 0
            }
            let local = try Row.fetchAll(db, sql: """
                SELECT id, providerId FROM event
                WHERE accountId = ? AND providerId LIKE ? AND dirty = 0 AND start < ? AND end > ?
                """, arguments: [accountId, providerPrefix + "%", to, from])
            for row in local where !seen.contains(row["providerId"] as String) {
                try db.execute(sql: "DELETE FROM event WHERE id = ?", arguments: [row["id"] as Int64])
                changed += 1
            }
            return changed
        }
    }

    /// Local changes waiting to go to the provider: new, edited and deleted events of the account.
    public func pendingEvents(accountId: Int64) throws -> [(event: CalendarEvent, deleted: Bool)] {
        try db.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM event WHERE accountId = ? AND dirty = 1 ORDER BY id", arguments: [accountId])
            return try rows.map { r in
                let id: Int64 = r["id"]
                let attendees = try Row.fetchAll(db, sql: "SELECT name, email, response FROM event_attendee WHERE eventId = ? ORDER BY position", arguments: [id])
                    .map { Attendee(name: $0["name"], email: $0["email"], response: $0["response"]) }
                let e = CalendarEvent(id: id, accountId: r["accountId"], providerId: r["providerId"], title: r["title"], start: r["start"], end: r["end"],
                                      location: r["location"], latitude: r["latitude"], longitude: r["longitude"], notes: r["notes"],
                                      video: r["video"], videoURL: r["videoURL"], status: r["status"], attendees: attendees, threadId: r["threadId"])
                return (event: e, deleted: (r["deleted"] as Int) == 1)
            }
        }
    }

    /// The provider accepted the change.
    public func markEventSynced(_ id: Int64, providerId: String, videoURL: String?) throws {
        try db.write {
            try $0.execute(sql: "UPDATE event SET providerId = ?, videoURL = COALESCE(?, videoURL), dirty = 0 WHERE id = ?", arguments: [providerId, videoURL, id])
        }
    }

    /// Removes a tombstone once the provider deleted the event too.
    public func purgeEvent(_ id: Int64) throws {
        try db.write { try $0.execute(sql: "DELETE FROM event WHERE id = ?", arguments: [id]) }
    }
}
