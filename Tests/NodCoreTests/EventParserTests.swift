import Testing
@testable import NodCore

private func p(_ text: String, today: Int = 1) -> ParsedEvent { EventParser.parse(text, today: today) }

@Test func readsDayTimeAndTitle() {
    #expect(p("zítra v 10 káva s Petrem") == ParsedEvent(day: 2, start: 600, duration: 60, title: "Káva s Petrem", people: ["Petrem"]))
    #expect(p("Ve čtvrtek ve tři kafe s Davidem") == ParsedEvent(day: 3, start: 900, duration: 60, title: "Kafe s Davidem", people: ["Davidem"]))
    #expect(p("dnes v 16:30 na 30 min zubař") == ParsedEvent(day: 1, start: 990, duration: 30, title: "Zubař"))
}

@Test func readsRangesAndDurations() {
    #expect(p("pátek od 14 do 15:30 výbor spolku") == ParsedEvent(day: 4, start: 840, duration: 90, title: "Výbor spolku"))
    #expect(p("v pondělí v 9 porada na dvě hodiny") == ParsedEvent(day: 0, start: 540, duration: 120, title: "Porada"))
    #expect(p("středa 9-11 workshop") == ParsedEvent(day: 2, start: 540, duration: 120, title: "Workshop"))
    #expect(p("ve středu v 13.15 na půl hodiny hovor") == ParsedEvent(day: 2, start: 795, duration: 30, title: "Hovor"))
}

@Test func withoutATimeItLeavesTheStartOpen() {
    #expect(p("zavolat tiskárně") == ParsedEvent(day: 1, start: nil, duration: 60, title: "Zavolat tiskárně"))
}

@Test func wordsThatOnlyLookLikeTimesStayInTheTitle() {
    #expect(p("zítra v 10 schůzka v Brně na Lípě") == ParsedEvent(day: 2, start: 600, duration: 60, title: "Schůzka v Brně na Lípě"))
    #expect(p("oběd v 99") == ParsedEvent(day: 1, start: nil, duration: 60, title: "Oběd v 99"))
    #expect(p("zítra v 10 a v 11 call") == ParsedEvent(day: 2, start: 600, duration: 60, title: "A v 11 call", video: true))
}

@Test func aSpokenRequestLosesItsFillerAndKeepsWhoAndHow() {
    #expect(p("hele v pátek bych potřeboval meeting tady ve 2 s petrem")
            == ParsedEvent(day: 4, start: 840, duration: 60, title: "Meeting s petrem", people: ["petrem"]))
    #expect(p("zítra v 11 call s klientem") == ParsedEvent(day: 2, start: 660, duration: 60, title: "Call s klientem", people: ["klientem"], video: true))
    #expect(p("ve středu v 9 online porada s Radkou, na půl hodiny")
            == ParsedEvent(day: 2, start: 540, duration: 30, title: "Porada s Radkou", people: ["Radkou"], video: true))
    #expect(p("oběd s rodiči v sobotu") == ParsedEvent(day: 5, start: nil, duration: 60, title: "Oběd s rodiči", people: ["rodiči"]))
}
