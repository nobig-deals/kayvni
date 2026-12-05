import Foundation
import GRDB

/// What Claude wrote for the Dnes page: the day in one sentence and a few points, what to handle first, what to
/// have ready for the meetings and whom to remind. The ids point to conversations and events of the local database.
public struct DayBrief: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var threadId: Int64
        /// A few words for a label: "Čeká 4 dny", "Vypne se 9. 12.".
        public var tag: String
        /// The same reason as a sentence.
        public var why: String
        public init(threadId: Int64, tag: String, why: String) { self.threadId = threadId; self.tag = tag; self.why = why }
    }
    public struct Meeting: Codable, Sendable, Equatable {
        public var eventId: Int64
        public var note: String
        public var threadIds: [Int64]
        public init(eventId: Int64, note: String, threadIds: [Int64]) { self.eventId = eventId; self.note = note; self.threadIds = threadIds }
    }
    /// The day in one sentence.
    public var headline: String
    /// Up to three things that must not slip today.
    public var highlights: [String]
    public var priorities: [Item]
    public var meetings: [Meeting]
    public var followups: [Item]
    public init(headline: String, highlights: [String], priorities: [Item], meetings: [Meeting], followups: [Item]) {
        self.headline = headline; self.highlights = highlights; self.priorities = priorities; self.meetings = meetings; self.followups = followups
    }
}

/// A brief as stored: one per day and account selection.
public struct StoredDayBrief: Sendable, Equatable {
    public var brief: DayBrief
    /// Hash of what Claude was given; a different one now means mail or the calendar changed since.
    public var inputHash: String
    public var model: String
    public var createdAt: Int64
}

extension Store {
    /// `day` is "2026-12-06"; `accountId` 0 stands for all accounts together.
    public func saveDayBrief(_ brief: DayBrief, day: String, accountId: Int64, inputHash: String, model: String,
                             now: Int64 = Int64(Date().timeIntervalSince1970)) throws {
        let json = String(decoding: try JSONEncoder().encode(brief), as: UTF8.self)
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO day_brief(day, accountId, json, inputHash, model, createdAt) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(day, accountId) DO UPDATE SET json = excluded.json, inputHash = excluded.inputHash,
                  model = excluded.model, createdAt = excluded.createdAt
                """, arguments: [day, accountId, json, inputHash, model, now])
            // Old days are never shown again.
            try db.execute(sql: "DELETE FROM day_brief WHERE day < date(?, '-14 days')", arguments: [day])
        }
    }

    public func dayBrief(day: String, accountId: Int64) throws -> StoredDayBrief? {
        try db.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT json, inputHash, model, createdAt FROM day_brief WHERE day = ? AND accountId = ?",
                                             arguments: [day, accountId]),
                  let brief = try? JSONDecoder().decode(DayBrief.self, from: Data((row["json"] as String).utf8)) else { return nil }
            return StoredDayBrief(brief: brief, inputHash: row["inputHash"], model: row["model"], createdAt: row["createdAt"])
        }
    }

    /// Mood of the latest message in each of the conversations, as Claude read it at triage.
    public func tones(threadIds: [Int64]) throws -> [Int64: String] {
        guard !threadIds.isEmpty else { return [:] }
        let marks = Array(repeating: "?", count: threadIds.count).joined(separator: ",")
        return try db.read { db in
            var out: [Int64: String] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT threadId, tone FROM triage WHERE tone IS NOT NULL AND threadId IN (\(marks))",
                                        arguments: StatementArguments(threadIds)) {
                out[row["threadId"]] = row["tone"]
            }
            return out
        }
    }
}
