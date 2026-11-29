import Foundation

/// What a typed or dictated sentence says about a new event.
public struct ParsedEvent: Sendable, Equatable {
    /// 0 = Monday. May point past Friday ("zítra" said on a Friday).
    public var day: Int
    /// Minutes from midnight; nil when the sentence gave no time.
    public var start: Int?
    /// Minutes.
    public var duration: Int
    public var title: String
    /// Names as they were said after "s" ("Petrem", "Radkou"), not yet matched to anyone.
    public var people: [String]
    /// The sentence asked for a video call.
    public var video: Bool

    public init(day: Int, start: Int?, duration: Int, title: String, people: [String] = [], video: Bool = false) {
        self.day = day; self.start = start; self.duration = duration; self.title = title; self.people = people; self.video = video
    }
}

/// Reads Czech sentences like "zítra v 10 káva s Petrem" or "ve čtvrtek ve tři na půl hodiny zubař".
/// Local and instant, so the preview can follow every keystroke; anything it cannot read stays in the title.
public enum EventParser {
    static let weekdays = ["pondělí": 0, "úterý": 1, "středa": 2, "středu": 2, "čtvrtek": 3, "pátek": 4, "sobota": 5, "sobotu": 5, "neděle": 6, "neděli": 6]
    static let relative = ["dnes": 0, "dneska": 0, "zítra": 1, "pozítří": 2]
    static let numbers = ["jednu": 1, "dvě": 2, "tři": 3, "čtyři": 4, "pět": 5, "šest": 6, "sedm": 7, "osm": 8,
                          "devět": 9, "deset": 10, "jedenáct": 11, "dvanáct": 12]

    /// Words people say around the request that are not part of the event.
    static let fillers: Set<String> = ["hele", "prosím", "bych", "bysme", "bychom", "potřeboval", "potřebovala", "potřebovali", "potřebuju",
                                       "potřebuji", "potřebujeme", "chtěl", "chtěla", "chci", "tady", "přidej", "udělej", "naplánuj", "domluv",
                                       "mi", "si", "nějaký", "nějakou", "mít", "dej"]
    static let videoWords: Set<String> = ["online", "meet", "videohovor", "videocall"]

    public static func parse(_ text: String, today: Int) -> ParsedEvent {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
        var people: [String] = []
        var video = false
        var day = today
        var start: Int?
        var end: Int?
        var duration = 60
        var kept: [String] = []

        func dayIndex(_ w: String) -> Int? { weekdays[w] ?? relative[w].map { today + $0 } }
        func word(_ i: Int) -> String? { i < words.count ? words[i].lowercased() : nil }

        var i = 0
        while i < words.count {
            let w = words[i].lowercased()
            if let d = dayIndex(w) { day = d; i += 1; continue }
            if ["v", "ve", "na"].contains(w), let n = word(i + 1), let d = dayIndex(n) { day = d; i += 2; continue }

            if w == "na", let n = word(i + 1) {
                let unit = word(i + 2) ?? ""
                if let v = Int(n), unit.hasPrefix("min") { duration = v; i += 3; continue }
                if let v = Int(n), unit.hasPrefix("h") { duration = v * 60; i += 3; continue }
                if n == "hodinu" { duration = 60; i += 2; continue }
                if n == "půl", unit.hasPrefix("hodin") { duration = 30; i += 3; continue }
                if let v = numbers[n], unit.hasPrefix("hodin") { duration = v * 60; i += 3; continue }
            }

            if start == nil, ["v", "ve", "od"].contains(w), let n = word(i + 1), let t = time(n) ?? numbers[n].map({ afternoon($0) * 60 }) {
                start = t
                i += 2
                if let sep = word(i), ["do", "-", "–"].contains(sep), let n2 = word(i + 1), let e = time(n2) { end = e; i += 2 }
                continue
            }
            if start == nil, let range = Optional(w.split(whereSeparator: { $0 == "-" || $0 == "–" })), range.count == 2,
               let s = time(String(range[0])), let e = time(String(range[1])) {
                start = s; end = e; i += 1; continue
            }
            if fillers.contains(w) { i += 1; continue }
            if videoWords.contains(w) { video = true; i += 1; continue }
            if w == "google", word(i + 1) == "meet" { video = true; i += 2; continue }
            if w == "call" { video = true }
            if ["s", "se"].contains(w), let n = word(i + 1), !fillers.contains(n), dayIndex(n) == nil, n.first?.isLetter == true {
                people.append(words[i + 1])
                kept.append(words[i]); kept.append(words[i + 1])
                i += 2
                continue
            }
            kept.append(words[i])
            i += 1
        }
        if let s = start, let e = end, e > s { duration = e - s }
        var title = kept.joined(separator: " ")
        if let first = title.first { title = first.uppercased() + title.dropFirst() }
        return ParsedEvent(day: day, start: start, duration: duration, title: title, people: people, video: video)
    }

    /// "ve tři" in a work calendar means 15:00.
    static func afternoon(_ hour: Int) -> Int { hour < 8 ? hour + 12 : hour }

    /// "10", "10:30" or "10.30" as minutes from midnight.
    static func time(_ w: String) -> Int? {
        let parts = w.split(omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == "." })
        guard (1...2).contains(parts.count), parts[0].count <= 2, let h = Int(parts[0]), (0...23).contains(h) else { return nil }
        var m = 0
        if parts.count == 2 {
            guard parts[1].count == 2, let mm = Int(parts[1]), (0..<60).contains(mm) else { return nil }
            m = mm
        }
        return afternoon(h) * 60 + m
    }
}
