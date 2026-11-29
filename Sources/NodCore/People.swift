import Foundation

/// Whether two people use "ty" or "vy" with each other, read from how they write.
public enum Formality {
    public enum Form: String, Sendable, Hashable { case ty, vy }

    public struct Reading: Sendable, Hashable {
        /// How the other person addresses the owner, and how the owner addresses them.
        public var them: Form?
        public var you: Form?
        public init(them: Form? = nil, you: Form? = nil) { self.them = them; self.you = you }
    }

    static let informal = ["ahoj", "čau", "čauky", "nazdar", "zdravím tě", "díky", "dík", "máš", "můžeš", "pošleš", "pošli", "víš",
                           "budeš", "jsi", "chceš", "potřebuješ", "dej mi", "napiš", "tobě", "tvůj", "tvoje", "tvoji", "s tebou"]
    static let formal = ["dobrý den", "vážen*", "s pozdravem", "děkuji", "vám", "vás", "váš", "vaše", "vaši", "můžete", "pošlete",
                         "jste", "byste", "budete", "chcete", "potřebujete", "napište", "dejte mi", "s vámi", "pane", "paní"]

    /// One message: ty, vy, or nil when it gives no clear sign. A marker ending in * matches word beginnings.
    public static func form(of text: String) -> Form? {
        let words = text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        let joined = " " + words.joined(separator: " ") + " "
        func score(_ markers: [String]) -> Int {
            markers.reduce(0) { n, m in
                m.hasSuffix("*") ? n + words.filter { $0.hasPrefix(String(m.dropLast())) }.count
                                 : n + joined.components(separatedBy: " \(m) ").count - 1
            }
        }
        let ty = score(informal), vy = score(formal)
        if ty > vy { return .ty }
        if vy > ty { return .vy }
        return nil
    }

    /// The prevailing form on each side.
    public static func read(_ messages: [(text: String, fromOwner: Bool)]) -> Reading {
        func majority(_ forms: [Form]) -> Form? {
            let ty = forms.filter { $0 == .ty }.count, vy = forms.count - ty
            return ty == vy ? nil : (ty > vy ? .ty : .vy)
        }
        return Reading(them: majority(messages.filter { !$0.fromOwner }.compactMap { form(of: $0.text) }),
                       you: majority(messages.filter { $0.fromOwner }.compactMap { form(of: $0.text) }))
    }
}

public enum People {
    /// Providers of personal mailboxes: their domain says nothing about a company.
    /// example.com is the reserved test domain used by sample data.
    public static let freeMail: Set<String> = ["gmail.com", "googlemail.com", "seznam.cz", "email.cz", "post.cz", "centrum.cz", "atlas.cz",
                                               "volny.cz", "icloud.com", "me.com", "mac.com", "outlook.com", "hotmail.com", "live.com",
                                               "yahoo.com", "proton.me", "protonmail.com", "gmx.com", "gmx.net", "example.com"]

    public static func domain(of address: String) -> String? {
        guard let at = address.lastIndex(of: "@") else { return nil }
        let d = address[address.index(after: at)...].lowercased()
        return freeMail.contains(d) ? nil : d
    }

    /// "stavby-hruska.cz" → "Stavby Hruska". A guess, used until Claude names the company.
    public static func companyGuess(_ domain: String) -> String {
        let name = domain.split(separator: ".").dropLast().last.map(String.init) ?? domain
        return name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// A Czech or international phone number written in a signature.
    public static func phone(in text: String) -> String? {
        let pattern = #"(\+\d{3}[ \u00A0]?)?\b\d{3}[ \u00A0]?\d{3}[ \u00A0]?\d{3}\b"#
        guard let r = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[r]).replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// Median of the waits between a message and the other side's next one, within each conversation.
    /// Waits longer than 30 days are not answers and are left out.
    public static func replyTimes(_ threads: [[(date: Int64, fromOwner: Bool)]]) -> (theirs: Int?, yours: Int?) {
        var theirs: [Int] = [], yours: [Int] = []
        for messages in threads {
            let sorted = messages.sorted { $0.date < $1.date }
            for (a, b) in zip(sorted, sorted.dropFirst()) where a.fromOwner != b.fromOwner {
                let wait = Int(b.date - a.date)
                guard wait >= 0, wait <= 30 * 86_400 else { continue }
                if b.fromOwner { yours.append(wait) } else { theirs.append(wait) }
            }
        }
        func median(_ v: [Int]) -> Int? { v.isEmpty ? nil : v.sorted()[v.count / 2] }
        return (median(theirs), median(yours))
    }
}
