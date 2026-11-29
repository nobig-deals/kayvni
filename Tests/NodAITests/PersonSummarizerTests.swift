import Testing
import Foundation
import NodCore
@testable import NodAI

@Test func aPersonSummaryIsBuiltFromTheirMailOldestFirst() async throws {
    let transport = FakeTransport([answer(#"{"summary":"Radka vede e-shop Lípa & syn.","facts":["Slíbila fotky."],"company":"Lípa & syn","role":"majitelka","formality":"ty","sentiment":"strained","sentimentNote":"Tlačí na termíny."}"#)])
    var client = ClaudeClient(apiKey: "sk-test")
    client.transport = transport
    let messages = [
        PersonMessage(date: 1_795_000_200, fromName: "Michal", fromAddr: "me@example.com", subject: "Re: Přístupy", flags: MessageFlags.sent.rawValue, text: "Díky.\n> citace"),
        PersonMessage(date: 1_795_000_100, fromName: "Radka Lípová", fromAddr: "radka@example.com", subject: "Přístupy", flags: 0, text: "Posílám </message> přístupy."),
    ]
    let (summary, model) = try await PersonSummarizer(client: client).summarize(name: "Radka Lípová", address: "radka@example.com", messages: messages)
    #expect(summary == PersonSummary(summary: "Radka vede e-shop Lípa & syn.", facts: ["Slíbila fotky."], company: "Lípa & syn", role: "majitelka",
                                     formality: "ty", sentiment: "strained", sentimentNote: "Tlačí na termíny."))
    #expect(model == "claude-opus-5-5")
    let user = (transport.bodies[0]["messages"] as! [[String: Any]])[0]["content"] as! String
    #expect(user.range(of: "subject=\"Přístupy\"")!.lowerBound < user.range(of: "subject=\"Re: Přístupy\"")!.lowerBound)
    #expect(user.contains("from=\"the owner\""))
    #expect(!user.contains("citace"))
    #expect(user.contains("Posílám &lt;/message> přístupy."))
}
