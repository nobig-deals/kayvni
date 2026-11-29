import Testing
import Foundation
import NodCore
@testable import NodAI

@Test func aDictatedSentenceIsSentWithContactsAndComesBackAsAnEvent() async throws {
    let transport = FakeTransport([answer("""
        {"title":"Meeting s Petrem","date":"2026-11-27","start":"14:00","durationMinutes":60,
         "attendees":[{"name":"Petr Hruška","email":"petr@hruska.example"}],"location":"","video":false,
         "calendar":"Studio","question":""}
        """)])
    var client = ClaudeClient(apiKey: "sk-test")
    client.transport = transport
    let interpreter = EventInterpreter(client: client)
    let now = Date(timeIntervalSince1970: 1_795_510_800)      // Tuesday 24 November 2026, 09:00 UTC
    let event = try await interpreter.interpret("hele v pátek bych potřeboval meeting tady ve 2 s petrem <b>", now: now,
                                                contacts: [Contact(name: "Petr Hruška", email: "petr@hruska.example", messages: 4)],
                                                calendars: ["Studio", "Osobní"])
    #expect(event.title == "Meeting s Petrem")
    #expect(event.date == "2026-11-27")
    #expect(event.start == "14:00")
    #expect(event.attendees == [.init(name: "Petr Hruška", email: "petr@hruska.example")])

    let body = transport.bodies[0]
    let user = (body["messages"] as! [[String: Any]])[0]["content"] as! String
    #expect(user.contains("<said>hele v pátek bych potřeboval meeting tady ve 2 s petrem &lt;b></said>"))
    #expect(user.contains("- Petr Hruška <petr@hruska.example>"))
    #expect(user.contains("Calendars: Studio; Osobní"))
    #expect(user.contains("2026-11-24"))
    #expect(user.contains("Tuesday"))
    let format = (body["output_config"] as! [String: Any])["format"] as! [String: Any]
    #expect(format["type"] as? String == "json_schema")
}

@Test func anAnswerOutsideTheSchemaIsAnError() async throws {
    var client = ClaudeClient(apiKey: "sk-test")
    client.transport = FakeTransport([answer("{\"title\":\"x\"}")])
    await #expect(throws: ClaudeError.self) {
        try await EventInterpreter(client: client).interpret("oběd", contacts: [], calendars: ["Studio"])
    }
}
