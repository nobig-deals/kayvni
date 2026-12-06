import Foundation
import NodCore

/// Sample mail so the app can be tried before a real account is connected.
/// The same conversations as in the design prototype.
enum Demo {
    /// Removes earlier sample accounts and loads the samples again.
    /// Removes the sample accounts with their mail and events, and what the demo taught the app.
    static func remove(_ store: Store) throws {
        let accounts = try store.accounts()
        for account in accounts where account.kind == "demo" { try store.removeAccount(account.id!) }
        try store.setSenderRule("newsletter@alza.example", nil)
        try store.clearContactNotes(emailSuffix: ".example")
    }

    static func reset(_ store: Store) throws {
        let accounts = try store.accounts()
        for account in accounts where account.kind == "demo" { try store.removeAccount(account.id!) }
        // Notes about people are not tied to an account; with only sample accounts they are all sample notes.
        if accounts.allSatisfy({ $0.kind == "demo" }) { try store.clearContactNotes() }
        try seed(into: store)
    }

    /// What Claude would know around the sample events.
    @MainActor static let extras: [String: EventExtras] = [
        "Kickoff e-shopu Lípa & syn": EventExtras(
            need: Need(subject: "Přístupy do Shoptetu", label: "Chybí harmonogram",
                       open: Note(text: "Harmonogram, který jsi slíbil do pátku, neodešel. Radka se na něj ráno ptala.", source: "koncept z pátku, e-mail od Radky"),
                       done: Note(text: "Harmonogram odešel Radce.", source: "odeslaná pošta, dnes")),
            context: [Note(text: "Tomáš na minulé schůzce chyběl a dohodnutý rozsah nezná.", source: "poznámky ze schůzky 12. 11."),
                      Note(text: "Klára má hotové wireframy košíku.", source: "e-mail od Kláry, včera")]),
        "Hovor s účetní": EventExtras(
            need: Need(subject: "Podklady za říjen", label: "Chybí dvě faktury",
                       open: Note(text: "Chybí jí dvě přijaté faktury za říjen.", source: "e-mail od Ivany, včera"),
                       done: Note(text: "Obě faktury jsi jí poslal.", source: "odeslaná pošta, dnes"))),
        "Prezentace nabídky, Stavby Hruška": EventExtras(
            need: Need(subject: "Nabídka na web a konfigurátor", label: "Nabídka neodešla",
                       open: Note(text: "Nabídka ještě neodešla, leží v konceptech.", source: "koncept ze včerejška"),
                       done: Note(text: "Nabídka odešla Petru Hruškovi.", source: "odeslaná pošta, dnes")),
            context: [Note(text: "Jana prosí o dvě tři reference ze stavebnictví.", source: "e-mail od Jany")]),
        "Oběd s Davidem": EventExtras(context: [Note(text: "David má ve dvě další schůzku.", source: "e-mail od Davida")]),
        "Konzultace, Pekárna Kvasnice": EventExtras(context: [Note(text: "Na cenu údržby zatím neodpověděli.", source: "tvůj e-mail před šesti dny")]),
        "Výbor spolku": EventExtras(context: [Note(text: "Oprava plotu u hřiště se přesouvá na jaro.", source: "zápis od Petra")]),
    ]

    static func seed(into store: Store) throws {
        guard try store.accounts().isEmpty else { return }
        let studio = try store.addAccount(Account(kind: "demo", email: "michal@studio.example", name: "Studio", color: "#2F6FED")).id!
        let personal = try store.addAccount(Account(kind: "demo", email: "michal@doma.example", name: "Osobní", color: "#9A5BD0")).id!
        let club = try store.addAccount(Account(kind: "demo", email: "michal@spolek.example", name: "Spolek Na Kopci", color: "#2E9D6A")).id!
        try store.setSignature("Michal\nStudio, weby a e-shopy", accountId: studio)
        try store.setSignature("Michal", accountId: personal)
        try store.setSignature("Michal\nSpolek Na Kopci", accountId: club)
        try store.setSenderRule("newsletter@alza.example", .newsletter)
        let now = Int64(Date().timeIntervalSince1970)
        let minute: Int64 = 60, day: Int64 = 86_400
        // Dates the calendar proposals point at, kept in the future whatever day the demo is loaded.
        let cal = Calendar.current
        let today = Date()
        // Local calendar day; an ISO formatter would use UTC and move a midnight date to the day before.
        func ymd(_ d: Date) -> String {
            let c = cal.dateComponents([.year, .month, .day], from: d)
            return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        }
        let year = cal.component(.year, from: today) + (cal.date(from: DateComponents(year: cal.component(.year, from: today), month: 12, day: 16))! < today ? 1 : 0)
        let party = cal.date(from: DateComponents(year: year, month: 12, day: 16))!
        let saturday = cal.nextDate(after: today, matching: DateComponents(weekday: 7), matchingPolicy: .nextTime)!

        struct Item {
            var account: Int64, key: String, ago: Int64, from: String, subject: String, body: String, mine = false
            var state: ThreadState, chip: String, gist: String, points: [String] = [], topic: String?, proposal: Proposal
            var category: MailCategory = .normal
            var unread = true
            var addr: String? = nil
        }
        let items = [
            Item(account: studio, key: "radka", ago: 36 * minute, from: "Radka Lípová", subject: "Přístupy do Shoptetu",
                 body: "Ahoj Michale,\n\nposílám slíbené přístupy do Shoptetu, jsou v příloze. Administrátorský účet má Tomáš, kdyby něco nešlo, napiš jemu.\n\nNa dnešní kickoff bych ráda viděla ten harmonogram, ať víme, kdy máme dodat fotky produktů. Stihneš ho poslat předem?\n\nDíky, Radka\n\nRadka Lípová\nLípa & syn\n+420 123 455 902",
                 state: .me, chip: "Chce odpověď", gist: "Radka chce harmonogram ještě před kickoffem",
                 points: ["Posílá přístupy do Shoptetu, jsou v příloze.", "Ptá se, jestli harmonogram pošleš před dnešní schůzkou v 10:00."], topic: "Lípa & syn",
                 proposal: Proposal(kind: .reply, label: "Odeslat odpověď", short: "Odeslat koncept z pátku",
                                    summary: "Poděkovat za přístupy a přiložit harmonogram, který leží od pátku v konceptech.",
                                    draft: "Ahoj Radko,\ndíky za přístupy, fungují. Harmonogram posílám v příloze: spuštění držíme na 15. února, fotky produktů potřebujeme do 18. prosince.\nV deset na viděnou, Michal",
                                    why: "Na schůzce 12. 11. jsi ho slíbil do pátku. Koncept je hotový, jen neodešel."), category: .important),
            Item(account: studio, key: "jana", ago: 68 * minute, from: "Jana Malá", subject: "Reference ze stavebnictví",
                 body: "Dobrý den,\n\npan Hruška by před odpolední prezentací rád viděl dvě tři reference z našeho oboru. Stačí odkazy.\n\nS pozdravem\nJana Malá\nobchod, Stavby Hruška s.r.o.\n+420 123 210 384",
                 state: .me, chip: "Chce podklad", gist: "Jana prosí o reference ze stavebnictví do odpolední prezentace",
                 points: ["Petr Hruška je chce vidět před prezentací ve 14:30.", "Stačí odkazy, nic dalšího nechystat."], topic: "Stavby Hruška",
                 proposal: Proposal(kind: .reply, label: "Odeslat odpověď", short: "Poslat tři odkazy", summary: "Poslat tři reference, které už máš v nabídce.",
                                    draft: "Dobrý den, paní Malá,\nposílám tři reference z oboru: Tesařství Bárta, Stavebniny Kozel a Realitní kancelář Dvůr. U každé je krátký popis a výsledky.\nNa viděnou ve 14:30, Michal",
                                    why: "Tyhle tři zakázky jsou v nabídce pro Stavby Hruška v části Reference."), category: .important),
            Item(account: studio, key: "nabidka", ago: day, from: "Petr Hruška", subject: "Nabídka na web a konfigurátor",
                 body: "Dobrý den, pane Hruško,\n\nv příloze posílám nabídku na nový web a konfigurátor rodinných domů.", mine: true,
                 state: .me, chip: "Neodesláno", gist: "Nabídka pro Stavby Hruška leží v konceptech",
                 points: ["Koncept je hotový od včerejška, včetně přílohy.", "Petr ji chtěl mít den před prezentací."], topic: "Stavby Hruška",
                 proposal: Proposal(kind: .reply, label: "Odeslat nabídku", short: "Odeslat před prezentací ve 14:30", summary: "Odeslat nabídku hned, ať ji Petr stihne projít.",
                                    draft: "Dobrý den, pane Hruško,\nv příloze posílám nabídku na nový web a konfigurátor rodinných domů. Odpoledne ji projdeme společně.\nMichal",
                                    why: "Na schůzce 5. 11. jsi slíbil poslat ji den předem.", after: .them), category: .important),
            Item(account: personal, key: "david", ago: 113 * minute, from: "David Kříž", subject: "Oběd dneska platí?",
                 body: "Čau, platí ta jedna v Bistru Na Kovárně? Mám pak ve dvě schůzku, tak ať to stihnem.\n\nD.",
                 state: .me, chip: "Chce potvrzení", gist: "David se ptá, jestli platí dnešní oběd v jednu", topic: "Rodina a přátelé",
                 proposal: Proposal(kind: .reply, label: "Odeslat odpověď", short: "Potvrdit", summary: "Potvrdit. V kalendáři oběd máš a nic s ním nekoliduje.",
                                    draft: "Čau, platí. V jednu v Bistru Na Kovárně, do dvou tě pustím.", why: "David má ve 14:00 další schůzku, píše to v e-mailu.")),
            Item(account: studio, key: "ivana", ago: day + 2 * 3_600, from: "Ivana Marková", subject: "Podklady za říjen",
                 body: "Dobrý den,\n\nchybí mi dvě přijaté faktury za říjen, seznam posílám níže. Probereme to v půl dvanácté po telefonu.\n\nS pozdravem\nIvana Marková\nÚčetnictví Marková\n+420 123 884 120",
                 state: .me, chip: "Chce podklad", gist: "Účetní chybí dvě přijaté faktury za říjen",
                 points: ["Jde o hosting a licenci fontů.", "V 11:30 si kvůli tomu voláte."], topic: "Účetnictví",
                 proposal: Proposal(kind: .reply, label: "Odeslat s přílohami", short: "Přeposlat obě faktury", summary: "Obě faktury jsou v poště. Stačí je přeposlat.",
                                    draft: "Dobrý den, paní Marková,\nobě faktury posílám v příloze. V půl dvanácté si zavoláme.\nMichal", why: "Faktury přišly 6. 10. a 21. 10. na účet Studio."), category: .important),
            Item(account: studio, key: "klara", ago: day + 5 * 3_600, from: "Klára Dušková", subject: "Wireframy košíku hotové",
                 body: "Ahoj, košík mám hotový ve třech krocích, odkaz je ve Figmě v projektu Lípa.\n\nMám to zítra na kickoffu ukázat, nebo to necháme na příští týden?\n\nK.",
                 state: .me, chip: "Chce rozhodnutí", gist: "Klára se ptá, jestli má dnes ukázat wireframy košíku", topic: "Lípa & syn",
                 proposal: Proposal(kind: .reply, label: "Odeslat odpověď", short: "Ať je ukáže", summary: "Říct ano a dát jim deset minut na konci kickoffu.",
                                    draft: "Ahoj, ukaž je. Nech si na to posledních deset minut kickoffu.", why: "Radka minule chtěla vidět návrhy co nejdřív. Kickoff má 45 minut.")),
            Item(account: studio, key: "kvasnice", ago: 6 * day, from: "Pekárna Kvasnice", subject: "Cena údržby webu",
                 body: "Dobrý den,\n\nposílám cenu údržby: 4 500 Kč měsíčně bez DPH, v ceně jsou aktualizace a dvě hodiny úprav.\n\nMichal", mine: true,
                 state: .them, chip: "Bez odpovědi 6 dní", gist: "Poslal jsi cenu údržby a neozvali se",
                 points: ["Cenu 4 500 Kč měsíčně jsi poslal před šesti dny.", "Zítra v 8:00 s nimi máš konzultaci."], topic: "Pekárna Kvasnice",
                 proposal: Proposal(kind: .remind, label: "Odeslat připomenutí", short: "Připomenout se", summary: "Krátce se připomenout a navrhnout, že to proberete zítra.",
                                    draft: "Dobrý den,\njen se připomínám s cenou údržby z minulé středy. Zítra v osm máme konzultaci, můžeme to uzavřít tam.\nMichal",
                                    why: "Zítřejší konzultace je nejbližší příležitost to uzavřít.", after: .them), category: .important),
            Item(account: studio, key: "fotky", ago: 12 * day, from: "Radka Lípová", subject: "Fotky produktů",
                 body: "Ahoj, fotky produktů pošlu do pátku 20. 11., fotograf je má skoro hotové.\n\nRadka",
                 state: .them, chip: "Slíbila do 20. 11.", gist: "Radka slíbila fotky produktů do pátku, nepřišly",
                 points: ["Bez fotek nejde začít s importem produktů.", "Ondra kvůli tomu hlásí den zpoždění."], topic: "Lípa & syn",
                 proposal: Proposal(kind: .remind, label: "Odeslat připomenutí", short: "Připomenout se", summary: "Zeptat se na fotky, ideálně ještě před kickoffem.",
                                    draft: "Ahoj Radko,\njak to vypadá s fotkami produktů? Bez nich nemůžeme spustit import.\nMichal", why: "Termín byl v pátek 20. 11.", after: .them), category: .important, addr: "radka@lipa-a-syn.example"),
            Item(account: personal, key: "skolka", ago: day + 3 * 3_600, from: "Školka Sluníčko", subject: "Vánoční besídka 16. 12.",
                 body: "Vážení rodiče,\n\nvánoční besídka bude ve středu 16. 12. od 16:00. Prosíme o cukroví na společný stůl.\n\nDěkujeme, paní učitelky",
                 state: .fyi, chip: "Termín", gist: "Vánoční besídka 16. 12. v 16:00, prosí o cukroví", topic: "Rodina a přátelé",
                 proposal: Proposal(kind: .calendar, label: "Přidat do kalendáře", short: "Přidat do kalendáře",
                                    summary: "Přidat besídku do osobního kalendáře a den předem si vyhradit čas na cukroví.",
                                    why: "Školka chce cukroví na společný stůl, takže se hodí připomínka den předem.",
                                    events: [
                                        ProposedEvent(title: "Vánoční besídka ve školce", date: ymd(party), start: "16:00", durationMinutes: 90,
                                                      location: "Školka Sluníčko", note: "Vzít cukroví na společný stůl."),
                                        ProposedEvent(title: "Upéct cukroví na besídku", date: ymd(cal.date(byAdding: .day, value: -1, to: party)!), start: "18:00",
                                                      durationMinutes: 90, note: "Den před besídkou.", guessed: true),
                                    ])),
            Item(account: club, key: "zapis", ago: day + 6 * 3_600, from: "Petr Novotný", subject: "Zápis z výboru",
                 body: "Zdravím všechny,\n\nv příloze je zápis z pondělního výboru. Hlavní bod: oprava plotu u hřiště se přesouvá na jaro, na podzim už nejsou lidi.\n\nDalší výbor je ve čtvrtek v 17:00. Petr",
                 state: .fyi, chip: "Na vědomí", gist: "Zápis z výboru: plot u hřiště až na jaro",
                 points: ["Oprava plotu se přesouvá na jaro, na podzim nejsou lidi.", "Další výbor je ve čtvrtek v 17:00."], topic: "Spolek",
                 proposal: Proposal(kind: .archive, label: "Archivovat", short: "Nic po tobě nechce", summary: "Stačí vzít na vědomí.")),
            Item(account: club, key: "brigada", ago: 5 * 3_600, from: "Hana Veselá", subject: "Brigáda na hřišti v sobotu",
                 body: "Ahoj, v sobotu od devíti hrabeme listí na hřišti. Kdo má hrábě, vezměte je s sebou.\n\nHanka",
                 state: .fyi, chip: "Pozvánka", gist: "Brigáda na hřišti v sobotu od devíti", topic: "Spolek",
                 proposal: Proposal(kind: .calendar, label: "Přidat do kalendáře", short: "Přidat do kalendáře", summary: "Přidat brigádu na sobotu od 9:00.",
                                    why: "Hanka píše „v sobotu od devíti“, konec neuvádí.",
                                    events: [
                                        ProposedEvent(title: "Brigáda na hřišti", date: ymd(saturday), start: "09:00", durationMinutes: 180,
                                                      location: "Hřiště Na Kopci", note: "Vzít hrábě.", guessed: true),
                                    ])),
            Item(account: studio, key: "alza", ago: 5 * 3_600, from: "Alza.cz", subject: "Black Friday: slevy až 50 %",
                 body: "Black Friday je tady. Notebooky, telefony a příslušenství se slevou až 50 %, jen do neděle.",
                 state: .fyi, chip: "Newsletter", gist: "Alza posílá černopáteční slevy", topic: nil,
                 proposal: Proposal(kind: .archive, label: "Archivovat", short: "Nic po tobě nechce", summary: "Reklama, stačí archivovat."), category: .newsletter),
            Item(account: personal, key: "vodafone", ago: 2 * day, from: "Vodafone", subject: "Vyúčtování za listopad",
                 body: "Vaše vyúčtování za listopad je připravené. Částka 649 Kč bude stržena 5. 12. z vašeho účtu.",
                 state: .fyi, chip: "Platba 5. 12.", gist: "Vodafone strhne 5. 12. za listopad 649 Kč", topic: nil,
                 proposal: Proposal(kind: .archive, label: "Archivovat", short: "Strhne se samo", summary: "Platba proběhne inkasem, nic dělat nemusíš."), category: .notification, unread: false),
            Item(account: studio, key: "vyhra", ago: 3 * 3_600, from: "Ceny ZDARMA", subject: "Gratulujeme, vyhrál jste iPhone 18",
                 body: "Klikněte na odkaz a zadejte číslo karty pro ověření výhry.",
                 state: .done, chip: "Podvod", gist: "Podvodná výhra iPhonu, chce číslo karty", topic: nil,
                 proposal: Proposal(kind: .archive, label: "Archivovat", summary: "Podvod, neotvírat odkaz."), category: .spam),
        ]

        let addresses = ["radka": "radka@lipa-a-syn.example", "jana": "jana.mala@stavby-hruska.example", "david": "david.kriz@example.com",
                         "ivana": "ivana@ucetni-markova.example", "klara": "klara@studio.example",
                         "nabidka": "petr.hruska@stavby-hruska.example", "kvasnice": "objednavky@pekarna-kvasnice.example",
                         "skolka": "info@skolka-slunicko.example", "brigada": "hana.vesela@na-kopci.example", "alza": "newsletter@alza.example",
                         "vodafone": "vyuctovani@vodafone.example", "vyhra": "ceny@vyhra-zdarma.example"]
        let tones: [String: Tone] = ["radka": .urgent, "jana": .neutral, "david": .friendly, "ivana": .neutral, "klara": .friendly, "fotky": .neutral,
                                     "skolka": .friendly, "zapis": .neutral, "brigada": .friendly, "alza": .neutral, "vodafone": .neutral, "vyhra": .neutral]

        // This week's events, on the same days and hours as in the prototype.
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = .current
        let monday = Int64((iso.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()).timeIntervalSince1970)
        func event(_ day: Int64, _ start: Int64, _ end: Int64, _ title: String, _ place: String, _ account: Int64,
                   people: [(String, String)] = [], video: String = "", tentative: Bool = false, kind: CalendarEvent.Kind = .event) throws {
            try store.saveEvent(CalendarEvent(accountId: account, title: title, start: monday + day * 86_400 + start * 60, end: monday + day * 86_400 + end * 60,
                                              location: place, video: video, status: tentative ? "tentative" : "confirmed",
                                              attendees: people.map { Attendee(name: $0.0, email: $0.1) }, kind: kind))
        }
        /// A whole-day entry, the way Google sends a working location or a birthday.
        func wholeDay(_ day: Int64, _ title: String, _ account: Int64, kind: CalendarEvent.Kind) throws {
            let start = Int64(iso.date(byAdding: .day, value: Int(day), to: Date(timeIntervalSince1970: TimeInterval(monday)))!.timeIntervalSince1970)
            let end = Int64(iso.date(byAdding: .day, value: Int(day) + 1, to: Date(timeIntervalSince1970: TimeInterval(monday)))!.timeIntervalSince1970)
            try store.saveEvent(CalendarEvent(accountId: account, title: title, start: start, end: end, kind: kind, allDay: true))
        }
        try event(0, 600, 660, "Workshop obsahu, Lípa & syn", "", studio, people: [("Radka Lípová", "radka@lipa-a-syn.example")], video: "meet")
        try event(0, 840, 870, "Hovor s Pekárnou Kvasnice", "Telefon", studio)
        try event(1, 540, 570, "Týdenní plán s týmem", "", studio, people: [("Klára Dušková", "klara@studio.example")], video: "meet")
        try event(1, 600, 645, "Kickoff e-shopu Lípa & syn", "", studio, people: [("Radka Lípová", "radka@lipa-a-syn.example"), ("Tomáš Beran", "tomas@beran-marketing.example")], video: "meet")
        try event(1, 690, 720, "Hovor s účetní", "Telefon", studio, people: [("Ivana Marková", "ivana@ucetni-markova.example")])
        try event(1, 780, 840, "Oběd s Davidem", "Náměstí Míru, Praha", personal, people: [("David Kříž", "david.kriz@example.com")])
        try event(1, 870, 930, "Prezentace nabídky, Stavby Hruška", "", studio, people: [("Petr Hruška", "petr.hruska@stavby-hruska.example"), ("Jana Malá", "jana.mala@stavby-hruska.example")], video: "meet")
        try event(1, 960, 985, "1:1 s Klárou", "V kanceláři", studio, people: [("Klára Dušková", "klara@studio.example")])
        try event(1, 1050, 1070, "Vyzvednout Emu ze školky", "Školka Sluníčko", personal)
        try event(2, 480, 540, "Konzultace, Pekárna Kvasnice", "", studio, video: "meet")
        try event(2, 660, 720, "Retro sprintu", "", studio, video: "meet")
        try event(2, 900, 960, "Zubař", "MUDr. Šimek", personal)
        try event(3, 780, 870, "Workshop, Stavby Hruška", "U klienta", studio, people: [("Petr Hruška", "petr.hruska@stavby-hruska.example")], tentative: true)
        try event(3, 1020, 1080, "Výbor spolku", "Klubovna", club, people: [("Petr Novotný", "petr.novotny@na-kopci.example")])
        try event(4, 570, 600, "Shrnutí týdne", "", studio, video: "meet")
        try event(4, 720, 810, "Oběd s rodiči", "U Lípy", personal)
        // One of each kind Google Calendar has besides meetings, and a weekend.
        try event(2, 750, 870, "Psaní nabídek", "", studio, kind: .focusTime)
        try event(4, 900, 1080, "Mimo kancelář", "", studio, kind: .outOfOffice)
        try wholeDay(0, "Z domova", studio, kind: .workingHome)
        try wholeDay(1, "V kanceláři", studio, kind: .workingOffice)
        try wholeDay(3, "Narozeniny: Klára Dušková", personal, kind: .birthday)
        try event(5, 600, 720, "Brigáda na hřišti", "Hřiště Na Kopci", club)

        try store.ingest(items.map { i in
            IncomingMessage(accountId: i.account, providerId: "demo-\(i.key)", providerThreadId: "demo-\(i.key)", date: now - i.ago,
                            fromName: i.from, fromAddr: i.addr ?? addresses[i.key] ?? "\(i.key)@example.com", subject: i.subject,
                            snippet: String(i.body.replacingOccurrences(of: "\n", with: " ").prefix(120)), bodyText: i.body,
                            flags: i.mine ? [.sent] : i.unread ? [.unread] : [],
                            // The sample newsletter can be left like a real one; the address leads nowhere.
                            unsubscribe: i.category == .newsletter ? Unsubscribe(url: "https://\(i.key).example/odhlasit") : nil)
        })
        let rows = try store.threads(limit: 50)
        for i in items {
            guard let row = rows.first(where: { $0.subject == i.subject }) else { continue }
            try store.saveTriage(TriageRecord(threadId: row.id, state: i.state, chip: i.chip, gist: i.gist, points: i.points,
                                              proposal: i.proposal, topic: i.topic, category: i.category, tone: tones[i.key], model: "ukázka", promptVersion: 0, inputHash: "demo"))
            if i.category == .spam || i.category == .newsletter { try store.setCategory(row.id, i.category, byUser: false) }
        }
        // An invitation with its event, to show answering one from the mail.
        // Tomorrow at ten, so it can always still be answered.
        let handover = Int64(iso.startOfDay(for: Date()).timeIntervalSince1970) + 86_400 + 600 * 60
        let handoverId = "predani-podkladu@stavby-hruska.example"
        try store.saveEvent(CalendarEvent(accountId: studio, title: "Předání podkladů ke konfigurátoru", start: handover, end: handover + 2_700,
                                          location: "Stavby Hruška, Brno", status: "tentative",
                                          attendees: [Attendee(name: "Jana Malá", email: "jana.mala@stavby-hruska.example", response: "accepted"),
                                                      Attendee(name: "Petr Hruška", email: "petr.hruska@stavby-hruska.example")],
                                          icalUID: handoverId, myResponse: "needsAction"))
        try store.ingest([IncomingMessage(
            accountId: studio, providerId: "demo-pozvanka", providerThreadId: "demo-pozvanka", date: now - 50 * minute,
            fromName: "Jana Malá", fromAddr: "jana.mala@stavby-hruska.example", subject: "Pozvánka: Předání podkladů ke konfigurátoru",
            snippet: "Posílám pozvánku na předání podkladů ke konfigurátoru.",
            bodyText: "Dobrý den,\n\nposílám pozvánku na předání podkladů ke konfigurátoru. Sejdeme se u nás v Brně, zabere to tři čtvrtě hodiny.\n\nJana Malá",
            flags: [.unread],
            invite: Invite(uid: handoverId, title: "Předání podkladů ke konfigurátoru", start: handover, end: handover + 2_700, location: "Stavby Hruška, Brno",
                           organizerName: "Jana Malá", organizerEmail: "jana.mala@stavby-hruska.example", attendees: 3))])
        if let row = try store.threads(limit: 50).first(where: { $0.subject.hasPrefix("Pozvánka: Předání") }) {
            try store.saveTriage(TriageRecord(threadId: row.id, state: .me, chip: "pozvánka", gist: "Jana zve zítra v 10:00 na předání podkladů v Brně",
                                              points: ["Předání zabere tři čtvrtě hodiny.", "Pozvaný je i Petr Hruška."], proposal: nil, topic: nil,
                                              category: .normal, tone: .neutral, model: "ukázka", promptVersion: 0, inputHash: "demo"))
        }
        for n in [
            ("radka@lipa-a-syn.example", "Radka Lípová vede rodinný e-shop Lípa & syn, který pro ni stavíš. Řešíte spuštění nového e-shopu do 15. února.",
             ["Slíbil jsi jí harmonogram do pátku 20. 11.", "Ona slíbila fotky produktů do 20. 11., zatím nepřišly.", "Rozhoduje o rozpočtu."],
             "Lípa & syn", "majitelka", "ty", "strained", "Spolupráce je přátelská, poslední dva týdny ale tlačí na termíny kvůli harmonogramu."),
            ("jana.mala@stavby-hruska.example", "Jana Malá má ve Stavbách Hruška na starosti obchod a chystá s tebou dnešní prezentaci nabídky.",
             ["Chce reference ze stavebnictví."], "Stavby Hruška", "obchod", "vy", "neutral", ""),
            ("petr.hruska@stavby-hruska.example", "Petr Hruška je jednatel Staveb Hruška a rozhoduje o zakázce na nový web s konfigurátorem domů.",
             ["Nemá rád dlouhé prezentace, chce rychle čísla.", "Nabídku chtěl mít den před prezentací."],
             "Stavby Hruška", "jednatel", "vy", "good", "Na první schůzce byl spokojený a rozhoduje rychle."),
            ("tomas@beran-marketing.example", "Tomáš Beran je externí marketér e-shopu Lípa & syn.",
             ["Na kickoffu 12. 11. chyběl.", "Potřebuje přístup do Analytics do pátku."], "Beran Marketing", "externí marketér", "vy", "neutral", ""),
            ("klara@studio.example", "Klára Dušková je designérka ve tvém týmu, teď kreslí košík pro Lípu & syna.",
             ["Chce víc navrhovat a míň kódovat."], "Studio", "designérka", "ty", "good", ""),
            ("david.kriz@example.com", "David Kříž je kamarád, dnes spolu obědváte.", ["Ve 14:00 má další schůzku."], "", "kamarád", "ty", "good", ""),
            ("ivana@ucetni-markova.example", "Ivana Marková je tvoje účetní.", ["Chybí jí dvě faktury za říjen.", "Dnes v 11:30 si voláte."],
             "Účetnictví Marková", "účetní", "vy", "neutral", ""),
        ] {
            // A large message count keeps the sample notes from reporting new mail since they were written.
            try store.saveContactNote(ContactNote(address: n.0, summary: n.1, facts: n.2, messageCount: 9_999, model: "ukázka",
                                                  company: n.3, role: n.4, formality: n.5, sentiment: n.6, sentimentNote: n.7))
        }
        try seedHistory(store, studio: studio, personal: personal, now: now)
    }

    /// Older, finished mail with the people above, so the contact panel has months of history to work from.
    private static func seedHistory(_ store: Store, studio: Int64, personal: Int64, now: Int64) throws {
        struct Person {
            var key, name, address, vocative: String
            var account: Int64
            var informal: Bool
            var threads, months: Int
            var topic: String?
            var category: MailCategory
            var subjects: [String]
            /// Tones of the most recent conversations, oldest first; earlier ones are calm.
            var recent: [Tone]
        }
        let people = [
            Person(key: "radka", name: "Radka Lípová", address: "radka@lipa-a-syn.example", vocative: "Radko", account: studio, informal: true, threads: 22, months: 8,
                   topic: "Lípa & syn", category: .important,
                   subjects: ["Texty na úvodní stránku", "Kategorie v e-shopu", "Doprava a platby", "Cena za úpravy", "Logo ve vyšším rozlišení",
                              "Faktura za září", "Schůzka příští týden", "Obchodní podmínky", "Newsletter pro zákazníky", "Fotky ze skladu"],
                   recent: [.friendly, .neutral, .urgent, .tense]),
            Person(key: "jana", name: "Jana Malá", address: "jana.mala@stavby-hruska.example", vocative: "paní Malá", account: studio, informal: false,
                   threads: 5, months: 3, topic: "Stavby Hruška", category: .important,
                   subjects: ["Podklady k poptávce", "Termín schůzky", "Doplnění zadání", "Fotky realizací"], recent: [.neutral]),
            Person(key: "petr", name: "Petr Hruška", address: "petr.hruska@stavby-hruska.example", vocative: "pane Hruško", account: studio, informal: false,
                   threads: 4, months: 3, topic: "Stavby Hruška", category: .important,
                   subjects: ["Poptávka nového webu", "Konfigurátor domů", "Rozpočet"], recent: [.neutral, .friendly]),
            Person(key: "tomas", name: "Tomáš Beran", address: "tomas@beran-marketing.example", vocative: "pane Berane", account: studio, informal: false,
                   threads: 3, months: 2, topic: "Lípa & syn", category: .normal, subjects: ["Kampaně na Black Friday", "Měření konverzí"], recent: [.neutral, .urgent]),
            Person(key: "klara", name: "Klára Dušková", address: "klara@studio.example", vocative: "Kláro", account: studio, informal: true, threads: 14, months: 10,
                   topic: nil, category: .normal, subjects: ["Návrh košíku", "Ikony", "Dovolená", "Kurz Figmy", "Revize webu Kvasnice"], recent: [.friendly]),
            Person(key: "david", name: "David Kříž", address: "david.kriz@example.com", vocative: "Davide", account: personal, informal: true, threads: 8, months: 12,
                   topic: "Rodina a přátelé", category: .normal, subjects: ["Pivo v pátek?", "Fotky z chaty", "Narozeniny Petry", "Běh v sobotu"], recent: [.friendly]),
            Person(key: "ivana", name: "Ivana Marková", address: "ivana@ucetni-markova.example", vocative: "paní Marková", account: studio, informal: false,
                   threads: 10, months: 11, topic: "Účetnictví", category: .important,
                   subjects: ["Podklady za srpen", "DPH za 3. čtvrtletí", "Chybějící faktura", "Přiznání k dani"], recent: [.neutral]),
        ]
        let lines = (
            informalThem: ["Posílám, mrkni na to, až budeš mít chvilku.", "Máš to už hotové? Potřebuju to do konce týdne.", "Díky moc, vypadá to dobře.",
                           "Můžeš mi poslat aktuální verzi?", "Jsem pro, jen bych změnila pořadí."],
            informalMe: ["Jasně, pošlu to zítra.", "Díky, zapracuju to.", "Tady je nová verze, dej vědět.", "Hotovo, můžeš to zkontrolovat."],
            formalThem: ["Posílám podklady, můžete se na ně podívat?", "Děkuji za zaslání, prosím ještě o doplnění ceny.", "Vyhovuje vám termín ve čtvrtek?",
                         "Zasílám požadované dokumenty."],
            formalMe: ["Děkuji, podívám se na to do zítřka.", "Posílám doplněnou verzi.", "Čtvrtek mi vyhovuje.", "Děkuji, vše je v pořádku."])
        var rng = SplitMix(state: 2026)
        func pick<T>(_ a: [T]) -> T { a[Int(rng.next() % UInt64(a.count))] }
        func between(_ lo: Int64, _ hi: Int64) -> Int64 { lo + Int64(rng.next() % UInt64(hi - lo)) }

        var messages: [IncomingMessage] = []
        var plan: [(person: Person, thread: String, subject: String, last: Int64, index: Int)] = []
        for p in people {
            let account = try store.accounts().first { $0.id == p.account }
            let me = (name: "Michal", address: account?.email ?? "michal@studio.example")
            // Working hours, local time: a random day, then between 8:00 and 17:00.
            let offset = Int64(TimeZone.current.secondsFromGMT())
            let starts = (0..<p.threads).map { _ -> Int64 in
                let day = now - between(3 * 86_400, Int64(p.months) * 30 * 86_400)
                return day - (day + offset) % 86_400 + 8 * 3_600 + between(0, 9 * 3_600)
            }.sorted()
            for (n, start) in starts.enumerated() {
                let subject = p.subjects[n % p.subjects.count]
                let thread = "hist-\(p.key)-\(n)"
                var date = start
                var theirTurn = rng.next() % 10 < 6
                let count = 2 + Int(rng.next() % 2)
                for k in 0..<count {
                    let first = p.name.split(separator: " ")[0]
                    let body = p.informal
                        ? (theirTurn ? "Ahoj Michale,\n\(pick(lines.informalThem))\n\(first)" : "Ahoj \(p.vocative),\n\(pick(lines.informalMe))\nMichal")
                        : (theirTurn ? "Dobrý den,\n\(pick(lines.formalThem))\n\nS pozdravem\n\(p.name)" : "Dobrý den, \(p.vocative),\n\(pick(lines.formalMe))\n\nS pozdravem, Michal")
                    messages.append(IncomingMessage(
                        accountId: p.account, providerId: "\(thread)-\(k)", providerThreadId: thread, date: date,
                        fromName: theirTurn ? p.name : me.name, fromAddr: theirTurn ? p.address : me.address,
                        recipients: [theirTurn ? me.address : "\(p.name) <\(p.address)>"], subject: k == 0 ? subject : "Re: \(subject)",
                        snippet: String(body.replacingOccurrences(of: "\n", with: " ").prefix(120)), bodyText: body,
                        flags: theirTurn ? [] : [.sent], inInbox: false))
                    date += theirTurn ? between(1_800, 10 * 3_600) : between(1_200, 6 * 3_600)
                    theirTurn.toggle()
                }
                plan.append((p, thread, subject, date, n))
            }
        }
        try store.ingest(messages)
        for item in plan {
            guard let id = try store.threadId(accountId: item.person.account, providerThreadId: item.thread) else { continue }
            let fromEnd = item.person.threads - 1 - item.index
            let tone = fromEnd < item.person.recent.count ? item.person.recent[item.person.recent.count - 1 - fromEnd]
                                                           : (item.person.informal ? .friendly : .neutral)
            try store.saveTriage(TriageRecord(threadId: id, state: .done, chip: "Vyřízeno", gist: item.subject, points: [], proposal: nil,
                                              topic: item.person.topic, category: item.person.category, tone: tone,
                                              model: "ukázka", promptVersion: 0, inputHash: "demo"))
        }
    }
}

/// Small deterministic random numbers, so the sample history is the same on every reset.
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
