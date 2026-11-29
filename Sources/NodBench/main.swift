import Foundation
import NodCore

// Fills a database with synthetic mail and times the operations the UI depends on.
// Usage: nod-bench [messages] [path]

setvbuf(stdout, nil, _IOLBF, 0)
let total = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1]) ?? 300_000 : 300_000
let path = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : NSTemporaryDirectory() + "nod-bench-\(UUID().uuidString).sqlite"

func time<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
    let start = DispatchTime.now().uptimeNanoseconds
    let value = try body()
    let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    print(label.padding(toLength: 46, withPad: " ", startingAt: 0) + String(format: "%10.2f ms", ms))
    return value
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
var rng = SplitMix(state: 42)

let words = """
nabídka harmonogram faktura schůzka kickoff rozpočet termín příloha návrh wireframy košík e-shop produkty fotky \
import přístupy smlouva záloha splátka reference prezentace workshop konzultace údržba hosting doména kampaň měření \
analytika newsletter objednávka reklamace doprava sklad ceník sleva dodavatel zákazník podpora projekt úkol poznámka \
zápis výbor brigáda hřiště školka besídka oběd večeře dovolená zubař doktor účetní daně přiznání pojištění banka \
prosím děkuji posílám potřebuji můžeme zítra dnes příští týden pondělí úterý středa čtvrtek pátek dopoledne odpoledne \
potvrzuji souhlasím nesouhlasím upravit doplnit zkontrolovat odeslat schválit zaplatit domluvit připomenout
""".split(separator: " ").map(String.init)
let people = ["Radka Lípová", "Tomáš Beran", "Jana Malá", "Petr Hruška", "Klára Dušková", "Ondra Havel", "Ivana Marková",
              "David Kříž", "Petr Novotný", "Hana Veselá", "Martin Král", "Lucie Černá", "Jakub Dvořák", "Eva Svobodová"]

@MainActor func sentence(_ n: Int) -> String { (0..<n).map { _ in words.randomElement(using: &rng)! }.joined(separator: " ") }

let store = try Store(path: path)
let accounts = try ["Studio", "Osobní", "Spolek"].enumerated().map { i, n in
    try store.addAccount(Account(kind: "gmail", email: "a\(i)@example.com", name: n, color: "#2F6FED")).id!
}
let now = Int64(Date().timeIntervalSince1970)
let threadCount = total / 3
print("database: \(path)\nmessages: \(total), threads: about \(threadCount)\n")

time("ingest \(total) messages") {
    var batch: [IncomingMessage] = []
    batch.reserveCapacity(1_000)
    for i in 0..<total {
        let thread = Int.random(in: 0..<threadCount, using: &rng)
        let who = people.randomElement(using: &rng)!
        let body = sentence(Int.random(in: 40...160, using: &rng))
        batch.append(IncomingMessage(
            accountId: accounts[thread % 3], providerId: "m\(i)", providerThreadId: "t\(thread)",
            date: now - Int64.random(in: 0..<(5 * 365 * 86_400), using: &rng),
            fromName: who, fromAddr: who.lowercased().replacingOccurrences(of: " ", with: ".") + "@example.com",
            recipients: ["me@example.com"], subject: sentence(4), snippet: String(body.prefix(90)), bodyText: body,
            flags: Int.random(in: 0..<10, using: &rng) == 0 ? [.unread] : [], size: body.utf8.count))
        if batch.count == 1_000 { try! store.ingest(batch, triageSince: now - 14 * 86_400); batch.removeAll(keepingCapacity: true) }
    }
    if !batch.isEmpty { try! store.ingest(batch, triageSince: now - 14 * 86_400) }
}
print("queued for Claude (last 14 days): \(try store.pendingTriageCount())")

// Give a slice of threads a state, the way triage would.
try store.db.write { db in
    try db.execute(sql: "UPDATE thread SET state = CASE id % 4 WHEN 0 THEN 'me' WHEN 1 THEN 'them' WHEN 2 THEN 'fyi' ELSE 'done' END, topic = 'Téma ' || (id % 40) WHERE id % 5 = 0")
}
print("")

let first = try time("first page, all mail (60 rows)") { try store.threads(limit: 60) }
var cursor = ThreadCursor(after: first.last!)
try time("page 500 by cursor (after 499 pages)") {
    for _ in 0..<499 { cursor = ThreadCursor(after: try store.threads(after: cursor, limit: 60).last!) }
}
_ = try time("one deep page by cursor") { try store.threads(after: cursor, limit: 60) }
_ = try time("first page, one account") { try store.threads(ThreadFilter(accountId: accounts[1]), limit: 60) }
_ = try time("first page, state = me") { try store.threads(ThreadFilter(state: .me), limit: 60) }
_ = try time("first page, state = me, one account") { try store.threads(ThreadFilter(accountId: accounts[0], state: .me), limit: 60) }
_ = try time("first page, one topic") { try store.threads(ThreadFilter(topic: "Téma 7"), limit: 60) }
_ = try time("sidebar state counts") { try store.stateCounts() }
_ = try time("sidebar topics") { try store.topics() }
_ = try time("open one thread (messages + bodies)") { try store.messages(inThread: first[0].id) }
_ = try time("contact panel for a frequent sender") { try store.contactProfile("radka.lípová@example.com") }
let hits1 = try time("search: 'harmonogram'") { try store.search("harmonogram") }
let hits2 = try time("search: 'nabidka reference prez'") { try store.search("nabidka reference prez") }
let hits3 = try time("search: 'radka faktura', one account") { try store.search("radka faktura", accountId: accounts[0]) }
print("search hits: \(hits1.count), \(hits2.count), \(hits3.count)")
try time("ingest 200 new messages (one sync tick)") {
    try store.ingest((0..<200).map { i in
        IncomingMessage(accountId: accounts[0], providerId: "new\(i)", providerThreadId: "t\(i * 7)", date: now,
                        fromName: "Radka Lípová", fromAddr: "radka@example.com", subject: sentence(4),
                        snippet: "nová zpráva", bodyText: sentence(80), flags: [.unread])
    }, triageSince: now - 14 * 86_400)
}

try store.db.writeWithoutTransaction { try $0.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
let size = (try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
print(String(format: "\ndatabase size: %.0f MB", Double(size) / 1_048_576))
