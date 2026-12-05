import Testing
import Foundation
import NodCore
@testable import NodAI

private let noon: Int64 = 1_796_558_400   // 2026-12-06 12:00 UTC
private let events = [BriefEvent(id: 7, title: "Kick-off <Lípa>", start: noon + 3_600, end: noon + 7_200, attendees: ["Radka"], unanswered: true),
                      BriefEvent(id: 8, title: "Sync", start: noon + 90_000, end: noon + 93_600)]
private let waiting = [BriefThread(id: 1, from: "Petr", subject: "Harmonogram", gist: "Petr chce termín spuštění", chip: "Chce odpověď", tone: "urgent",
                                   proposal: "Odpovědět Petrovi", topic: "E-shop", lastDate: noon - 2 * 86_400),
                       BriefThread(id: 2, from: "Hosting", subject: "Faktura", lastDate: noon - 3_600)]
private let others = [BriefThread(id: 3, from: "Radka", subject: "Fotky", gist: "Radka má poslat fotky", lastDate: noon - 9 * 86_400)]

@Test func theBriefRequestListsTheCalendarAndBothQueues() {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let request = DayBriefer(client: ClaudeClient(apiKey: "sk-test")).buildRequest(
        events: events, waiting: waiting, others: others, now: Date(timeIntervalSince1970: TimeInterval(noon)), calendar: utc)
    let user = request.messages[0].content
    #expect(user.contains("<event id=\"7\" day=\"today\" time=\"13:00–14:00\" with=\"Radka\" invitation=\"not answered\">Kick-off &lt;Lípa></event>"))
    #expect(user.contains("<event id=\"8\" day=\"tomorrow\""))
    #expect(user.contains("<conversation id=\"1\" days_since_last_message=\"2\" from=\"Petr\" topic=\"E-shop\" tone=\"urgent\" proposed_step=\"Odpovědět Petrovi\">Petr chce termín spuštění [Chce odpověď]</conversation>"))
    // Without a gist the subject stands in; the newest conversation comes first.
    #expect(user.range(of: "id=\"2\"")!.lowerBound < user.range(of: "id=\"1\"")!.lowerBound)
    #expect(user.contains(">Faktura</conversation>"))
    #expect(user.range(of: "<waiting_for_others>")!.lowerBound < user.range(of: "id=\"3\" days_since_last_message=\"9\"")!.lowerBound)
}

@Test func theBriefKeepsOnlyWhatPointsToTheInput() async throws {
    let transport = FakeTransport([answer(#"""
    {"headline":"Dnes máš kick-off e-shopu.","highlights":["Odpověz Petrovi","","Potvrď pozvánku","Čtvrtý bod","Pátý bod"],
     "priorities":[{"threadId":1,"tag":"Čeká 2 dny","why":"Petr čeká dva dny."},{"threadId":1,"tag":"Znovu","why":"Znovu."},{"threadId":99,"tag":"?","why":"Neznámé."},{"threadId":3,"tag":"?","why":"Patří jinam."}],
     "meetings":[{"eventId":7,"note":"Měj hotový harmonogram.","threadIds":[1,99]},{"eventId":50,"note":"Neexistuje.","threadIds":[]},{"eventId":8,"note":"","threadIds":[]}],
     "followups":[{"threadId":3,"tag":"Mlčí 9 dní","why":"Radka dluží fotky."},{"threadId":1,"tag":"?","why":"Čeká na tebe, ne na ni."}]}
    """#)])
    var client = ClaudeClient(apiKey: "sk-test")
    client.transport = transport
    let (brief, model) = try await DayBriefer(client: client).brief(events: events, waiting: waiting, others: others)
    #expect(brief == DayBrief(headline: "Dnes máš kick-off e-shopu.", highlights: ["Odpověz Petrovi", "Potvrď pozvánku", "Čtvrtý bod"],
                              priorities: [.init(threadId: 1, tag: "Čeká 2 dny", why: "Petr čeká dva dny.")],
                              meetings: [.init(eventId: 7, note: "Měj hotový harmonogram.", threadIds: [1])],
                              followups: [.init(threadId: 3, tag: "Mlčí 9 dní", why: "Radka dluží fotky.")]))
    #expect(model == "claude-opus-5-5")
}

@Test func theBriefHashFollowsTheInputNotItsOrder() {
    let a = DayBriefer.inputHash(events: events, waiting: waiting, others: others)
    #expect(a == DayBriefer.inputHash(events: events.reversed(), waiting: waiting.reversed(), others: others))
    var moved = waiting
    moved[0].lastDate += 60
    #expect(a != DayBriefer.inputHash(events: events, waiting: moved, others: others))
    #expect(a != DayBriefer.inputHash(events: events, waiting: Array(waiting.dropLast()), others: others))
}
