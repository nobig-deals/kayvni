import Testing
@testable import NodCore

@Test func tellsTyFromVy() {
    #expect(Formality.form(of: "Ahoj Michale,\nposílám přístupy. Stihneš poslat harmonogram?\nDíky, Radka") == .ty)
    #expect(Formality.form(of: "Dobrý den,\npan Hruška by rád viděl reference. Můžete je poslat?\nS pozdravem, Jana Malá") == .vy)
    #expect(Formality.form(of: "Vážená paní Malá, děkuji za zprávu.") == .vy)
    #expect(Formality.form(of: "Faktura v příloze.") == nil)
    let reading = Formality.read([("Dobrý den, můžete mi poslat podklady?", false), ("Ahoj, pošli to prosím", true), ("Ahoj, máš to?", true)])
    #expect(reading == Formality.Reading(them: .vy, you: .ty))
}

@Test func companyPhoneAndReplyTimes() {
    #expect(People.domain(of: "Petr@Stavby-Hruska.cz") == "stavby-hruska.cz")
    #expect(People.domain(of: "david@seznam.cz") == nil)
    #expect(People.companyGuess("stavby-hruska.cz") == "Stavby Hruska")
    #expect(People.companyGuess("mail.lipa-a-syn.example") == "Lipa A Syn")
    #expect(People.phone(in: "Ing. Petr Hruška\njednatel\n+420 123 112 445") == "+420 123 112 445")
    #expect(People.phone(in: "tel. 731455902") == "731455902")
    #expect(People.phone(in: "objednávka č. 48213") == nil)
    let t = People.replyTimes([
        [(100, false), (100 + 3_600, true), (100 + 3_600 + 600, false)],      // you after 1 h, they after 10 min
        [(10_000, true), (10_000 + 7_200, false), (10_000 + 7_200 + 40 * 86_400, true)],   // they after 2 h; 40 days is not an answer
    ])
    #expect(t.theirs == 7_200)
    #expect(t.yours == 3_600)
}
