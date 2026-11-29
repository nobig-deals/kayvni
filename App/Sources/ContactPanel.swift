import NodCore
import SwiftUI

/// Beside a conversation: who the sender is, how you two write, the mood lately, what is open,
/// when you meet, and who else from their company writes to you.
struct ContactPanel: View {
    @Environment(AppModel.self) private var model
    let person: ContactProfile

    private var note: ContactNote? { person.note }
    private var stats: ContactStats { person.stats }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header

                card("Claude o \(pron.loc) ví") { summary }

                if !person.open.isEmpty {
                    card("Rozjeté", rows: true) {
                        rows(person.open) { row in
                            Button { model.openThread(row.id) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Circle().fill(row.state == .me ? Theme.accent : Theme.warn).frame(width: 7, height: 7).offset(y: -1.5)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row.gist ?? row.subject).lineLimit(3).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                        Text(row.state == .me ? "Čeká na tebe" : "Čekáš na \(pron.acc)").font(.system(size: 11.5))
                                            .foregroundStyle(row.state == .me ? Theme.accentText : Theme.warnText)
                                    }
                                    Spacer(minLength: 0)
                                    chevron
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                card("Jak si píšete") { writing }

                if !stats.tones.isEmpty || !(note?.sentimentNote.isEmpty ?? true) {
                    card("Nálada") { mood }
                }

                if !person.events.isEmpty {
                    card("Schůzky", rows: true) {
                        let now = Int64(Date().timeIntervalSince1970)
                        rows(person.events) { e in
                            Button { model.openEvent(e) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(e.title).lineLimit(2).multilineTextAlignment(.leading)
                                        Text((e.end < now ? "Naposledy " : "") + when(e)).font(.system(size: 11.5))
                                            .foregroundStyle(e.end < now ? Theme.ter : Theme.sec)
                                    }
                                    Spacer(minLength: 0)
                                    chevron
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                card("Kontakt", rows: true) { contact }

                if !stats.colleagues.isEmpty {
                    card("Další lidé z \(company ?? "firmy")", rows: true) {
                        rows(stats.colleagues, id: \.email) { c in
                            HStack(alignment: .firstTextBaseline) {
                                Text(c.name.isEmpty ? c.email : c.name).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(plural(c.messages, "zpráva", "zprávy", "zpráv")).font(.system(size: 11.5)).foregroundStyle(Theme.ter)
                            }
                        }
                    }
                }

                if !person.topics.isEmpty {
                    card("Témata") { FlowRow(items: person.topics) }
                }
            }
            .padding(.horizontal, 14).padding(.top, 18).padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
        .background(Color(hex: 0xF3F3F6))
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Text(initials).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(avatar, in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(person.name).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    if let line = [note?.role, company].compactMap({ $0?.isEmpty == false ? $0 : nil }).joined(separator: ", ").nilIfEmpty {
                        Text(line).font(.system(size: 12)).foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            FlowLayout(spacing: 5) {
                if let f = formality { chip(f, fg: Theme.text, bg: Color.black.opacity(0.06)) }
                if let m = moodChip { chip(m.text, fg: m.color.mix(with: .black, by: 0.25), bg: m.color.opacity(0.14)) }
            }
            .padding(.top, 12)
            HStack(spacing: 6) {
                Button { model.newMessage(to: "\(person.name) <\(person.email)>") } label: {
                    Label("Napsat", systemImage: "square.and.pencil").frame(maxWidth: .infinity)
                }
                Button {
                    model.view = .calendar
                    model.calendar.addText = "s \(person.name.split(separator: " ").first ?? "")"
                } label: {
                    Label("Naplánovat", systemImage: "calendar").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(PillButtonStyle(prominent: false, small: true))
            .padding(.top, 12)
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder private var contact: some View {
        let lines: [(String, String, String?)] = [
            ("e-mail", person.email, nil),
            stats.phone.map { ("telefon", $0, nil) },
            stats.domain.map { ("firma", company ?? People.companyGuess($0), $0) },
        ].compactMap { $0 }
        rows(lines, id: \.0) { line in
            VStack(alignment: .leading, spacing: 1) {
                Text(line.0).font(.system(size: 11.5)).foregroundStyle(Theme.sec)
                Text(line.1).textSelection(.enabled).lineLimit(2)
                if let extra = line.2 { Text(extra).font(.system(size: 11.5)).foregroundStyle(Theme.ter).textSelection(.enabled) }
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if let note {
            Text(note.summary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            ForEach(note.factList, id: \.self) { fact in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Circle().fill(Theme.ter).frame(width: 4, height: 4).offset(y: -2)
                    Text(fact).font(.system(size: 12.5)).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 6)
            }
            let newer = person.received - note.messageCount
            divider
            HStack(alignment: .firstTextBaseline) {
                Text(note.model == "ukázka" ? "Ukázkové shrnutí" : "Napsal Claude, \(shortTime(note.createdAt))" + (newer > 0 ? ", od té doby \(plural(newer, "nová zpráva", "nové zprávy", "nových zpráv"))" : ""))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.ter).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if newer > 0, Keychain.apiKey != nil, model.summarizing == nil {
                    Button("Aktualizovat") { model.summarize(person) }.buttonStyle(.plain).foregroundStyle(Theme.accent).font(.system(size: 12))
                }
            }
        } else if model.summarizing == person.email {
            HStack(spacing: 7) { ProgressView().controlSize(.small); Text("Claude píše shrnutí…").foregroundStyle(Theme.sec) }
        } else if Keychain.apiKey != nil {
            Button("Shrnout") { model.summarize(person) }.buttonStyle(PillButtonStyle(small: true))
        } else {
            Text("Shrnutí z pošty napíše Claude, až zadáš klíč API.").foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var writing: some View {
        let peak = max(stats.monthly.max() ?? 0, 1)
        let year = stats.monthly.reduce(0, +)
        let now = Calendar.current.component(.month, from: Date())
        let busiest = stats.monthly.indices.max { stats.monthly[$0] < stats.monthly[$1] }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                tile("\(year)", plural(year, "zpráva", "zprávy", "zpráv").split(separator: " ").last.map { "\($0) za rok" } ?? "", help: nil)
                tileDivider
                tile(stats.theirReply.map(short) ?? "–", "\(pron.nom) odpoví", help: stats.theirReply.map { "Odpovídá ti obvykle \(duration($0)) (medián)" })
                tileDivider
                tile(stats.yourReply.map(short) ?? "–", "ty odpovíš", help: stats.yourReply.map { "Odpovídáš obvykle \(duration($0)) (medián)" })
            }
            divider
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<12, id: \.self) { i in
                    let n = stats.monthly[i]
                    RoundedRectangle(cornerRadius: 2)
                        .fill(n == 0 ? Color.black.opacity(0.08) : Theme.accent.opacity(i == 11 ? 1 : 0.4))
                        .frame(maxWidth: .infinity)
                        .frame(height: n == 0 ? 2 : max(4, CGFloat(n) / CGFloat(peak) * 38))
                        .help("\(Self.monthsNominative[(now + i) % 12]): \(plural(n, "zpráva", "zprávy", "zpráv"))")
                }
            }
            .frame(height: 40, alignment: .bottom)
            HStack {
                Text(Self.monthsShort[now % 12]); Spacer(); Text("teď")
            }
            .font(.system(size: 10.5)).foregroundStyle(Theme.ter).padding(.top, 3)
            Text(year == 0 ? "Za poslední rok jste si nepsali." :
                 "Průměrně \(max(1, Int((Double(year) / 12).rounded()))) měsíčně" +
                 (busiest.map { stats.monthly[$0] > 0 ? ", nejvíc \(Self.monthsLocative[(now + $0) % 12])." : "." } ?? "."))
                .font(.system(size: 12)).foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            let facts = writingFacts
            if !facts.isEmpty {
                divider
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(facts, id: \.0) { fact($0.0, $0.1) }
                }
            }
        }
    }

    private var writingFacts: [(String, String)] {
        var out: [(String, String)] = []
        if stats.startedByThem + stats.startedByYou > 0 {
            let total = stats.startedByThem + stats.startedByYou
            out.append(("Začíná", stats.startedByThem == stats.startedByYou ? "stejně často ty i \(pron.nom)"
                        : stats.startedByThem > stats.startedByYou ? "častěji \(pron.nom) (\(stats.startedByThem) z \(total))"
                        : "častěji ty (\(stats.startedByYou) z \(total))"))
        }
        if let day = stats.usualWeekday, let hour = stats.usualHour {
            out.append(("Píše nejvíc", "\(Self.weekdays[day - 1]) \(Self.daypart(hour))"))
        }
        if stats.lastFromThem != nil || stats.lastFromYou != nil {
            out.append(("Naposledy", [stats.lastFromThem.map { "\(pron.nom) \(ago($0))" }, stats.lastFromYou.map { "ty \(ago($0))" }]
                .compactMap { $0 }.joined(separator: ", ")))
        }
        return out
    }

    private var mood: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !stats.tones.isEmpty {
                HStack(spacing: 5) {
                    ForEach(Array(stats.tones.enumerated()), id: \.offset) { i, tone in
                        Circle().fill(Self.color(tone)).frame(width: i == stats.tones.count - 1 ? 11 : 8, height: i == stats.tones.count - 1 ? 11 : 8)
                            .help(tone.title)
                    }
                    if let last = stats.tones.last { Text(last.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Self.color(last)).padding(.leading, 4) }
                }
                Text("Posledních \(stats.tones.count) konverzací, nejnovější vpravo").font(.system(size: 11)).foregroundStyle(Theme.ter).padding(.top, 5)
            }
            if let text = note?.sentimentNote, !text.isEmpty {
                if !stats.tones.isEmpty { divider }
                Text(text).font(.system(size: 12.5)).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Building blocks

    /// One group: a small title above a white rounded box, like a grouped form in System Settings.
    /// `rows` boxes hold a list whose rows bring their own padding and dividers.
    private func card<Content: View>(_ title: String, rows: Bool = false, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.sec).padding(.leading, 2)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 12).padding(.vertical, rows ? 0 : 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.07), lineWidth: 0.5))
        }
        .padding(.top, 20)
    }

    /// Rows separated by hairlines, each padded to the height of a list row.
    private func rows<Item, ID: Hashable, Row: View>(_ items: [Item], id: KeyPath<Item, ID>, @ViewBuilder _ row: @escaping (Item) -> Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                if i > 0 { Theme.sep.frame(height: 0.5) }
                row(item).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func rows<Item: Identifiable, Row: View>(_ items: [Item], @ViewBuilder _ row: @escaping (Item) -> Row) -> some View {
        rows(items, id: \.id, row)
    }

    private var divider: some View { Theme.sep.frame(height: 0.5).padding(.vertical, 10) }
    private var tileDivider: some View { Theme.sep.frame(width: 0.5, height: 32).padding(.horizontal, 8) }
    private var chevron: some View { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ter) }

    private func tile(_ value: String, _ label: String, help: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            Text(label).font(.system(size: 10.5)).foregroundStyle(Theme.sec).lineLimit(1).minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help ?? "")
    }

    // MARK: Pieces of text

    private var company: String? { note?.company.nilIfEmpty ?? stats.domain.map(People.companyGuess) }

    private var formality: String? {
        switch note?.formality {
        case "ty": return "Tykáte si"
        case "vy": return "Vykáte si"
        default: break
        }
        let r = stats.formality
        switch (r.them, r.you) {
        case (.ty, .ty): return "Tykáte si"
        case (.vy, .vy): return "Vykáte si"
        case (.ty, .vy): return "Tyká ti, ty vykáš"
        case (.vy, .ty): return "Vyká ti, ty tykáš"
        case (.ty, nil): return "Tyká ti"
        case (.vy, nil): return "Vyká ti"
        case (nil, .ty): return "Tykáš \(pron.dat)"
        case (nil, .vy): return "Vykáš \(pron.dat)"
        default: return note?.formality == "mixed" ? "Jeden tyká, druhý vyká" : nil
        }
    }

    private var moodChip: (text: String, color: Color)? {
        switch note?.sentiment {
        case "good": return ("Vztah v pohodě", Color(hex: 0x2E9D6A))
        case "neutral": return ("Věcný vztah", Color(hex: 0x6E6E73))
        case "strained": return ("Napjatější", Color(hex: 0xD9730D))
        case "bad": return ("Konflikt", Color(hex: 0xD92D20))
        default: return stats.tones.last.map { ("Naposledy: \($0.title.lowercased())", Self.color($0)) }
        }
    }

    static func color(_ tone: Tone) -> Color {
        switch tone {
        case .friendly: Color(hex: 0x2E9D6A)
        case .neutral: Color(hex: 0xA1A1A6)
        case .urgent: Color(hex: 0xD9730D)
        case .tense: Color(hex: 0xC2410C)
        case .negative: Color(hex: 0xD92D20)
        }
    }

    private func duration(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes < 90 { return "do \(max(10, (minutes + 9) / 10 * 10)) min" }
        let hours = (minutes + 59) / 60
        if hours < 36 { return "do \(hours) h" }
        return "do \((hours + 23) / 24) dnů"
    }

    /// The same span without "do", for a tile: "40 min", "4 h", "2 dny".
    private func short(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes < 90 { return "\(max(10, (minutes + 9) / 10 * 10)) min" }
        let hours = (minutes + 59) / 60
        if hours < 36 { return "\(hours) h" }
        return plural((hours + 23) / 24, "den", "dny", "dní")
    }

    private func ago(_ ts: Int64) -> String {
        let cal = Calendar.current
        let d = Date(timeIntervalSince1970: TimeInterval(ts))
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day ?? 0
        switch days {
        case 0: return "dnes"
        case 1: return "včera"
        case 2..<7: return "před \(days) dny"
        default: return d.formatted(Date.FormatStyle(locale: Theme.cs).day().month(.defaultDigits))
        }
    }

    private func when(_ e: CalendarEvent) -> String {
        Date(timeIntervalSince1970: TimeInterval(e.start)).formatted(Date.FormatStyle(locale: Theme.cs).weekday(.abbreviated).day().month(.defaultDigits).hour().minute())
    }

    static let weekdays = ["v pondělí", "v úterý", "ve středu", "ve čtvrtek", "v pátek", "v sobotu", "v neděli"]
    static func daypart(_ hour: Int) -> String {
        switch hour {
        case 5..<9: "ráno"
        case 9..<12: "dopoledne"
        case 12..<17: "odpoledne"
        case 17..<22: "večer"
        default: "v noci"
        }
    }
    static let monthsShort = ["led", "úno", "bře", "dub", "kvě", "čvn", "čvc", "srp", "zář", "říj", "lis", "pro"]
    static let monthsNominative = ["leden", "únor", "březen", "duben", "květen", "červen", "červenec", "srpen", "září", "říjen", "listopad", "prosinec"]
    static let monthsLocative = ["v lednu", "v únoru", "v březnu", "v dubnu", "v květnu", "v červnu", "v červenci", "v srpnu", "v září", "v říjnu", "v listopadu", "v prosinci"]

    /// Czech needs the pronoun's case; a first name ending in -a is taken as a woman's.
    private var pron: (nom: String, acc: String, dat: String, loc: String) {
        (person.name.split(separator: " ").first?.hasSuffix("a") ?? false) ? ("ona", "ni", "jí", "ní") : ("on", "něj", "mu", "něm")
    }
    private var initials: String { Self.initials(person.name) }
    private var avatar: Color { Self.avatarColor(person.email) }

    static func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
    /// The same person gets the same colour everywhere: picked from the address.
    static func avatarColor(_ email: String) -> Color {
        let palette: [UInt32] = [0x2F6FED, 0x9A5BD0, 0x2E9D6A, 0xD9730D, 0xC2410C, 0x0E7490]
        return Color(hex: palette[Int(email.lowercased().unicodeScalars.reduce(UInt32(0)) { $0 &+ $1.value } % UInt32(palette.count))])
    }

    private func chip(_ text: String, fg: Color, bg: Color) -> some View {
        Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(fg).padding(.horizontal, 8).padding(.vertical, 3).background(bg, in: Capsule())
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(Theme.sec).frame(width: 82, alignment: .leading)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12.5))
    }

}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Small capsules that wrap onto the next line.
struct FlowRow: View {
    let items: [String]
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(items, id: \.self) { item in
                Text(item).font(.system(size: 12)).foregroundStyle(Theme.sec)
                    .padding(.horizontal, 9).padding(.vertical, 3).background(Color.black.opacity(0.06), in: Capsule())
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 260
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing; line = max(line, size.height)
        }
        return CGSize(width: width, height: y + line)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing; line = max(line, size.height)
        }
    }
}
