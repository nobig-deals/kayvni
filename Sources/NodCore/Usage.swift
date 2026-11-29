import Foundation
import GRDB

/// One billed call to the Claude API: what it was for, which model answered, and the tokens it used.
public struct UsageEvent: Sendable, Hashable {
    public var date: Int64
    /// The model that answered (after a server-side fallback this can differ from the one asked for).
    public var model: String
    /// "triage", "person" or "event".
    public var purpose: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheWriteTokens: Int
    public var cacheReadTokens: Int

    public init(date: Int64 = Int64(Date().timeIntervalSince1970), model: String, purpose: String,
                inputTokens: Int, outputTokens: Int, cacheWriteTokens: Int = 0, cacheReadTokens: Int = 0) {
        self.date = date; self.model = model; self.purpose = purpose
        self.inputTokens = inputTokens; self.outputTokens = outputTokens
        self.cacheWriteTokens = cacheWriteTokens; self.cacheReadTokens = cacheReadTokens
    }

    /// Everything the model read, cached or not. Haiku's price tier depends on it.
    public var promptTokens: Int { inputTokens + cacheWriteTokens + cacheReadTokens }
    public var totalTokens: Int { promptTokens + outputTokens }
}

/// Claude API list prices in USD per million tokens, from platform.claude.com/docs/en/about-claude/pricing (read 2026-11-29).
/// Cache writes use the 5-minute price, the only cache lifetime the app asks for.
public enum Pricing {
    public struct Rate: Sendable, Equatable {
        public var input, output, cacheWrite, cacheRead: Double
    }

    /// Longest prefix first, so a dated model id still finds its family.
    static let table: [(prefix: String, rate: Rate)] = [
        ("claude-fable-5-2", Rate(input: 8, output: 40, cacheWrite: 10, cacheRead: 0.20)),
        ("claude-opus-5-5", Rate(input: 4, output: 20, cacheWrite: 5, cacheRead: 0.20)),
        ("claude-sonnet-5-5", Rate(input: 2, output: 10, cacheWrite: 2.50, cacheRead: 0.10)),
        ("claude-haiku-5-5", Rate(input: 0.10, output: 0.50, cacheWrite: 0.125, cacheRead: 0.01)),
    ]
    /// Haiku 5.5 charges the whole request at a higher rate once the prompt passes 100,000 tokens.
    static let haikuLong = Rate(input: 0.50, output: 2.50, cacheWrite: 0.625, cacheRead: 0.05)

    public static func rate(for model: String, promptTokens: Int) -> Rate? {
        guard let rate = table.sorted(by: { $0.prefix.count > $1.prefix.count }).first(where: { model.hasPrefix($0.prefix) })?.rate else { return nil }
        if model.hasPrefix("claude-haiku-5-5"), promptTokens > 100_000 { return haikuLong }
        return rate
    }

    /// Cost of one call in USD, or nil for a model the table does not know.
    public static func cost(_ e: UsageEvent) -> Double? {
        guard let r = rate(for: e.model, promptTokens: e.promptTokens) else { return nil }
        let micro = Double(e.inputTokens) * r.input + Double(e.outputTokens) * r.output
            + Double(e.cacheWriteTokens) * r.cacheWrite + Double(e.cacheReadTokens) * r.cacheRead
        return micro / 1_000_000
    }
}

/// Sums over a period.
public struct UsageTotals: Sendable, Hashable {
    public var requests = 0
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheWriteTokens = 0
    public var cacheReadTokens = 0
    /// USD for the calls with a known price.
    public var cost = 0.0
    /// Calls whose model had no price in the table; their cost is missing from `cost`.
    public var unpriced = 0
    public init() {}
    public var totalTokens: Int { inputTokens + outputTokens + cacheWriteTokens + cacheReadTokens }

    init(row: Row) {
        requests = row["requests"] ?? 0
        inputTokens = row["input"] ?? 0
        outputTokens = row["output"] ?? 0
        cacheWriteTokens = row["cacheWrite"] ?? 0
        cacheReadTokens = row["cacheRead"] ?? 0
        cost = row["cost"] ?? 0
        unpriced = row["unpriced"] ?? 0
    }
}

extension Store {
    private static let sums = """
        COUNT(*) AS requests, SUM(inputTokens) AS input, SUM(outputTokens) AS output,
        SUM(cacheWriteTokens) AS cacheWrite, SUM(cacheReadTokens) AS cacheRead,
        SUM(cost) AS cost, SUM(cost IS NULL) AS unpriced
        """

    /// Stores the call with its price at today's rates, so a later price change does not rewrite history.
    public func recordUsage(_ e: UsageEvent) throws {
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO api_usage(date, model, purpose, inputTokens, outputTokens, cacheWriteTokens, cacheReadTokens, cost)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [e.date, e.model, e.purpose, e.inputTokens, e.outputTokens, e.cacheWriteTokens, e.cacheReadTokens, Pricing.cost(e)])
        }
    }

    /// Totals for calls made at or after `from` and before `to`.
    public func usage(from: Int64, to: Int64) throws -> UsageTotals {
        try db.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.sums) FROM api_usage WHERE date >= ? AND date < ?", arguments: [from, to])
                .map(UsageTotals.init(row:)) ?? UsageTotals()
        }
    }

    /// Totals per purpose ("triage", "person", "event"), most expensive first.
    public func usageByPurpose(from: Int64, to: Int64) throws -> [(purpose: String, totals: UsageTotals)] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT purpose, \(Self.sums) FROM api_usage WHERE date >= ? AND date < ?
                GROUP BY purpose ORDER BY SUM(cost) DESC, purpose
                """, arguments: [from, to]).map { (purpose: $0["purpose"], totals: UsageTotals(row: $0)) }
        }
    }

    /// Totals per model, most expensive first.
    public func usageByModel(from: Int64, to: Int64) throws -> [(model: String, totals: UsageTotals)] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT model, \(Self.sums) FROM api_usage WHERE date >= ? AND date < ?
                GROUP BY model ORDER BY SUM(cost) DESC, model
                """, arguments: [from, to]).map { (model: $0["model"], totals: UsageTotals(row: $0)) }
        }
    }

    /// Totals per local calendar day ("2026-11-29"), oldest first.
    public func usageByDay(from: Int64, to: Int64) throws -> [(day: String, totals: UsageTotals)] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT date(date, 'unixepoch', 'localtime') AS day, \(Self.sums) FROM api_usage WHERE date >= ? AND date < ?
                GROUP BY day ORDER BY day
                """, arguments: [from, to]).map { (day: $0["day"], totals: UsageTotals(row: $0)) }
        }
    }
}
