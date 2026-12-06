import Foundation
import Testing
import NodCore
@testable import NodSync

/// Answers requests from a routing function and records them.
final class FakeHTTP: HTTPSession, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    let route: @Sendable (URLRequest) -> (Int, String)
    init(_ route: @escaping @Sendable (URLRequest) -> (Int, String)) { self.route = route }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { log.append(request) }
        let (status, body) = route(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    var requests: [URLRequest] { lock.withLock { log } }
}

let config = GoogleClientConfig(clientId: "client.apps.googleusercontent.com", clientSecret: "secret")
let tokenOK = #"{"access_token":"fresh","expires_in":3600,"token_type":"Bearer"}"#

func session(_ http: FakeHTTP) -> GoogleSession {
    GoogleSession(config: config, refreshToken: "refresh", http: http, pause: { _ in })
}

func b64(_ s: String) -> String { Base64URL.encode(Data(s.utf8)) }

// MARK: Sign-in

@Test func signInURLUsesPKCEAndAsksForOfflineAccess() throws {
    // SHA-256 then base64url, checked against `openssl dgst -sha256 -binary | base64`.
    #expect(GoogleOAuth.challenge(for: "dBjftJeZ4CVP-mJ92K1-uYb8MspcT7NWzUSs3YGdoHk") == "-PzokJwjV8sl-WDjhpu5uUgDjH-2ANZRB155n8eb9eM")
    let url = GoogleOAuth.authURL(config: config, redirect: "http://127.0.0.1:5000", challenge: "abc", state: "s1", loginHint: nil)
    let q = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
    #expect(q["code_challenge_method"] == "S256" && q["access_type"] == "offline" && q["prompt"] == "consent")
    #expect(q["scope"]!.contains("gmail.modify") && q["scope"]!.contains("auth/calendar"))
    #expect(q["redirect_uri"] == "http://127.0.0.1:5000")

    let claims = b64(#"{"email":"michal@example.com","name":"Michal"}"#)
    #expect(GoogleOAuth.identity("h.\(claims).sig")?.email == "michal@example.com")

    let installed = Data(#"{"installed":{"client_id":"a","client_secret":"b","redirect_uris":["http://localhost"]}}"#.utf8)
    #expect(try GoogleClientConfig(downloaded: installed) == GoogleClientConfig(clientId: "a", clientSecret: "b"))
    #expect(throws: GoogleError.self) { try GoogleClientConfig(downloaded: Data(#"{"web":{"client_id":"a","client_secret":"b"}}"#.utf8)) }
}

@Test func setupLinksPointAtTheClientsProject() throws {
    let file = Data(#"{"installed":{"client_id":"123-abc.apps.googleusercontent.com","client_secret":"s","project_id":"kayvni-42"}}"#.utf8)
    let client = try GoogleClientConfig(downloaded: file)
    #expect(client.projectId == "kayvni-42")
    #expect(client.enableAPIs.absoluteString.contains("apiid=gmail.googleapis.com,calendar-json.googleapis.com&project=kayvni-42"))
    // A client saved before the project ID was kept: the client ID starts with the project number.
    let old = GoogleClientConfig(clientId: "123-abc.apps.googleusercontent.com", clientSecret: "s")
    #expect(old.enableAPIs.absoluteString.hasSuffix("project=123"))
    #expect(try JSONDecoder().decode(GoogleClientConfig.self, from: Data(#"{"clientId":"a","clientSecret":"b"}"#.utf8)) == GoogleClientConfig(clientId: "a", clientSecret: "b"))

    let setup = GoogleClientConfig.personalSetup(for: "ana@example.com").absoluteString
    #expect(setup == "https://console.cloud.google.com/auth/overview/personal?apis=ws&clientType=desktop&authuser=ana@example.com")
    #expect(!GoogleClientConfig.personalSetup(for: nil).absoluteString.contains("authuser"))

    let off = GoogleError.http(status: 403, message: "Gmail API has not been used in project 123 before or it is disabled. Enable it by visiting …")
    #expect(off.isAPIDisabled)
    #expect(!GoogleError.http(status: 403, message: "Insufficient Permission").isAPIDisabled)
    #expect(!GoogleError.http(status: 404, message: "it is disabled").isAPIDisabled)
}

@Test func theLocalServerCatchesTheBrowsersRedirect() async throws {
    let server = try LoopbackServer()
    let port = try await server.start()
    async let query = server.wait()
    let (_, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/?state=s1&code=4%2Fabc")!)
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    let q = try await query
    #expect(q["code"] == "4/abc" && q["state"] == "s1")
    server.stop()
}

@Test func aSessionRefreshesItsTokenAndRetries() async throws {
    let calls = Counter()
    let http = FakeHTTP { r in
        if r.url!.host() == "oauth2.googleapis.com" { return (200, tokenOK) }
        let n = calls.next()
        return n == 1 ? (401, #"{"error":{"message":"expired"}}"#) : n == 2 ? (429, "{}") : (200, #"{"emailAddress":"m@example.com","historyId":"7"}"#)
    }
    let profile = try await GmailAPI(session: session(http)).profile()
    #expect(profile.historyId == "7")
    let tokenCalls = http.requests.filter { $0.url!.host() == "oauth2.googleapis.com" }.count
    #expect(tokenCalls == 2)                                  // first token, then a forced one after 401
    #expect(http.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer fresh")
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

// MARK: Reading Gmail messages

func gmailMessage(id: String, thread: String, labels: [String], from: String = "Radka Lípová <radka@example.com>",
                  subject: String = "Harmonogram", date: Int64 = 1_700_000_000, parts: String? = nil) -> String {
    let payload = parts ?? """
    {"mimeType":"multipart/alternative","headers":[{"name":"From","value":"\(from)"},{"name":"Subject","value":"\(subject)"},
     {"name":"To","value":"Michal <m@example.com>"},{"name":"Message-ID","value":"<\(id)@mail>"}],
     "parts":[{"mimeType":"text/plain","headers":[{"name":"Content-Type","value":"text/plain; charset=UTF-8"}],"body":{"data":"\(b64("Ahoj Michale,\nposílám přístupy."))"}},
              {"mimeType":"text/html","body":{"data":"\(b64("<p>Ahoj</p>"))"}}]}
    """
    return """
    {"id":"\(id)","threadId":"\(thread)","labelIds":\(String(data: try! JSONSerialization.data(withJSONObject: labels), encoding: .utf8)!),
     "snippet":"Ahoj Michale, pos&iacute;l&aacute;m","internalDate":"\(date * 1000)","sizeEstimate":1200,"payload":\(payload)}
    """
}

@Test func gmailMessagesBecomeStoredMail() throws {
    let plain = try JSONDecoder().decode(GmailMessage.self, from: Data(gmailMessage(id: "m1", thread: "t1", labels: ["INBOX", "UNREAD", "CATEGORY_PROMOTIONS"]).utf8))
    let m = try #require(GmailMapper.incoming(plain, accountId: 1, ownAddress: "m@example.com"))
    #expect(m.fromName == "Radka Lípová" && m.fromAddr == "radka@example.com")
    #expect(m.bodyText == "Ahoj Michale,\nposílám přístupy.")
    #expect(m.flags.contains(.unread) && m.inInbox && m.hint == .newsletter)
    #expect(m.date == 1_700_000_000 && m.messageIdHeader == "<m1@mail>")

    // Encoded subject, Latin-2 HTML only, an attachment, sent by the owner.
    let html = Data([0x3C, 0x70, 0x3E, 0x50, 0xF8, 0xED, 0x6C, 0x6F, 0x68, 0x61, 0x3C, 0x2F, 0x70, 0x3E]) // "<p>Příloha</p>" in ISO-8859-2
    let parts = """
    {"mimeType":"multipart/mixed","headers":[{"name":"From","value":"m@example.com"},{"name":"Subject","value":"=?UTF-8?B?\(Data("Nabídka".utf8).base64EncodedString())?="}],
     "parts":[{"mimeType":"text/html","headers":[{"name":"Content-Type","value":"text/html; charset=\\"iso-8859-2\\""}],"body":{"data":"\(Base64URL.encode(html))"}},
              {"mimeType":"application/pdf","filename":"nabidka.pdf","body":{"attachmentId":"a1","size":100}}]}
    """
    let sent = try JSONDecoder().decode(GmailMessage.self, from: Data(gmailMessage(id: "m2", thread: "t1", labels: ["SENT"], parts: parts).utf8))
    let s = try #require(GmailMapper.incoming(sent, accountId: 1, ownAddress: "m@example.com"))
    #expect(s.subject == "Nabídka" && s.bodyText == "Příloha")
    #expect(s.flags.contains(.sent) && s.flags.contains(.attachment) && !s.inInbox)

    let spam = try JSONDecoder().decode(GmailMessage.self, from: Data(gmailMessage(id: "m3", thread: "t2", labels: ["SPAM"]).utf8))
    #expect(GmailMapper.incoming(spam, accountId: 1, ownAddress: "m@example.com") == nil)

    #expect(MIMEWords.decode("=?iso-8859-2?Q?P=F8=EDli=B9_=BElu=BBou=E8k=FD?=") == "Příliš žluťoučký")

    // A part that says windows-1250 but carries UTF-8 keeps its letters; a real windows-1250 part still reads right.
    #expect(GmailMapper.Content.string(Data("Dobrý den, v rámcové smlouvě".utf8), charset: "windows-1250") == "Dobrý den, v rámcové smlouvě")
    #expect(GmailMapper.Content.string("Dobrý den, v rámcové smlouvě".data(using: .windowsCP1250)!, charset: "windows-1250") == "Dobrý den, v rámcové smlouvě")
    #expect(HTMLText.plain("<style>p{}</style><p>Ahoj&nbsp;Radko</p><ul><li>jedna</li></ul>") == "Ahoj Radko\n• jedna")
    // Drawn as a page, every mail gets the same doctype, whatever it brought.
    #expect(HTMLText.document("<div>Ahoj</div>") == "<!doctype html><div>Ahoj</div>")
    #expect(HTMLText.document("\n<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">\n<html><body>Ahoj</body></html>")
            == "<!doctype html>\n<html><body>Ahoj</body></html>")
    #expect(Address.list(#""Novák, Petr" <p@x.example>, jana@y.example"#) == [#""Novák, Petr" <p@x.example>"#, "jana@y.example"])
}

@Test func aReplyIsAProperMessageInTheSameThread() throws {
    let mail = MailComposer(fromName: "Michal Č.", fromAddress: "m@example.com", to: ["Radka Lípová <radka@example.com>"],
                            subject: "Re: Harmonogram", body: "Ahoj Radko,\nposílám.", inReplyTo: "<m1@mail>", references: ["<m0@mail>", "<m1@mail>"])
    let text = mail.message
    #expect(text.contains("To: =?UTF-8?B?\(Data("Radka Lípová".utf8).base64EncodedString())?= <radka@example.com>"))
    #expect(text.contains("In-Reply-To: <m1@mail>\r\nReferences: <m0@mail> <m1@mail>"))
    let body = text.components(separatedBy: "\r\n\r\n")[1].replacingOccurrences(of: "\r\n", with: "")
    #expect(String(data: Data(base64Encoded: body)!, encoding: .utf8) == "Ahoj Radko,\r\nposílám.")
    #expect(Base64URL.decode(mail.raw) == Data(text.utf8))
}

// MARK: Syncing a mailbox

@Test func gmailSyncReadsRecentMailThenOnlyChanges() async throws {
    let store = try Store()
    let account = try store.addAccount(Account(kind: "gmail", email: "m@example.com", name: "Gmail", color: "#2F6FED")).id!
    let now = Int64(Date().timeIntervalSince1970)
    let phase = Counter()
    let http = FakeHTTP { r in
        let path = r.url!.path(), query = r.url!.query() ?? ""
        if r.url!.host() == "oauth2.googleapis.com" { return (200, tokenOK) }
        if path.hasSuffix("/profile") { return (200, #"{"emailAddress":"m@example.com","historyId":"100"}"#) }
        if path.hasSuffix("/messages") { return (200, #"{"messages":[{"id":"m1"},{"id":"m2"}]}"#) }
        if path.hasSuffix("/history") {
            #expect(query.contains("startHistoryId=100"))
            return (200, #"{"history":[{"messagesAdded":[{"message":{"id":"m3"}}]},{"labelsAdded":[{"message":{"id":"m1"}}]}],"historyId":"120"}"#)
        }
        if path.hasSuffix("/messages/m1") {
            // First read: in the inbox. After the change: moved to Trash.
            return (200, gmailMessage(id: "m1", thread: "t1", labels: phase.next() == 1 ? ["INBOX", "UNREAD"] : ["TRASH"], date: now - 3_600))
        }
        if path.hasSuffix("/messages/m2") { return (200, gmailMessage(id: "m2", thread: "t2", labels: ["INBOX"], date: now - 40 * 86_400)) }
        if path.hasSuffix("/messages/m3") { return (200, gmailMessage(id: "m3", thread: "t3", labels: ["INBOX", "UNREAD"], date: now - 60)) }
        return (404, "{}")
    }
    let sync = GmailSync(api: GmailAPI(session: session(http)), store: store, accountId: account, ownAddress: "m@example.com")
    #expect(try await sync.run() == 2)
    #expect(try store.threads().count == 2)
    #expect(try store.queueCounts()["pending"] == 1)            // only the recent one goes to Claude
    #expect(try JSONDecoder().decode(GmailSync.State.self, from: store.account(account)!.syncState!).historyId == "100")

    #expect(try await sync.run() == 1)                          // only the new message
    let t1 = try #require(try store.thread(accountId: account, providerThreadId: "t1"))
    #expect(try store.thread(t1)?.trashed == true)              // trashed in Gmail, trashed here
    #expect(try JSONDecoder().decode(GmailSync.State.self, from: store.account(account)!.syncState!).historyId == "120")
}

@Test func aQuotaRefusalWaitsAndAnInterruptedFirstReadResumes() async throws {
    let store = try Store()
    let account = try store.addAccount(Account(kind: "gmail", email: "m@example.com", name: "Gmail", color: "#2F6FED")).id!
    let now = Int64(Date().timeIntervalSince1970)
    let m2 = Counter()
    let http = FakeHTTP { r in
        let path = r.url!.path()
        if r.url!.host() == "oauth2.googleapis.com" { return (200, tokenOK) }
        if path.hasSuffix("/profile") { return (200, #"{"emailAddress":"m@example.com","historyId":"100"}"#) }
        if path.hasSuffix("/messages") { return (200, #"{"messages":[{"id":"m1"},{"id":"m2"}]}"#) }
        if path.hasSuffix("/messages/m1") { return (200, gmailMessage(id: "m1", thread: "t1", labels: ["INBOX"], date: now - 60)) }
        if path.hasSuffix("/messages/m2") {
            // Gmail's per-minute quota answers 403; the first read gives up after the retries, the next one gets through.
            let n = m2.next()
            return n <= 7 ? (403, #"{"error":{"message":"Quota exceeded for quota metric 'Total Query Cost' and limit 'Units per minute per user'"}}"#)
                          : (200, gmailMessage(id: "m2", thread: "t2", labels: ["INBOX"], date: now - 120))
        }
        return (404, "{}")
    }
    let sync = GmailSync(api: GmailAPI(session: session(http)), store: store, accountId: account, ownAddress: "m@example.com")
    await #expect(throws: GoogleError.self) { try await sync.run() }
    #expect(m2.next() == 8)                                     // the first try and six waits
    let fetched = { http.requests.filter { $0.url!.path().hasSuffix("/messages/m1") }.count }
    let before = fetched()
    #expect(try await sync.run() == 1)                          // m2; m1 was stored though the first read failed
    #expect(try store.threads().count == 2)
    #expect(fetched() == before)                                // m1 was kept by the interrupted read and is not fetched again
}

@Test func gmailCallsWaitForRoomInTheMinutesQuota() async throws {
    let http = FakeHTTP { r in r.url!.host() == "oauth2.googleapis.com" ? (200, tokenOK) : (200, #"{"emailAddress":"m","historyId":"1"}"#) }
    let tight = GoogleSession(config: config, refreshToken: "refresh", http: http, unitsPerMinute: 2, pause: { _ in })
    let api = GmailAPI(session: tight)
    _ = try await api.profile()
    _ = try await api.profile()
    // The third unit in the same minute would wait for the window; check only that it doesn't come back at once.
    let waited = Task { _ = try await api.profile() }
    try await Task.sleep(for: .milliseconds(300))
    #expect(http.requests.filter { $0.url!.path().hasSuffix("/profile") }.count == 2)
    waited.cancel()
}

// MARK: Calendar

@Test func googleEventsAreMirroredAndLocalChangesSentBack() async throws {
    let store = try Store()
    let account = try store.addAccount(Account(kind: "gmail", email: "m@example.com", name: "Gmail", color: "#2F6FED")).id!
    let soon = Date().addingTimeInterval(86_400)
    let stamp = GoogleCalendarAPI.stamp
    let remote = """
    {"items":[
     {"id":"e1","status":"confirmed","summary":"Kickoff","start":{"dateTime":"\(stamp(soon))"},"end":{"dateTime":"\(stamp(soon.addingTimeInterval(3_600)))"},
      "hangoutLink":"https://meet.google.com/abc","attendees":[{"email":"m@example.com","self":true,"responseStatus":"needsAction"},{"email":"radka@example.com","displayName":"Radka","responseStatus":"accepted"}]},
     {"id":"e2","status":"confirmed","summary":"Svátek","start":{"date":"2026-12-24"},"end":{"date":"2026-12-25"}},
     {"id":"e3","status":"confirmed","summary":"Odmítnuto","start":{"dateTime":"\(stamp(soon))"},"end":{"dateTime":"\(stamp(soon.addingTimeInterval(600)))"},
      "attendees":[{"email":"m@example.com","self":true,"responseStatus":"declined"}]}
    ]}
    """
    let http = FakeHTTP { r in
        if r.url!.host() == "oauth2.googleapis.com" { return (200, tokenOK) }
        switch (r.httpMethod ?? "GET", r.url!.path()) {
        case ("GET", let p) where p.hasSuffix("/events"): return (200, remote)
        case ("POST", let p) where p.hasSuffix("/events"): return (200, #"{"id":"new1","hangoutLink":"https://meet.google.com/new"}"#)
        case ("DELETE", _): return (204, "")
        default: return (404, "{}")
        }
    }
    let api = GoogleCalendarAPI(session: session(http))
    let sync = GoogleCalendarSync(api: api, store: store, accountId: account, calendarIds: ["m@example.com"], defaultCalendar: "m@example.com")
    try await sync.pull()
    let from = Int64(Date().timeIntervalSince1970), to = from + 3 * 86_400
    var events = try store.events(from: from, to: to)
    #expect(events.map(\.title) == ["Kickoff"])                 // declined is left out; the all-day one lies outside the window
    #expect(events[0].status == "tentative" && events[0].video == "meet" && events[0].attendees.map(\.name) == ["Radka"])

    // A new local event with Meet goes to Google; deleting the mirrored one deletes it there.
    let local = try store.saveEvent(CalendarEvent(accountId: account, title: "Schůzka s Petrem", start: from + 7_200, end: from + 10_800, video: "meet"))
    try store.deleteEvent(events[0].id!)
    #expect(try await sync.push() == 2)
    let sentBody = try #require(http.requests.first { $0.httpMethod == "POST" && $0.url!.host() == "www.googleapis.com" }?.httpBody)
    #expect(String(decoding: sentBody, as: UTF8.self).contains("hangoutsMeet"))
    #expect(http.requests.contains { $0.httpMethod == "DELETE" && $0.url!.path().hasSuffix("/events/e1") })
    events = try store.events(from: from, to: to)
    #expect(events.map(\.providerId) == ["m@example.com|new1"])
    #expect(events.first?.videoURL == "https://meet.google.com/new" && events.first?.id == local.id)
    #expect(try store.pendingEvents(accountId: account).isEmpty)
}

@Test func googleEventTypesAreKeptAndShownApartFromMeetings() async throws {
    let store = try Store()
    let account = try store.addAccount(Account(kind: "gmail", email: "m@example.com", name: "Gmail", color: "#2F6FED")).id!
    let soon = Calendar.current.startOfDay(for: Date().addingTimeInterval(86_400)).addingTimeInterval(10 * 3_600)
    let stamp = GoogleCalendarAPI.stamp
    let day = GoogleCalendarAPI.day(Int64(soon.timeIntervalSince1970))
    let next = GoogleCalendarAPI.day(Int64(soon.timeIntervalSince1970) + 86_400)
    let remote = { @Sendable (focus: String) in """
    {"items":[
     {"id":"f","eventType":"focusTime","summary":"\(focus)","start":{"dateTime":"\(stamp(soon))"},"end":{"dateTime":"\(stamp(soon.addingTimeInterval(7_200)))"}},
     {"id":"o","eventType":"outOfOffice","summary":"Nejsem v práci","start":{"dateTime":"\(stamp(soon.addingTimeInterval(-3 * 3_600)))"},"end":{"dateTime":"\(stamp(soon.addingTimeInterval(-3_600)))"}},
     {"id":"w","eventType":"workingLocation","workingLocationProperties":{"type":"homeOffice","homeOffice":{}},"start":{"date":"\(day)"},"end":{"date":"\(next)"}},
     {"id":"b","eventType":"birthday","summary":"Narozeniny: Radka","start":{"date":"\(day)"},"end":{"date":"\(next)"}},
     {"id":"m","summary":"Kickoff","start":{"dateTime":"\(stamp(soon.addingTimeInterval(3_600)))"},"end":{"dateTime":"\(stamp(soon.addingTimeInterval(5_400)))"}}
    ]}
    """ }
    let focus = Counter()
    let http = FakeHTTP { r in
        if r.url!.host() == "oauth2.googleapis.com" { return (200, tokenOK) }
        return r.url!.path().hasSuffix("/events") ? (200, remote(focus.next() == 1 ? "Soustředění" : "Psaní")) : (404, "{}")
    }
    let sync = GoogleCalendarSync(api: GoogleCalendarAPI(session: session(http)), store: store, accountId: account, calendarIds: ["m@example.com"])
    try await sync.pull()
    let from = Int64(soon.timeIntervalSince1970) - 12 * 3_600, to = from + 86_400
    var events = Dictionary(uniqueKeysWithValues: try store.events(from: from, to: to).map { ($0.providerId!, $0) })
    #expect(events["m@example.com|f"]?.kind == .focusTime)
    #expect(events["m@example.com|o"]?.kind == .outOfOffice && events["m@example.com|o"]?.allDay == false)
    let home = try #require(events["m@example.com|w"])
    #expect(home.kind == .workingHome && home.allDay && home.title == "Z domova")
    #expect(GoogleCalendarAPI.day(home.start) == day && GoogleCalendarAPI.day(home.end) == next)
    #expect(events["m@example.com|b"]?.kind == .birthday && events["m@example.com|b"]?.allDay == true)
    #expect(events["m@example.com|m"]?.kind == .event)
    #expect(!CalendarEvent.Kind.outOfOffice.takesTime && CalendarEvent.Kind.focusTime.takesTime && CalendarEvent.Kind.workingHome.isWorkingLocation)

    // A local edit not yet sent survives the next pull, kind included; the rest follows Google.
    var mine = try #require(events["m@example.com|f"])
    mine.title = "Psaní eseje"
    try store.saveEvent(mine)
    try await sync.pull()                                       // Google now says "Psaní"
    events = Dictionary(uniqueKeysWithValues: try store.events(from: from, to: to).map { ($0.providerId!, $0) })
    #expect(events["m@example.com|f"]?.title == "Psaní eseje" && events["m@example.com|f"]?.kind == .focusTime)
    #expect(events.count == 5)

    // Sent back, a whole-day entry keeps its date form.
    let body = GoogleCalendarAPI.body(home)
    #expect((body["start"] as? [String: String])?["date"] == day && (body["end"] as? [String: String])?["date"] == next)
}

@Test func listUnsubscribeHeadersSayHowToLeave() {
    let pass = "mx.google.com; dkim=pass header.i=@news.example.com; spf=pass"
    let both = ListUnsubscribe.parse(header: "<mailto:leave@news.example.com?subject=unsubscribe%20me>,\r\n <https://news.example.com/u/abc>",
                                     post: "List-Unsubscribe=One-Click", authentication: pass)
    #expect(both == Unsubscribe(url: "https://news.example.com/u/abc", mailto: "mailto:leave@news.example.com?subject=unsubscribe%20me", oneClick: true))
    // Without a passing signature, or without the list asking for it, the request is not sent by itself.
    #expect(ListUnsubscribe.parse(header: "<https://news.example.com/u/abc>", post: "List-Unsubscribe=One-Click", authentication: "dkim=fail")?.oneClick == false)
    #expect(ListUnsubscribe.parse(header: "<https://news.example.com/u/abc>", post: nil, authentication: pass)?.oneClick == false)
    #expect(ListUnsubscribe.parse(header: "<http://news.example.com/u/abc>", post: "List-Unsubscribe=One-Click", authentication: pass)?.oneClick == false)
    #expect(ListUnsubscribe.parse(header: "unsubscribe at our site", post: nil, authentication: nil) == nil)
    #expect(ListUnsubscribe.parse(header: nil, post: nil, authentication: nil) == nil)

    let mail = ListUnsubscribe.mail("mailto:leave@news.example.com?subject=unsubscribe%20me")
    #expect(mail?.to == "leave@news.example.com" && mail?.subject == "unsubscribe me" && mail?.body == "unsubscribe")
    #expect(ListUnsubscribe.mail("https://news.example.com") == nil)
}

@Test func anInvitationIsReadFromItsCalendarPart() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Prague")!
    let ics = """
    BEGIN:VCALENDAR\r
    METHOD:REQUEST\r
    BEGIN:VTIMEZONE\r
    TZID:Europe/Prague\r
    END:VTIMEZONE\r
    BEGIN:VEVENT\r
    UID:abc123@google.com\r
    DTSTART;TZID=Europe/Prague:20261207T140000\r
    DTEND;TZID=Europe/Prague:20261207T150000\r
    SUMMARY:Kick-off\\, první schůzka s tý\r
     mem\r
    LOCATION:Zasedačka 2\r
    ORGANIZER;CN="Lípová, Radka":mailto:Radka@Example.com\r
    ATTENDEE;CN=Tomáš Beran;PARTSTAT=NEEDS-ACTION:mailto:tomas@example.com\r
    ATTENDEE;PARTSTAT=ACCEPTED:mailto:radka@example.com\r
    END:VEVENT\r
    END:VCALENDAR\r
    """.replacingOccurrences(of: "\n    ", with: "\n")
    let invite = try #require(ICS.invite(ics, calendar: calendar))
    let two = Int64(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 14))!.timeIntervalSince1970)
    #expect(invite == Invite(uid: "abc123@google.com", title: "Kick-off, první schůzka s týmem", start: two, end: two + 3_600, location: "Zasedačka 2",
                             organizerName: "Lípová, Radka", organizerEmail: "radka@example.com", attendees: 2))

    // UTC times, Outlook's zone names, whole days, and a cancellation.
    func event(_ lines: String, method: String = "REQUEST") -> Invite? {
        ICS.invite("BEGIN:VCALENDAR\nMETHOD:\(method)\nBEGIN:VEVENT\nUID:u1\n\(lines)\nEND:VEVENT\nEND:VCALENDAR", calendar: calendar)
    }
    #expect(event("DTSTART:20261207T130000Z\nDTEND:20261207T140000Z")?.start == two)
    #expect(event("DTSTART;TZID=\"Central Europe Standard Time\":20261207T140000")?.end == two + 3_600)
    let day = try #require(event("DTSTART;VALUE=DATE:20261207"))
    #expect(day.allDay && day.end == day.start + 86_400)
    #expect(event("DTSTART:20261207T130000Z", method: "CANCEL")?.isCancelled == true)
    // A reply to the owner's own invitation, or a calendar someone published, is not an invitation.
    #expect(event("DTSTART:20261207T130000Z", method: "REPLY") == nil)
    #expect(ICS.invite("BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:u1\nDTSTART:20261207T130000Z\nEND:VEVENT\nEND:VCALENDAR") == nil)
}

@Test func answeringAnInvitationChangesOnlyTheOwnersAnswer() async throws {
    let event = #"{"id":"e1","attendees":[{"email":"m@example.com","self":true,"responseStatus":"needsAction"},{"email":"radka@example.com","organizer":true,"responseStatus":"accepted"}]}"#
    let http = FakeHTTP { r in
        if r.url!.host() == "oauth2.googleapis.com" { return (200, tokenOK) }
        return r.url!.path().hasSuffix("/events/e1") ? (200, event) : (404, "{}")
    }
    try await GoogleCalendarAPI(session: session(http)).respond(calendarId: "m@example.com", eventId: "e1", response: "accepted")
    let patch = try #require(http.requests.first { $0.httpMethod == "PATCH" })
    #expect(patch.url!.query()?.contains("sendUpdates=all") == true)
    let body = try #require(patch.httpBody)
    let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: [[String: Any]]])
    let attendees = try #require(sent["attendees"])
    #expect(attendees.count == 2)
    #expect(attendees.first { $0["self"] as? Bool == true }?["responseStatus"] as? String == "accepted")
    #expect(attendees.first { $0["email"] as? String == "radka@example.com" }?["organizer"] as? Bool == true)
}

@Test func anInvitationSentAsAnAttachmentIsFetchedWithItsMessage() async throws {
    let ics = "BEGIN:VCALENDAR\nMETHOD:REQUEST\nBEGIN:VEVENT\nUID:abc@google.com\nDTSTART:20261207T130000Z\nDTEND:20261207T140000Z\nSUMMARY:Kick-off\nEND:VEVENT\nEND:VCALENDAR"
    let encoded = Data(ics.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    let message = """
    {"id":"m1","threadId":"t1","labelIds":["INBOX"],"internalDate":"1796550000000","payload":{"mimeType":"multipart/mixed",
     "headers":[{"name":"From","value":"Radka <radka@example.com>"},{"name":"Subject","value":"Pozvánka: Kick-off"}],
     "parts":[{"mimeType":"multipart/alternative","parts":[
        {"mimeType":"text/plain","body":{"size":4,"data":"QWhvag"}},
        {"mimeType":"text/calendar","filename":"invite.ics","body":{"size":120,"attachmentId":"att1"}}]},
      {"mimeType":"application/ics","filename":"invite.ics","body":{"size":120,"attachmentId":"att2"}}]}}
    """
    let http = FakeHTTP { r in
        if r.url!.host() == "oauth2.googleapis.com" { return (200, tokenOK) }
        if r.url!.path().hasSuffix("/messages/m1/attachments/att1") { return (200, #"{"size":120,"data":"\#(encoded)"}"#) }
        return r.url!.path().hasSuffix("/messages/m1") ? (200, message) : (404, "{}")
    }
    let fetched = try #require(try await GmailAPI(session: session(http)).message("m1"))
    let incoming = try #require(GmailMapper.incoming(fetched, accountId: 1, ownAddress: "m@example.com"))
    #expect(incoming.invite?.uid == "abc@google.com" && incoming.invite?.title == "Kick-off")
    #expect(incoming.bodyText == "Ahoj" && incoming.flags.contains(.attachment))
    // One attachment is asked for, not both copies of the invitation.
    #expect(http.requests.filter { $0.url!.path().contains("/attachments/") }.count == 1)
}
