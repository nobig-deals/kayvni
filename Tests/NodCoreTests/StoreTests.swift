import Testing
import Foundation
@testable import NodCore

private func msg(_ account: Int64, _ id: String, thread: String, date: Int64, from: String = "Radka Lípová",
                 subject: String = "Přístupy do Shoptetu", body: String = "posílám slíbené přístupy",
                 flags: MessageFlags = [.unread], inInbox: Bool = true) -> IncomingMessage {
    IncomingMessage(accountId: account, providerId: id, providerThreadId: thread, date: date, fromName: from,
                    fromAddr: "radka@example.com", recipients: ["me@example.com"], subject: subject,
                    snippet: String(body.prefix(80)), bodyText: body, flags: flags, inInbox: inInbox)
}

private func makeStore() throws -> (Store, Int64) {
    let store = try Store()
    let account = try store.addAccount(Account(kind: "gmail", email: "me@example.com", name: "Studio", color: "#2F6FED"))
    return (store, account.id!)
}

@Test func ingestGroupsMessagesIntoThreads() throws {
    let (store, a) = try makeStore()
    let r = try store.ingest([
        msg(a, "m1", thread: "t1", date: 100),
        msg(a, "m2", thread: "t1", date: 200, from: "Tomáš Beran", body: "druhá zpráva"),
        msg(a, "m3", thread: "t2", date: 150, subject: "Nabídka"),
    ])
    #expect(r.inserted == 3)
    let threads = try store.threads()
    #expect(threads.map(\.subject) == ["Přístupy do Shoptetu", "Nabídka"])
    #expect(threads[0].messageCount == 2)
    #expect(threads[0].unreadCount == 2)
    #expect(threads[0].lastDate == 200)
    #expect(threads[0].snippet == "druhá zpráva")
    #expect(threads[0].participants.contains("Tomáš Beran"))
    #expect(try store.messages(inThread: threads[0].id).map(\.text) == ["posílám slíbené přístupy", "druhá zpráva"])
}

@Test func ingestingTheSameMessageAgainOnlyRefreshesFlags() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 100)])
    let r = try store.ingest([msg(a, "m1", thread: "t1", date: 100, flags: [])])
    #expect(r == Store.IngestResult(inserted: 0, updated: 1, queuedForTriage: 0))
    let t = try store.threads()
    #expect(t.count == 1)
    #expect(t[0].messageCount == 1)
    #expect(t[0].unreadCount == 0)
}

@Test func onlyRecentInboundMailIsQueuedForClaude() throws {
    let (store, a) = try makeStore()
    let r = try store.ingest([
        msg(a, "old", thread: "t-old", date: 100),
        msg(a, "new", thread: "t-new", date: 1_000),
        msg(a, "archived", thread: "t-arch", date: 1_000, inInbox: false),
        msg(a, "draft", thread: "t-draft", date: 1_000, flags: [.draft]),
    ], triageSince: 500)
    #expect(r.queuedForTriage == 1)
    let claimed = try store.claimTriageJobs(limit: 10, now: 2_000)
    #expect(claimed.count == 1)
    #expect(try store.thread(claimed[0])?.subject == "Přístupy do Shoptetu")
    #expect(try store.claimTriageJobs(limit: 10, now: 2_000).isEmpty)
}

@Test func pagingByCursorWalksTheWholeListWithoutGapsOrRepeats() throws {
    let (store, a) = try makeStore()
    // Many threads share a timestamp, which is where naive paging breaks.
    try store.ingest((0..<250).map { msg(a, "m\($0)", thread: "t\($0)", date: Int64($0 / 10)) })
    var seen: [Int64] = []
    var cursor: ThreadCursor?
    while true {
        let page = try store.threads(after: cursor, limit: 40)
        if page.isEmpty { break }
        seen += page.map(\.id)
        cursor = ThreadCursor(after: page.last!)
    }
    #expect(seen.count == 250)
    #expect(Set(seen).count == 250)
}

@Test func searchIgnoresDiacriticsAndMatchesPrefixes() throws {
    let (store, a) = try makeStore()
    try store.ingest([
        msg(a, "m1", thread: "t1", date: 100, subject: "Nabídka na web", body: "v příloze posílám nabídku na konfigurátor"),
        msg(a, "m2", thread: "t2", date: 200, subject: "Oběd", body: "platí ta jedna v bistru?"),
    ])
    #expect(try store.search("nabidka konfig").map(\.subject) == ["Nabídka na web"])
    #expect(try store.search("OBED").map(\.subject) == ["Oběd"])
    #expect(try store.search("radka").count == 2)          // sender is indexed
    #expect(try store.search("neexistuje").isEmpty)
    #expect(try store.search("\"; DROP").isEmpty)           // punctuation never reaches FTS syntax
}

@Test func triageMovesThreadIntoItsStateAndActingMovesItOn() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 1_000)], triageSince: 0)
    let id = try store.threads()[0].id
    let proposal = Proposal(kind: .reply, label: "Odeslat odpověď", summary: "Poděkovat a přiložit harmonogram.", draft: "Ahoj Radko", why: "Slíbil jsi ho do pátku.")
    try store.saveTriage(TriageRecord(threadId: id, state: .me, chip: "Chce odpověď", gist: "Radka chce harmonogram",
                                      points: ["Posílá přístupy"], proposal: proposal, topic: "Lípa & syn",
                                      model: "test", promptVersion: 1, inputHash: "h"))
    var row = try #require(try store.thread(id))
    #expect(row.state == .me)
    #expect(row.gist == "Radka chce harmonogram")
    #expect(row.proposal != nil)
    #expect(try store.stateCounts() == [.me: 1])
    #expect(try store.topics().map(\.name) == ["Lípa & syn"])
    #expect(try store.threads(ThreadFilter(state: .me)).count == 1)
    #expect(try store.pendingTriageCount() == 0)
    #expect(try store.triage(forThread: id)?.proposalValue == proposal)

    try store.markActed(threadId: id, newState: .done)
    row = try #require(try store.thread(id))
    #expect(row.state == .done)
    #expect(row.proposal == nil)
    #expect(try store.stateCounts().isEmpty)
}

@Test func aNewMessageInATriagedThreadQueuesItAgain() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 1_000)], triageSince: 0)
    let id = try store.claimTriageJobs(limit: 1, now: 2_000)[0]
    try store.saveTriage(TriageRecord(threadId: id, state: .done, chip: "Vyřízeno", gist: "g", points: [], proposal: nil,
                                      topic: nil, model: "test", promptVersion: 1, inputHash: "h"))
    try store.ingest([msg(a, "m2", thread: "t1", date: 3_000)], triageSince: 0)
    #expect(try store.claimTriageJobs(limit: 1, now: 4_000) == [id])
}

@Test func failedJobsAreRetriedLaterAndGiveUpEventually() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 1_000)], triageSince: 0)
    let now = Int64(Date().timeIntervalSince1970)
    let id = try store.claimTriageJobs(limit: 1, now: now)[0]
    try store.failTriageJob(threadId: id, error: "429", retryAfter: 60, maxAttempts: 2)
    #expect(try store.claimTriageJobs(limit: 1, now: now).isEmpty)          // not yet
    #expect(try store.claimTriageJobs(limit: 1, now: now + 120) == [id])    // second attempt
    try store.failTriageJob(threadId: id, error: "429", retryAfter: 60, maxAttempts: 2)
    #expect(try store.claimTriageJobs(limit: 1, now: now + 10_000).isEmpty) // gave up
}

@Test func removingAnAccountTakesItsMailOutOfSearchToo() throws {
    let (store, a) = try makeStore()
    let other = try store.addAccount(Account(kind: "gmail", email: "b@example.com", name: "Osobní", color: "#9A5BD0")).id!
    try store.ingest([msg(a, "m1", thread: "t1", date: 100, subject: "Nabídka"), msg(other, "m2", thread: "t2", date: 200, subject: "Nabídka domů")])
    try store.removeAccount(a)
    #expect(try store.threads().map(\.subject) == ["Nabídka domů"])
    #expect(try store.search("nabidka").map(\.subject) == ["Nabídka domů"])
}

@Test func eventsAreSavedEditedListedByTimeAndDeleted() throws {
    let (store, a) = try makeStore()
    var meeting = try store.saveEvent(CalendarEvent(accountId: a, title: "Meeting s Petrem", start: 1_000, end: 4_600, location: "Kancelář",
                                                    video: "meet", attendees: [Attendee(name: "Petr Hruška", email: "petr@example.com")]))
    try store.saveEvent(CalendarEvent(accountId: a, title: "Dřív", start: 100, end: 200))
    #expect(try store.events(from: 0, to: 10_000).map(\.title) == ["Dřív", "Meeting s Petrem"])
    #expect(try store.events(from: 300, to: 1_500).map(\.title) == ["Meeting s Petrem"])     // only what overlaps
    #expect(try store.events(from: 0, to: 10_000)[1].attendees == [Attendee(name: "Petr Hruška", email: "petr@example.com")])

    meeting.title = "Meeting s Petrem a Janou"
    meeting.attendees.append(Attendee(name: "Jana Malá"))
    meeting.latitude = 50.08; meeting.longitude = 14.43
    try store.saveEvent(meeting)
    let saved = try store.events(from: 0, to: 10_000)[1]
    #expect(saved.title == "Meeting s Petrem a Janou")
    #expect(saved.attendees.map(\.name) == ["Petr Hruška", "Jana Malá"])
    #expect(saved.latitude == 50.08)
    #expect(saved.video == "meet")

    try store.deleteEvent(meeting.id!)
    #expect(try store.events(from: 0, to: 10_000).map(\.title) == ["Dřív"])
}

@Test func anEventKnownToTheProviderIsKeptAsATombstoneWhenDeleted() throws {
    let (store, a) = try makeStore()
    var e = CalendarEvent(accountId: a, title: "Ze serveru", start: 100, end: 200)
    e.providerId = "google-1"
    let id = try store.saveEvent(e).id!
    try store.deleteEvent(id)
    #expect(try store.events(from: 0, to: 1_000).isEmpty)
    #expect(try store.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event WHERE deleted = 1 AND dirty = 1") } == 1)
}

@Test func contactsComeFromReceivedMailMostFrequentFirst() throws {
    let (store, a) = try makeStore()
    func from(_ id: String, _ name: String, _ addr: String, flags: MessageFlags = []) -> IncomingMessage {
        IncomingMessage(accountId: a, providerId: id, providerThreadId: id, date: 100, fromName: name, fromAddr: addr, subject: "s", snippet: "", bodyText: "b", flags: flags)
    }
    try store.ingest([from("1", "Petr Hruška", "petr@hruska.example"), from("2", "Petr Hruška", "Petr@hruska.example"),
                      from("3", "Petr Novotný", "novotny@example.com"), from("4", "Radka Lípová", "radka@example.com"),
                      from("5", "Michal", "me@example.com", flags: [.sent])])
    #expect(try store.contacts(matching: "petr").map(\.name) == ["Petr Hruška", "Petr Novotný"])
    #expect(try store.contacts(matching: "petr")[0].messages == 2)
    #expect(try store.contacts(matching: "radk").map(\.email) == ["radka@example.com"])
    #expect(try store.contacts(matching: "michal").isEmpty)       // the owner's own sent mail is not a contact
}

@Test func draftsAreKeptEditedQueuedAndDeleted() throws {
    let (store, a) = try makeStore()
    var d = try store.saveDraft(Draft(accountId: a, recipients: "radka@example.com", subject: "Harmonogram", body: "Ahoj"))
    #expect(try store.drafts().map(\.subject) == ["Harmonogram"])
    d.body = "Ahoj Radko"
    d.state = "queued"
    try store.saveDraft(d)
    let saved = try store.drafts(accountId: a)
    #expect(saved.count == 1)
    #expect(saved[0].body == "Ahoj Radko")
    #expect(saved[0].state == "queued")
    try store.deleteDraft(d.id!)
    #expect(try store.drafts().isEmpty)
    #expect(Draft(accountId: a, body: "jen podpis").isBlank)
}

@Test func eachAccountHasItsOwnSignature() throws {
    let (store, a) = try makeStore()
    let b = try store.addAccount(Account(kind: "gmail", email: "b@example.com", name: "Osobní", color: "#9A5BD0")).id!
    #expect(try store.signature(accountId: a) == "")
    try store.setSignature("Michal, Studio", accountId: a)
    try store.setSignature("M.", accountId: b)
    try store.setSignature("Michal, nové studio", accountId: a)
    #expect(try store.signature(accountId: a) == "Michal, nové studio")
    #expect(try store.signature(accountId: b) == "M.")
}

@Test func spamAndTrashStayOutOfTheNormalLists() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 100, subject: "Výhra"), msg(a, "m2", thread: "t2", date: 200, subject: "Nabídka"),
                      msg(a, "m3", thread: "t3", date: 300, subject: "Newsletter")])
    let ids = Dictionary(uniqueKeysWithValues: try store.threads().map { ($0.subject, $0.id) })
    try store.setCategory(ids["Výhra"]!, .spam, byUser: true)
    try store.setCategory(ids["Newsletter"]!, .newsletter, byUser: false)
    try store.setTrashed(ids["Nabídka"]!, true)
    #expect(try store.threads().map(\.subject) == ["Newsletter"])
    #expect(try store.threads(ThreadFilter(category: .spam)).map(\.subject) == ["Výhra"])
    #expect(try store.threads(ThreadFilter(trashed: true)).map(\.subject) == ["Nabídka"])
    #expect(try store.search("nabidka").isEmpty)
    #expect(try store.unreadByCategory() == [.spam: 1, .newsletter: 1])
}

@Test func triageDoesNotOverwriteAKindTheOwnerChose() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 100)])
    let id = try store.threads()[0].id
    try store.setCategory(id, .important, byUser: true)
    try store.saveTriage(TriageRecord(threadId: id, state: .fyi, chip: "c", gist: "g", points: [], proposal: nil, topic: nil,
                                      category: .newsletter, model: "t", promptVersion: 1, inputHash: "h"))
    #expect(try store.thread(id)?.category == .important)
    try store.setCategory(id, nil, byUser: false)
    try store.saveTriage(TriageRecord(threadId: id, state: .fyi, chip: "c", gist: "g", points: [], proposal: nil, topic: nil,
                                      category: .newsletter, model: "t", promptVersion: 1, inputHash: "h2"))
    #expect(try store.thread(id)?.category == .newsletter)
}

@Test func aSenderRuleFilesNewMailWithoutAskingClaude() throws {
    let (store, a) = try makeStore()
    try store.setSenderRule("Radka@Example.com", .newsletter)
    let r = try store.ingest([msg(a, "m1", thread: "t1", date: 1_000)], triageSince: 0)
    #expect(r.queuedForTriage == 0)
    #expect(try store.threads()[0].category == .newsletter)
    try store.setSenderRule("radka@example.com", .important)
    let r2 = try store.ingest([msg(a, "m2", thread: "t2", date: 1_000)], triageSince: 0)
    #expect(r2.queuedForTriage == 1)          // important mail still needs Claude's reading
    #expect(try store.senderRules().map(\.address) == ["radka@example.com"])
    #expect(try store.senderRules().first?.category == .important)
    try store.setSenderRule("radka@example.com", nil)
    #expect(try store.senderRules().isEmpty)
}

@Test func archiveTrashReadAndUndo() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 100), msg(a, "m2", thread: "t1", date: 200)])
    let id = try store.threads()[0].id
    let before = try #require(try store.snapshot(id))
    try store.archive(id)
    #expect(try store.thread(id)?.state == .done)
    try store.setTrashed(id, true)
    #expect(try store.threads().isEmpty)
    try store.restore(before)
    #expect(try store.threads().map(\.id) == [id])
    #expect(try store.thread(id)?.state == nil)
    try store.setRead(id, true)
    #expect(try store.thread(id)?.unreadCount == 0)
    try store.setRead(id, false)
    #expect(try store.thread(id)?.unreadCount == 1)
    #expect(try store.lastSender(id)?.address == "radka@example.com")
}

@Test func feedbackIsKeptNewestFirst() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 100)])
    let id = try store.threads()[0].id
    try store.addFeedback(Feedback(threadId: id, sender: "Radka", subject: "s", aiState: "fyi", aiCategory: "normal", userState: "me", userCategory: nil))
    try store.addFeedback(Feedback(threadId: id, sender: "Radka", subject: "s", aiState: "me", aiCategory: nil, userState: nil, userCategory: "important", note: "klienti jsou důležití"))
    #expect(try store.corrections().map(\.note) == ["klienti jsou důležití", ""])
    #expect(try store.correctionCount() == 2)
    try store.clearCorrections()
    #expect(try store.corrections().isEmpty)
}

@Test func theIncomingQueueShowsWhatWaitsIsReadAndFailed() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 1_000), msg(a, "m2", thread: "t2", date: 900), msg(a, "m3", thread: "t3", date: 100)], triageSince: 500)
    let ids = Dictionary(uniqueKeysWithValues: try store.threads().map { ($0.lastDate, $0.id) })
    #expect(try store.threads(ThreadFilter(queue: true)).map(\.lastDate) == [1_000, 900])   // the old one never went to Claude
    #expect(try store.queueCounts() == ["pending": 2])

    let now = Int64(Date().timeIntervalSince1970)
    let first = try store.claimTriageJobs(limit: 1, now: now)[0]
    #expect(try store.thread(first)?.jobStatus == "running")
    try store.failTriageJob(threadId: first, error: "Claude API 500", retryAfter: 60, maxAttempts: 1)
    #expect(try store.thread(first)?.jobStatus == "failed")
    #expect(try store.thread(first)?.jobError == "Claude API 500")
    #expect(try store.queueCounts() == ["pending": 1, "failed": 1])

    try store.enqueueTriage(first)
    try store.enqueueTriage(ids[100]!)
    #expect(try store.queueCounts() == ["pending": 3])
    #expect(try store.claimTriageJobs(limit: 2, now: now).count == 2)   // the two re-queued ones go first
    try store.requeueInterrupted()
    #expect(try store.queueCounts() == ["pending": 3])
    #expect(try store.thread(ids[900]!)?.isInQueue == true)
}

@Test func aContactProfileGathersMailTopicsAndMeetings() throws {
    let (store, a) = try makeStore()
    try store.ingest([
        msg(a, "m1", thread: "t1", date: 100, subject: "Harmonogram"),
        msg(a, "m2", thread: "t1", date: 300, from: "Michal", subject: "Re: Harmonogram", flags: [.sent]),
        msg(a, "m3", thread: "t2", date: 500, subject: "Fotky"),
        IncomingMessage(accountId: a, providerId: "m4", providerThreadId: "t3", date: 600, fromName: "Jana Malá", fromAddr: "jana@example.com",
                        subject: "Reference", snippet: "", bodyText: "b"),
    ], triageSince: 0)
    let t2 = try store.threads().first { $0.subject == "Fotky" }!.id
    try store.saveTriage(TriageRecord(threadId: t2, state: .them, chip: "Slíbila fotky", gist: "Radka slíbila fotky", points: [], proposal: nil,
                                      topic: "Lípa & syn", model: "t", promptVersion: 1, inputHash: "h"))
    try store.saveEvent(CalendarEvent(accountId: a, title: "Kickoff", start: 2_000, end: 3_000, attendees: [Attendee(name: "Radka Lípová", email: "RADKA@example.com")]))
    try store.saveEvent(CalendarEvent(accountId: a, title: "Minule", start: 10, end: 20, attendees: [Attendee(name: "Radka Lípová", email: "radka@example.com")]))
    try store.saveEvent(CalendarEvent(accountId: a, title: "Bez ní", start: 2_000, end: 3_000))
    try store.saveContactNote(ContactNote(address: "Radka@Example.com", summary: "Majitelka e-shopu.", facts: ["Tyká si s tebou."], messageCount: 2, model: "t"))

    let p = try #require(try store.contactProfile("radka@example.com", now: 1_000))
    #expect(p.name == "Radka Lípová")
    #expect(p.received == 2)
    #expect(p.sent == 1)
    #expect(p.first == 100 && p.last == 500)
    #expect(p.accountIds == [a])
    #expect(p.open.map(\.gist) == ["Radka slíbila fotky"])
    #expect(p.topics == ["Lípa & syn"])
    #expect(p.events.map(\.title) == ["Kickoff", "Minule"])
    #expect(p.note?.factList == ["Tyká si s tebou."])
    #expect(try store.personMessages("radka@example.com").map(\.subject) == ["Fotky", "Re: Harmonogram", "Harmonogram"])
    #expect(try store.contactProfile("nikdo@example.com") == nil)
}

@Test func contactStatsCountMonthsRepliesStartsAndColleagues() throws {
    let (store, a) = try makeStore()
    let now: Int64 = 1_795_510_800                      // 24 November 2026
    func m(_ id: String, _ thread: String, _ ago: Int64, owner: Bool = false, from: String = "Radka Lípová", addr: String = "radka@lipa.example", body: String) -> IncomingMessage {
        IncomingMessage(accountId: a, providerId: id, providerThreadId: thread, date: now - ago, fromName: owner ? "Michal" : from,
                        fromAddr: owner ? "me@example.com" : addr, subject: "s", snippet: "", bodyText: body, flags: owner ? [.sent] : [])
    }
    try store.ingest([
        m("1", "t1", 3 * 86_400, body: "Ahoj, máš to?\nRadka Lípová, +420 123 455 902"),
        m("2", "t1", 3 * 86_400 - 3_600, owner: true, body: "Ahoj, pošlu zítra."),
        m("3", "t2", 70 * 86_400, owner: true, body: "Ahoj Radko, posílám návrh."),
        m("4", "t2", 70 * 86_400 - 1_800, body: "Díky, mrknu na to."),
        m("5", "t3", 10 * 86_400, from: "Tomáš Beran", addr: "tomas@lipa.example", body: "Dobrý den"),
    ])
    let t1 = try store.threads().first { $0.lastDate == now - 3 * 86_400 + 3_600 }!.id
    try store.saveTriage(TriageRecord(threadId: t1, state: .me, chip: "c", gist: "g", points: [], proposal: nil, topic: nil, tone: .urgent,
                                      model: "t", promptVersion: 1, inputHash: "h"))
    let s = try store.contactStats("radka@lipa.example", now: now)
    #expect(s.monthly.reduce(0, +) == 4)
    #expect(s.monthly[11] == 2)                        // this month
    #expect(s.theirReply == 1_800)
    #expect(s.yourReply == 3_600)
    #expect(s.startedByThem == 1 && s.startedByYou == 1)
    #expect(s.phone == "+420 123 455 902")
    #expect(s.formality == Formality.Reading(them: .ty, you: .ty))
    #expect(s.tones == [.urgent])
    #expect(s.domain == "lipa.example")
    #expect(s.colleagues.map(\.name) == ["Tomáš Beran"])
    #expect(s.lastFromThem == now - 3 * 86_400)
}

@Test func aProposedEventBecomesAnIntervalAndRemembersItsThread() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Prague")!
    let e = ProposedEvent(title: "Besídka", date: "2026-12-16", start: "16:00", durationMinutes: 90)
    let span = try #require(e.interval(in: cal))
    #expect(span.end - span.start == 90 * 60)
    #expect(Date(timeIntervalSince1970: TimeInterval(span.start)).formatted(.iso8601) == "2026-12-16T15:00:00Z")
    #expect(ProposedEvent(title: "x", date: "16. 12.", start: "16:00", durationMinutes: 30).interval(in: cal) == nil)

    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 100)])
    let id = try store.threads()[0].id
    let saved = try store.saveEvent(CalendarEvent(accountId: a, title: "Besídka", start: span.start, end: span.end, threadId: id))
    try store.saveEvent(CalendarEvent(accountId: a, title: "Jiná", start: span.start, end: span.end))
    #expect(try store.events(forThread: id).map(\.title) == ["Besídka"])
    try store.deleteEvent(saved.id!)
    #expect(try store.events(forThread: id).isEmpty)
}

@Test func bodiesReadInTheWrongCharsetGetTheirLettersBack() throws {
    #expect(Mojibake.repair("DobrĂ˝ den, v rĂˇmcovĂ© smlouvÄ›") == "Dobrý den, v rámcové smlouvě")
    #expect(Mojibake.repair("Dobrý den, v rámcové smlouvě") == nil)
    #expect(Mojibake.repair("Grüße aus Österreich, Ä") == nil)
    // Read as latin-2, with a correct letter from an HTML entity in the middle.
    let latin2 = String(data: Data("Prosím o účast – testování".utf8), encoding: .isoLatin2)!
    #expect(Mojibake.repair(latin2.replacingOccurrences(of: "o ", with: "o č ")) == "Prosím o č účast – testování")

    let store = try Store()
    let account = try store.addAccount(Account(kind: "gmail", email: "me@example.com", name: "Já", color: "#2F6FED"))
    try store.ingest([msg(account.id!, "m1", thread: "t1", date: 1_795_000_000, body: "DobrĂ˝ den, posĂ­lĂˇm smlouvu")], triageSince: 0)
    let fixed = try store.db.write { try Store.repairMojibake($0) }
    #expect(fixed == 1)
    let thread = try #require(try store.search("smlouvu").first)
    #expect(try store.messages(inThread: thread.id).first?.text == "Dobrý den, posílám smlouvu")
    #expect(try store.search("posilam").count == 1)
    #expect(try store.db.write { try Store.repairMojibake($0) } == 0)
}

@Test func aDayBriefIsKeptPerDayAndAccountAndReplaced() throws {
    let (store, _) = try makeStore()
    let first = DayBrief(headline: "Klidný den.", highlights: ["Odpověz Petrovi"], priorities: [.init(threadId: 1, tag: "Čeká 2 dny", why: "Čeká.")], meetings: [], followups: [])
    try store.saveDayBrief(first, day: "2026-12-06", accountId: 0, inputHash: "a", model: "claude-sonnet-5-5", now: 100)
    try store.saveDayBrief(DayBrief(headline: "Jen jeden účet.", highlights: [], priorities: [], meetings: [], followups: []),
                           day: "2026-12-06", accountId: 2, inputHash: "b", model: "claude-sonnet-5-5", now: 100)
    #expect(try store.dayBrief(day: "2026-12-06", accountId: 0) == StoredDayBrief(brief: first, inputHash: "a", model: "claude-sonnet-5-5", createdAt: 100))
    #expect(try store.dayBrief(day: "2026-12-07", accountId: 0) == nil)

    let second = DayBrief(headline: "Plný den.", highlights: [], priorities: [], meetings: [.init(eventId: 4, note: "Připrav podklady.", threadIds: [1])], followups: [])
    try store.saveDayBrief(second, day: "2026-12-06", accountId: 0, inputHash: "c", model: "claude-opus-5-5", now: 200)
    #expect(try store.dayBrief(day: "2026-12-06", accountId: 0)?.brief == second)
    #expect(try store.dayBrief(day: "2026-12-06", accountId: 2)?.brief.headline == "Jen jeden účet.")

    // A brief of a later day clears those older than two weeks.
    try store.saveDayBrief(first, day: "2026-12-25", accountId: 0, inputHash: "d", model: "claude-sonnet-5-5")
    #expect(try store.dayBrief(day: "2026-12-06", accountId: 0) == nil)
}

@Test func aMessageKeepsItsHTMLNextToTheText() throws {
    let (store, a) = try makeStore()
    var rich = msg(a, "m1", thread: "t1", date: 100, body: "Ahoj Radko")
    rich.bodyHTML = Data("<p>Ahoj <b>Radko</b></p>".utf8)
    try store.ingest([rich, msg(a, "m2", thread: "t1", date: 200, body: "jen text")])
    let messages = try store.messages(inThread: try store.threads()[0].id)
    #expect(messages.map(\.hasHTML) == [true, false])
    #expect(try store.messageHTML(messages[0].id) == "<p>Ahoj <b>Radko</b></p>")
    #expect(try store.messageHTML(messages[1].id) == nil)
}

@Test func aMessageIsQuestionedBeforeSendingOnlyForWhatTheOwnerWrote() {
    #expect(SendCheck.problems(subject: "Nabídka", body: "Dobrý den,\nposílám shrnutí.") == [])
    #expect(SendCheck.problems(subject: " ", body: "Ahoj") == [.noSubject])
    #expect(SendCheck.problems(subject: "Nabídka", body: "V příloze posílám nabídku.") == [.attachment("V příloze")])
    #expect(SendCheck.problems(subject: "Nabídka", body: "Posílám nabidka-2026.pdf k podpisu") == [.attachment("nabidka-2026.pdf")])
    #expect(SendCheck.problems(subject: "Nabídka", body: "Uvedu příklad: tři kusy.") == [])
    // The quoted message and the signature are not the owner's words.
    let reply = "Díky, souhlasím.\n\nRadka Lípová\nvíce v příloze katalogu\n\nDne 3. 12. Tomáš Beran napsal(a):\n> přikládám smlouvu\n> smlouva.pdf"
    #expect(SendCheck.problems(subject: "Re: Smlouva", body: reply, signature: "Radka Lípová\nvíce v příloze katalogu") == [])
}

@Test func aSnoozedThreadLeavesItsListAndComesBackOnTop() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 100), msg(a, "m2", thread: "t2", date: 200, subject: "Nabídka")])
    let old = try #require(try store.threads().last)
    try store.setState(old.id, .me)
    try store.snooze(old.id, until: 1_000)
    #expect(try store.threads(ThreadFilter(state: .me)).isEmpty)
    #expect(try store.stateCounts()[.me] == nil)
    #expect(try store.threads(ThreadFilter(snoozed: true)).map(\.id) == [old.id])
    #expect(try store.threads().count == 2)
    #expect(try store.snoozedCount() == 1)

    #expect(try store.wakeSnoozed(now: 999) == 0)
    #expect(try store.wakeSnoozed(now: 1_000) == 1)
    let back = try #require(try store.threads(ThreadFilter(state: .me)).first)
    #expect(back.id == old.id && back.note == "woke" && back.snoozedUntil == nil && back.lastDate == 1_000)
    #expect(try store.threads().first?.id == old.id)

    // New mail from the other side ends a snooze at once.
    try store.snooze(old.id, until: 5_000)
    try store.ingest([msg(a, "m3", thread: "t1", date: 2_000, body: "ještě jedna věc")])
    #expect(try store.thread(old.id)?.snoozedUntil == nil)
}

@Test func aReplyReminderBringsBackOnlyAnUnansweredThread() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 100, flags: [.sent]), msg(a, "m2", thread: "t2", date: 100, subject: "Nabídka", flags: [.sent])])
    let ids = Dictionary(uniqueKeysWithValues: try store.threads().map { ($0.subject, $0.id) })
    let silent = try #require(ids["Přístupy do Shoptetu"]), answered = try #require(ids["Nabídka"])
    for (thread, id) in [("t1", silent), ("t2", answered)] {
        try store.setState(id, .them)
        try store.setReplyReminder(accountId: a, providerThreadId: thread, dueAt: 1_000, sentAt: 100)
    }
    #expect(try store.replyReminder(threadId: silent) == 1_000)
    try store.ingest([msg(a, "m3", thread: "t2", date: 500, subject: "Nabídka", body: "díky, beru")])

    #expect(try store.fireReplyReminders(now: 900) == 0)
    #expect(try store.replyReminder(threadId: answered) == nil)
    #expect(try store.fireReplyReminders(now: 1_000) == 1)
    let back = try #require(try store.thread(silent))
    #expect(back.state == .me && back.note == "noReply" && back.lastDate == 1_000)
    #expect(try store.thread(answered)?.state == .them)
    #expect(try store.replyReminder(threadId: silent) == nil)
}

@Test func snoozeChoicesLandOnTheRightMorning() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Prague")!
    func day(_ d: Int, _ h: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h))! }
    // 7 December 2026 is a Monday.
    #expect(Snooze.laterToday.date(now: day(7, 10), calendar: calendar) == day(7, 18))
    #expect(Snooze.laterToday.date(now: day(7, 17), calendar: calendar) == nil)
    #expect(Snooze.tomorrow.date(now: day(7, 10), calendar: calendar) == day(8, 8))
    #expect(Snooze.weekend.date(now: day(7, 10), calendar: calendar) == day(12, 9))
    #expect(Snooze.weekend.date(now: day(12, 10), calendar: calendar) == nil)
    #expect(Snooze.nextWeek.date(now: day(7, 10), calendar: calendar) == day(14, 8))
    #expect(Snooze.nextWeek.date(now: day(11, 10), calendar: calendar) == day(14, 8))
    #expect(Snooze.nextWeek.date(now: day(13, 10), calendar: calendar) == day(14, 8))
}

@Test func aMailingListOffersItsWayOutUntilTheOwnerTakesIt() throws {
    let (store, a) = try makeStore()
    var letter = msg(a, "m1", thread: "t1", date: 100, from: "Lípa a syn")
    letter.unsubscribe = Unsubscribe(url: "https://lipa-a-syn.example/u/1", oneClick: true)
    try store.ingest([letter, msg(a, "m2", thread: "t2", date: 200, subject: "Nabídka"), msg(a, "m3", thread: "t3", date: 300, subject: "Jiná", flags: [.sent])])
    let ids = Dictionary(uniqueKeysWithValues: try store.threads().map { ($0.subject, $0.id) })
    let list = try #require(ids["Přístupy do Shoptetu"])
    let offer = try #require(try store.unsubscribeOffer(forThread: list))
    #expect(offer.how.oneClick && offer.address == "radka@example.com" && offer.doneAt == nil)
    #expect(try store.unsubscribeOffer(forThread: try #require(ids["Nabídka"])) == nil)
    // Mail stored with the current reading is not read again.
    #expect(try store.messagesToScan(inThread: list).isEmpty)

    try store.markUnsubscribed("Radka@example.com", at: 500)
    #expect(try store.unsubscribeOffer(forThread: list)?.doneAt == 500)
    #expect(try store.inboxThreads(fromSender: "radka@example.com").count == 2)

    // A second reading from the provider fills in older mail.
    try store.db.write { try $0.execute(sql: "UPDATE message SET scanned = 0, unsubscribe = NULL") }
    #expect(try store.messagesToScan(inThread: list) == ["m1"])
    try store.saveScan([letter])
    #expect(try store.unsubscribeOffer(forThread: list)?.how.url == "https://lipa-a-syn.example/u/1")
    #expect(try store.messagesToScan(inThread: list).isEmpty)
}

@Test func anInvitationFindsItsEventAndKeepsTheAnswer() throws {
    let (store, a) = try makeStore()
    var first = msg(a, "m1", thread: "t1", date: 100)
    first.invite = Invite(uid: "abc@google.com", title: "Kick-off", start: 5_000, end: 8_600, attendees: 3)
    var moved = msg(a, "m2", thread: "t1", date: 200)
    moved.invite = Invite(uid: "abc@google.com", title: "Kick-off", start: 9_000, end: 12_600, attendees: 3)
    try store.ingest([first, moved])
    let thread = try #require(try store.threads().first)
    // A later update replaces the invitation before it.
    #expect(try store.invite(forThread: thread.id)?.start == 9_000)

    // The event is found by the shared id, and, for an event mirrored before that id was stored, by Google's own id.
    let event = try store.saveEvent(CalendarEvent(accountId: a, providerId: "primary|abc", title: "Kick-off", start: 9_000, end: 12_600, myResponse: "needsAction"))
    #expect(try store.event(icalUID: "abc@google.com", accountId: a)?.id == event.id)
    let other = try store.saveEvent(CalendarEvent(accountId: a, providerId: "primary|x1", title: "Porada", start: 9_000, end: 10_000, icalUID: "outlook-77"))
    #expect(try store.event(icalUID: "outlook-77", accountId: a)?.id == other.id)
    #expect(try store.event(icalUID: "nobody", accountId: a) == nil)

    // A declined event leaves the calendar but its invitation still finds it.
    try store.setMyResponse(event.id!, "declined")
    #expect(try store.events(from: 0, to: 20_000).map(\.title) == ["Porada"])
    #expect(try store.event(icalUID: "abc@google.com", accountId: a)?.myResponse == "declined")
}

@Test func aFailedThreadTheOwnerArchivedLeavesTheIncomingQueue() throws {
    let (store, a) = try makeStore()
    try store.ingest([msg(a, "m1", thread: "t1", date: 1_000), msg(a, "m2", thread: "t2", date: 900)], triageSince: 0)
    let first = try store.claimTriageJobs(limit: 1)[0]
    try store.failTriageJob(threadId: first, error: "blank triage", retryAfter: 60, maxAttempts: 1)
    #expect(try store.threads(ThreadFilter(queue: true)).count == 2)
    let before = try #require(try store.snapshot(first))

    try store.archive(first)
    #expect(try store.threads(ThreadFilter(queue: true)).map(\.id).contains(first) == false)
    #expect(try store.queueCounts() == ["pending": 1])

    try store.restore(before)   // taking the archive back brings the failed one back too
    #expect(try store.queueCounts() == ["pending": 1, "failed": 1])
}

@Test func aSenderWithoutReplyLosesItsProposedReplies() throws {
    let (store, a) = try makeStore()
    func mail(_ id: String, from: String) -> IncomingMessage {
        IncomingMessage(accountId: a, providerId: id, providerThreadId: "t-\(id)", date: 1_000, fromName: "", fromAddr: from,
                        subject: id, snippet: "", bodyText: "Nový komentář k úkolu.")
    }
    try store.ingest([mail("a", from: "Notifikace@ukoly.example.com"), mail("b", from: "info@mail.ukoly.example.com"),
                      mail("c", from: "jana@example.org")], triageSince: 0)
    let ids = Dictionary(uniqueKeysWithValues: try store.threads().map { ($0.subject, $0.id) })
    let reply = Proposal(kind: .reply, label: "Odeslat odpověď", summary: "Odpovědět na komentář.", draft: "Díky")
    for id in ids.values {
        try store.saveTriage(TriageRecord(threadId: id, state: .me, chip: "", gist: "Komentář k úkolu", points: [], proposal: reply,
                                          topic: nil, model: "test", promptVersion: 1, inputHash: "h"))
    }
    #expect(Store.ownDomain(of: "info@mail.ukoly.example.com") == "mail.ukoly.example.com")
    #expect(Store.ownDomain(of: "jana@gmail.com") == nil)   // each address there is another person

    // One address: only its conversation changes.
    let taken = try store.setNoReply("notifikace@ukoly.example.com", true)
    #expect(taken.map(\.threadId) == [ids["a"]!])
    #expect(try store.triage(forThread: ids["a"]!)?.proposal == nil)
    #expect(try store.triage(forThread: ids["a"]!)?.state == .me)   // the owner may still have to act elsewhere
    #expect(try store.triage(forThread: ids["b"]!)?.proposalValue?.kind == .reply)
    #expect(try store.noReplyRule(forThread: ids["b"]!) == nil)

    // The whole domain covers the addresses under it, and nobody else.
    try store.setNoReply("ukoly.example.com", true)
    #expect(try store.noReplyRule(forThread: ids["b"]!) == "ukoly.example.com")
    #expect(try store.triage(forThread: ids["b"]!)?.proposal == nil)
    #expect(try store.noReplyRule(forThread: ids["c"]!) == nil)
    #expect(try store.triage(forThread: ids["c"]!)?.proposalValue?.kind == .reply)

    // Taking the rule back restores what was proposed.
    try store.setNoReply("notifikace@ukoly.example.com", false)
    try store.setNoReply("ukoly.example.com", false)
    for record in taken { try store.saveTriage(record) }
    #expect(try store.noReplySenders().isEmpty)
    #expect(try store.triage(forThread: ids["a"]!)?.proposalValue?.kind == .reply)
}
