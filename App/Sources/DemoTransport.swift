import Foundation
import NodAI

/// Stands in for the Claude API when there is no key and the mail is sample mail. Answers after a short
/// pause with prepared results, so the queue can be watched; the results carry the model name "ukázka".
struct DemoTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: .milliseconds(Int.random(in: 1_400...2_400)))
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        let result = Self.answers.first { body.contains($0.key) }?.value ?? Self.fallback
        let text = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        let json = #"{"id":"msg_demo","model":"ukázka","stop_reason":"end_turn","content":[{"type":"text","text":"# + text
            + #"}],"usage":{"input_tokens":0,"output_tokens":0}}"#
        return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    static let fallback = #"{"state":"fyi","category":"normal","tone":"neutral","chip":"Na vědomí","gist":"Nová zpráva","points":[],"topic":"","proposal":{"kind":"none","label":"","short":"","summary":"","draft":"","why":"","after":"done"}}"#

    static let answers: [String: String] = [
        "Analytics na novém e-shopu": #"""
        {"state":"me","category":"important","tone":"urgent","chip":"Chce přístup","gist":"Tomáš potřebuje do pátku přístup do Google Analytics",
         "points":["Bez přístupu nestihne nastavit prosincové kampaně.","Na kickoffu chyběl, rozsah zná jen z e-mailu."],"topic":"Lípa & syn",
         "proposal":{"kind":"reply","label":"Odeslat odpověď","short":"Slíbit přístup do čtvrtka",
          "summary":"Potvrdit, že přístup dostane do čtvrtka, a zeptat se na jeho Google účet.",
          "draft":"Dobrý den, pane Berane,\npřístup do Analytics vám zařídím do čtvrtka. Na jakou adresu Google účtu ho mám poslat?\nMichal",
          "why":"Termín je pátek a přístupy spravuje Radka, potřebuje den předem.","after":"them"}}
        """#,
        "Objednávka doručena": #"""
        {"state":"done","category":"notification","tone":"neutral","chip":"Doručeno","gist":"Rohlík doručil objednávku 48213","points":[],"topic":"",
         "proposal":{"kind":"archive","label":"Archivovat","short":"Nic po tobě nechce","summary":"Jen potvrzení doručení.","draft":"","why":"","after":"done"}}
        """#,
        "Posun prezentace": #"""
        {"state":"me","category":"important","tone":"neutral","chip":"Chce posunout","gist":"Petr Hruška chce posunout dnešní prezentaci na 15:00",
         "points":["Jana se zdrží na stavbě.","V 15:00 máš volno, do 16:00 nic dalšího."],"topic":"Stavby Hruška",
         "proposal":{"kind":"reply","label":"Odeslat odpověď","short":"Souhlasit s 15:00",
          "summary":"Souhlasit s posunem a přesunout schůzku v kalendáři na 15:00.",
          "draft":"Dobrý den, pane Hruško,\n15:00 mi vyhovuje, schůzku přesouvám. Odkaz na Teams zůstává stejný.\nMichal",
          "why":"Ve 14:30 máš prezentaci a po ní volno do 16:00.","after":"done"}}
        """#,
    ]
}
