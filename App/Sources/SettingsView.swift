import AppKit
import Charts
import NodAI
import NodCore
import NodSync
import ServiceManagement
import SwiftUI

/// The standard macOS settings window: tabs with icons in the toolbar, a grouped form in each.
/// Every switch here does something; nothing is shown for features that are not built yet.
struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings().frame(height: 560)
                .tabItem { Label("Obecné", systemImage: "gearshape") }.tag("general")
            AccountSettings().frame(height: 480)
                .tabItem { Label("Účty", systemImage: "at") }.tag("accounts")
            SignatureSettings().frame(height: 470)
                .tabItem { Label("Podpisy", systemImage: "signature") }.tag("signatures")
            ClaudeSettings().frame(height: 560)
                .tabItem { Label("Claude", systemImage: "sparkles") }.tag("claude")
            UsageSettings().frame(height: 620)
                .tabItem { Label("Spotřeba", systemImage: "chart.bar") }.tag("usage")
            ShortcutSettings().frame(height: 560)
                .tabItem { Label("Zkratky", systemImage: "keyboard") }.tag("shortcuts")
            RuleSettings().frame(height: 470)
                .tabItem { Label("Pravidla", systemImage: "line.3.horizontal.decrease.circle") }.tag("rules")
            AdvancedSettings().frame(height: 320)
                .tabItem { Label("Pokročilé", systemImage: "slider.horizontal.3") }.tag("advanced")
        }
        .frame(width: 600)
    }
}

// MARK: Obecné

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(Updater.self) private var updater
    @AppStorage("menuMail") private var menuMail = true
    @AppStorage("menuCalendar") private var menuCalendar = true
    @AppStorage("skipTrashConfirm") private var skipTrashConfirm = false
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        @Bindable var model = model
        @Bindable var updater = updater
        Form {
            Section {
                Toggle("Otevřít po přihlášení", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = "macOS to nepovolil: \(error.localizedDescription)"
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            } footer: {
                if let loginError { Text(loginError).foregroundStyle(.red) }
            }

            Section("V horní liště") {
                Toggle(isOn: $menuMail) {
                    Text("Pošta")
                    Text("Kolik věcí čeká na tebe a krátký přehled")
                }
                Toggle(isOn: $menuCalendar) {
                    Text("Kalendář")
                    Text("Čas příští schůzky a program na dnešek")
                }
            }

            Section("Pošta") {
                Toggle("Před smazáním se zeptat", isOn: Binding(get: { !skipTrashConfirm }, set: { skipTrashConfirm = !$0 }))
                Toggle("Ukazovat panel s kontaktem", isOn: $model.showContact)
            }

            Section {
                if updater.isAvailable {
                    Toggle("Instalovat aktualizace automaticky", isOn: $updater.automatic)
                }
                LabeledContent("Verze") {
                    HStack {
                        Text(updater.version).textSelection(.enabled)
                        if updater.isAvailable {
                            Button("Zkontrolovat teď") { updater.check() }.disabled(!updater.canCheck)
                        }
                    }
                }
            } header: {
                Text("Aktualizace")
            } footer: {
                Text(updater.isAvailable
                     ? "Jednou denně se Kayvni podívá na GitHub, jestli nevyšla nová verze. Stáhne ji na pozadí a nainstaluje při ukončení."
                     : "Tahle verze je sestavená ze zdrojového kódu, a proto se sama neaktualizuje.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Účty

private struct AccountSettings: View {
    @Environment(AppModel.self) private var model
    @State private var calendars: [Int64: [GoogleCalendarAPI.CalendarInfo]] = [:]
    @State private var disconnect: Account?
    @State private var confirmDemo = false

    var body: some View {
        let google = model.google
        Form {
            ForEach(google.googleAccounts) { account in
                let id = account.id ?? 0
                Section {
                    LabeledContent("Stav") {
                        if let p = google.progress[id], p.total > 0 {
                            Text("Stahuju poštu: \(p.done) z \(p.total)").foregroundStyle(.secondary)
                        } else if let error = google.errors[id] {
                            Text(error).foregroundStyle(.red).lineLimit(2)
                        } else if let last = google.lastSync[id] {
                            Text("Synchronizováno \(last.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Theme.cs)))").foregroundStyle(.secondary)
                        } else {
                            Text("Čeká na první synchronizaci").foregroundStyle(.secondary)
                        }
                    }
                    if let list = calendars[id] {
                        ForEach(list) { cal in
                            Toggle(isOn: Binding(get: { google.chosenCalendars(id)?.contains(cal.id) ?? false },
                                                 set: { on in
                                                     var set = Set(google.chosenCalendars(id) ?? [])
                                                     if on { set.insert(cal.id) } else { set.remove(cal.id) }
                                                     google.setChosenCalendars(Array(set), for: id)
                                                     Task { try? await google.syncCalendars(account); model.reload() }
                                                 })) {
                                HStack(spacing: 8) {
                                    Circle().fill(Color(css: cal.backgroundColor ?? "#2F6FED")).frame(width: 9, height: 9)
                                    Text(cal.name)
                                    if cal.primary == true { Text("hlavní").foregroundStyle(.tertiary) }
                                }
                            }
                        }
                    }
                    AccountPhotoPicker(account: account)
                    HStack {
                        Button("Synchronizovat teď") { Task { await google.sync(account) } }
                        Spacer()
                        Button("Odpojit…", role: .destructive) { disconnect = account }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Circle().fill(Color(css: account.color)).frame(width: 9, height: 9)
                        Text(account.email)
                    }
                }
                .task { calendars[id] = await google.calendars(for: account) }
            }

            Section {
                HStack {
                    Text(google.googleAccounts.isEmpty ? "Gmail s Google Kalendářem" : "Další účet Google")
                    Spacer()
                    Button("Přidat účet Google…") { model.addGoogleAccount() }
                }
            } footer: {
                Text("Pošta se kontroluje každou minutu, kalendář každých pět. Microsoft 365 a IMAP zatím nejsou.")
            }

            if model.hasDemo {
                Section {
                    ForEach(model.accounts.filter { $0.kind == "demo" }) { account in
                        HStack(spacing: 10) {
                            Circle().fill(Color(css: account.color)).frame(width: 9, height: 9)
                            Text(account.name)
                            Spacer()
                            Text(account.email).foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Smazat ukázková data…", role: .destructive) { confirmDemo = true }
                    }
                } header: {
                    Text("Ukázkové účty")
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Odpojit \(disconnect?.email ?? "")?", isPresented: Binding(get: { disconnect != nil }, set: { if !$0 { disconnect = nil } }),
                            titleVisibility: .visible) {
            Button("Odpojit", role: .destructive) {
                if let account = disconnect { try? google.disconnect(account); model.reload(selectFirst: true) }
                disconnect = nil
            }
            Button("Zrušit", role: .cancel) { disconnect = nil }
        } message: {
            Text("Pošta a události tohoto účtu zmizí z tohoto Macu. V Gmailu a Google Kalendáři se nic nesmaže.")
        }
        .confirmationDialog("Smazat ukázková data?", isPresented: $confirmDemo, titleVisibility: .visible) {
            Button("Smazat", role: .destructive) { model.finishOnboarding(removeDemo: true) }
            Button("Zrušit", role: .cancel) {}
        } message: {
            Text("Ukázková pošta, kalendář a ukázkové poznámky o lidech zmizí. Obnovit je jde v záložce Pokročilé, dokud nemáš připojený účet.")
        }
    }

    static func kind(_ kind: String) -> String {
        switch kind {
        case "gmail": "Gmail"
        case "graph": "Microsoft 365"
        case "imap": "IMAP"
        case "demo": "Ukázkový účet"
        default: kind
        }
    }
}

// MARK: Podpisy

private struct SignatureSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            if model.accounts.isEmpty {
                Section { Text("Podpis nastavíš, až připojíš účet.").foregroundStyle(.secondary) }
            }
            ForEach(Array(model.accounts.enumerated()), id: \.element.id) { i, account in
                Section {
                    SignatureEditor(accountId: account.id ?? 0)
                } header: {
                    HStack(spacing: 6) {
                        Circle().fill(Color(css: account.color)).frame(width: 8, height: 8)
                        Text(account.name)
                        Text(account.email).foregroundStyle(.secondary).fontWeight(.regular)
                    }
                } footer: {
                    if i == model.accounts.count - 1 {
                        Text("Podpis se vloží pod každou novou zprávu a odpověď z daného účtu.")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SignatureEditor: View {
    @Environment(AppModel.self) private var model
    let accountId: Int64
    @State private var text = ""
    @State private var loaded = false

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 64)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Bez podpisu").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                }
            }
            .onAppear {
                text = (try? model.store.signature(accountId: accountId)) ?? ""
                loaded = true
            }
            .onChange(of: text) { _, new in
                if loaded { try? model.store.setSignature(new, accountId: accountId) }
            }
    }
}

// MARK: Claude

private struct ClaudeSettings: View {
    @Environment(AppModel.self) private var model
    @State private var key = Keychain.apiKey ?? ""
    @State private var rules = ""
    @State private var check = Check.idle
    @State private var spent = 0.0

    enum Check: Equatable { case idle, running, ok, failed(String) }

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                SecureField("Klíč API", text: $key, prompt: Text("sk-ant-…"))
                    .onChange(of: key) { _, new in
                        Keychain.apiKey = new
                        check = .idle
                    }
                LabeledContent("Stav") {
                    HStack(spacing: 8) {
                        status
                        if !key.isEmpty {
                            Button("Ověřit") { Task { await verify() } }.disabled(check == .running)
                        }
                    }
                }
            } header: {
                Text("Připojení")
            } footer: {
                HStack(spacing: 4) {
                    Text("Klíč se ukládá jen do Klíčenky v tomhle Macu.")
                    Link("Kde klíč vzít", destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                }
            }

            Section {
                modelPicker("Třídění pošty", $model.triageModel)
                modelPicker("Návrhy odpovědí", $model.draftModel)
                modelPicker("Lidé a kalendář", $model.assistModel)
                LabeledContent("Odhad ceny", value: cost)
                LabeledContent("Utraceno tento měsíc", value: Usage.usd(spent))
            } header: {
                Text("Modely")
            } footer: {
                Text("Třídění čte každou novou konverzaci, proto stačí levný Haiku. Odpověď nebo připomínku píše druhý model, jen když ji krok potřebuje. Claudovi jdou jen konverzace s novou zprávou z posledních 14 dní. Odhad počítá se 100 novými konverzacemi denně, z nich asi třetina potřebuje odpověď.")
            }

            Section {
                TextEditor(text: $rules)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 96)
                    .onChange(of: rules) { _, new in model.rules = new }
            } header: {
                Text("Vlastní pokyny")
            } footer: {
                Text("Napiš vlastními slovy, jak má Claude třídit a psát. Třeba: „Faktury od dodavatelů jsou vždycky důležité. Klientům vykám.“")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            rules = model.rules
            spent = (try? model.store.usage(from: Usage.monthStart(), to: Usage.far).cost) ?? 0
        }
    }

    @ViewBuilder private var status: some View {
        switch check {
        case _ where key.isEmpty:
            Text("Bez klíče se třídí jen ukázková pošta").foregroundStyle(.secondary)
        case .idle:
            Text("Uložený").foregroundStyle(.secondary)
        case .running:
            ProgressView().controlSize(.small)
            Text("Ověřuji…").foregroundStyle(.secondary)
        case .ok:
            Label("Klíč funguje", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    private func modelPicker(_ title: String, _ selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("Claude Haiku 5.5, nejlevnější").tag("claude-haiku-5-5")
            Text("Claude Sonnet 5.5").tag("claude-sonnet-5-5")
            Text("Claude Opus 5.5, nejschopnější").tag("claude-opus-5-5")
        }
    }

    /// A month of 100 new conversations a day, measured per model with the sorting prompt;
    /// a separate draft call costs about as much again for the third of them that need one.
    private var cost: String {
        let month: [String: Double] = ["claude-opus-5-5": 54, "claude-sonnet-5-5": 27, "claude-haiku-5-5": 1.4]
        var usd = month[model.triageModel] ?? 54
        if model.draftModel != model.triageModel { usd += (month[model.draftModel] ?? 54) / 3 }
        return "asi \(usd < 10 ? usd.formatted(.number.precision(.fractionLength(1)).locale(Theme.cs)) : String(Int(usd.rounded()))) USD měsíčně"
    }

    /// Lists models with the key: costs no tokens and says whether the key is accepted.
    private func verify() async {
        check = .running
        check = await ClaudeKey.verify(key).map { .failed($0) } ?? .ok
    }
}

// MARK: Spotřeba

/// Shared formatting and periods for the usage numbers.
enum Usage {
    static let far: Int64 = 1 << 40

    static func monthStart(_ date: Date = Date(), offset: Int = 0) -> Int64 {
        let cal = Calendar.current
        let start = cal.date(from: cal.dateComponents([.year, .month], from: date))!
        return Int64(cal.date(byAdding: .month, value: offset, to: start)!.timeIntervalSince1970)
    }

    static func usd(_ value: Double) -> String {
        if value == 0 { return "0 USD" }
        if value < 0.01 { return "pod 0,01 USD" }
        return value.formatted(.number.precision(.fractionLength(2)).locale(Theme.cs)) + " USD"
    }

    static func tokens(_ n: Int) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(Theme.cs)
        if n >= 1_000_000 { return (Double(n) / 1_000_000).formatted(style) + " mil." }
        if n >= 10_000 { return (Double(n) / 1_000).formatted(style) + " tis." }
        return n.formatted(.number.locale(Theme.cs))
    }

    static func purpose(_ key: String) -> String {
        switch key {
        case "triage": "Třídění pošty"
        case "draft": "Psaní odpovědí"
        case "person": "Shrnutí lidí"
        case "event": "Čtení událostí z věty"
        case "today": "Přehled dne"
        default: key
        }
    }

    static func model(_ id: String) -> String {
        switch id {
        case let m where m.hasPrefix("claude-opus-5-5"): "Claude Opus 5.5"
        case let m where m.hasPrefix("claude-sonnet-5-5"): "Claude Sonnet 5.5"
        case let m where m.hasPrefix("claude-haiku-5-5"): "Claude Haiku 5.5"
        case let m where m.hasPrefix("claude-fable-5-2"): "Claude Fable 5.2"
        default: id
        }
    }
}

private struct UsageSettings: View {
    @Environment(AppModel.self) private var model
    @State private var today = UsageTotals()
    @State private var month = UsageTotals()
    @State private var lastMonth = UsageTotals()
    @State private var days: [(date: Date, cost: Double)] = []
    @State private var purposes: [(purpose: String, totals: UsageTotals)] = []
    @State private var models: [(model: String, totals: UsageTotals)] = []
    @State private var ever = 0

    var body: some View {
        Form {
            Section {
                HStack(spacing: 0) {
                    tile("Dnes", today)
                    Divider().frame(height: 44)
                    tile("Tento měsíc", month)
                    Divider().frame(height: 44)
                    tile(lastMonthTitle, lastMonth)
                }
                .padding(.vertical, 4)
            } footer: {
                let unpriced = month.unpriced + lastMonth.unpriced
                if unpriced > 0 {
                    Text("\(plural(unpriced, "volání", "volání", "volání")) modelem, který v ceníku chybí; jeho cena v součtu není.")
                }
            }

            if ever == 0 {
                Section {
                    Text("Zatím žádné volání Claude API. Ukázková pošta se třídí bez Clauda a nic nestojí; spotřeba se začne počítat, jakmile zadáš klíč.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Tento měsíc po dnech") {
                    if days.isEmpty {
                        Text("Tento měsíc zatím nic.").foregroundStyle(.secondary)
                    } else {
                        Chart(days, id: \.date) { day in
                            BarMark(x: .value("Den", day.date, unit: .day), y: .value("USD", day.cost))
                                .foregroundStyle(Theme.accent)
                                .cornerRadius(2)
                        }
                        .chartXScale(domain: monthRange)
                        .chartXAxis {
                            AxisMarks(values: .stride(by: .day, count: 7)) { value in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let date = value.as(Date.self) { Text(date.formatted(Date.FormatStyle(locale: Theme.cs).day().month(.defaultDigits))) }
                                }
                            }
                        }
                        .chartYAxis {
                            AxisMarks(position: .leading) { value in
                                AxisGridLine()
                                AxisValueLabel { if let v = value.as(Double.self) { Text(v.formatted(.number.precision(.fractionLength(0...3)).locale(Theme.cs))) } }
                            }
                        }
                        .environment(\.locale, Theme.cs)
                        .frame(height: 130)
                        .padding(.vertical, 6)
                    }
                }

                Section("Za co tento měsíc") {
                    if purposes.isEmpty { Text("Tento měsíc zatím nic.").foregroundStyle(.secondary) }
                    ForEach(purposes, id: \.purpose) { item in
                        row(Usage.purpose(item.purpose), item.totals)
                    }
                }

                Section {
                    LabeledContent("Vstup", value: Usage.tokens(month.inputTokens))
                    LabeledContent("Zápis do cache", value: Usage.tokens(month.cacheWriteTokens))
                    LabeledContent("Čtení z cache", value: Usage.tokens(month.cacheReadTokens))
                    LabeledContent("Výstup", value: Usage.tokens(month.outputTokens))
                    ForEach(models, id: \.model) { item in
                        row(Usage.model(item.model), item.totals)
                    }
                } header: {
                    Text("Tokeny a modely tento měsíc")
                } footer: {
                    Text("Ceny podle ceníku Claude API z 29. 11. 2026, v USD bez DPH. U Claude Opus 5.5 a Sonnet 5.5 stojí čtení z cache 5 % ceny vstupu, proto appka posílá stálou část zadání do cache. Závazná částka je ve vyúčtování v Claude Console.")
                }
            }
        }
        .formStyle(.grouped)
        .task {
            while !Task.isCancelled {
                load()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var lastMonthTitle: String {
        let date = Date(timeIntervalSince1970: TimeInterval(Usage.monthStart(offset: -1)))
        return date.formatted(Date.FormatStyle(locale: Theme.cs).month(.wide)).capitalized(with: Theme.cs)
    }

    private var monthRange: ClosedRange<Date> {
        let start = Date(timeIntervalSince1970: TimeInterval(Usage.monthStart()))
        let end = Date(timeIntervalSince1970: TimeInterval(Usage.monthStart(offset: 1)))
        return start...end
    }

    private func tile(_ title: String, _ t: UsageTotals) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(Usage.usd(t.cost)).font(.system(size: 20, weight: .semibold)).monospacedDigit()
            Text(t.requests == 0 ? "bez volání" : "\(Usage.tokens(t.totalTokens)) tokenů, \(plural(t.requests, "volání", "volání", "volání"))")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func row(_ title: String, _ t: UsageTotals) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text("\(plural(t.requests, "volání", "volání", "volání")), \(Usage.tokens(t.totalTokens)) tokenů")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Usage.usd(t.cost)).monospacedDigit()
        }
    }

    private func load() {
        let store = model.store
        let dayStart = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        let thisMonth = Usage.monthStart(), previous = Usage.monthStart(offset: -1)
        today = (try? store.usage(from: dayStart, to: Usage.far)) ?? UsageTotals()
        month = (try? store.usage(from: thisMonth, to: Usage.far)) ?? UsageTotals()
        lastMonth = (try? store.usage(from: previous, to: thisMonth)) ?? UsageTotals()
        ever = (try? store.usage(from: 0, to: Usage.far).requests) ?? 0
        purposes = (try? store.usageByPurpose(from: thisMonth, to: Usage.far)) ?? []
        models = (try? store.usageByModel(from: thisMonth, to: Usage.far)) ?? []
        let parse = DateFormatter()
        parse.dateFormat = "yyyy-MM-dd"
        parse.timeZone = .current
        days = ((try? store.usageByDay(from: thisMonth, to: Usage.far)) ?? []).compactMap { item in
            parse.date(from: item.day).map { (date: $0, cost: item.totals.cost) }
        }
    }
}

// MARK: Pravidla

private struct RuleSettings: View {
    @Environment(AppModel.self) private var model
    @State private var senders: [(address: String, category: MailCategory)] = []
    @State private var noReply: [String] = []
    @State private var corrections: [Feedback] = []
    @State private var count = 0
    @State private var confirmForget = false

    var body: some View {
        Form {
            Section {
                if senders.isEmpty {
                    Text("Zatím žádná. Přibudou, když u konverzace zvolíš, že všechna pošta od odesílatele patří do Newsletterů nebo Spamu.")
                        .foregroundStyle(.secondary)
                }
                ForEach(senders, id: \.address) { rule in
                    HStack {
                        Text(rule.address)
                        Spacer()
                        Text(rule.category.title).foregroundStyle(.secondary)
                        Button {
                            try? model.store.setSenderRule(rule.address, nil)
                            load()
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Zrušit pravidlo")
                    }
                }
            } header: {
                Text("Pošta od odesílatele")
            } footer: {
                Text("Pošta z těchto adres se zařadí rovnou, bez Clauda. Výjimkou jsou Důležité: ty Claude dál čte, aby navrhl další krok.")
            }

            Section {
                if noReply.isEmpty {
                    Text("Zatím žádní. Přibudou tlačítkem Nenavrhovat odpovědi u návrhu odpovědi, třeba u notifikací.")
                        .foregroundStyle(.secondary)
                }
                ForEach(noReply, id: \.self) { sender in
                    HStack {
                        Text(sender)
                        Spacer()
                        Button {
                            try? model.store.setNoReply(sender, false)
                            load()
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Zrušit pravidlo")
                    }
                }
            } header: {
                Text("Bez návrhu odpovědi")
            } footer: {
                Text("Na poštu z těchto adres a domén Claude odpověď nenavrhne. Dál ji čte a řekne, co po tobě chce.")
            }

            Section {
                if corrections.isEmpty {
                    Text("Zatím žádné. Opravu pošleš tlačítkem s palcem dolů u konverzace.").foregroundStyle(.secondary)
                }
                ForEach(corrections.prefix(6), id: \.self) { f in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(f.sender): \(f.subject)").lineLimit(1)
                        Text(change(f)).font(.callout).foregroundStyle(.secondary)
                    }
                }
                if count > 0 {
                    HStack {
                        Text(count > 6 ? "A dalších \(count - 6)." : "").foregroundStyle(.secondary)
                        Spacer()
                        Button("Zapomenout opravy…") { confirmForget = true }
                    }
                }
            } header: {
                Text("Opravy třídění")
            } footer: {
                Text("Posledních 40 oprav jde Claudovi do zadání, aby třídil jako ty.")
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .confirmationDialog("Zapomenout všechny opravy třídění?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Zapomenout", role: .destructive) {
                try? model.store.clearCorrections()
                load()
            }
            Button("Zrušit", role: .cancel) {}
        } message: {
            Text("Claude bude dál třídit podle svého a podle vlastních pokynů. Pravidla podle odesílatele zůstanou.")
        }
    }

    private func load() {
        senders = (try? model.store.senderRules()) ?? []
        noReply = (try? model.store.noReplySenders()) ?? []
        corrections = (try? model.store.corrections()) ?? []
        count = (try? model.store.correctionCount()) ?? 0
    }

    /// "Claude: Na vědomí, ty: Čeká na tebe"
    private func change(_ f: Feedback) -> String {
        func name(state: String?, category: String?) -> String? {
            if let s = state.flatMap(ThreadState.init(rawValue:)) { return s.title }
            if let c = category.flatMap(MailCategory.init(rawValue:)) { return c.title }
            return nil
        }
        let ai = name(state: f.userState != nil ? f.aiState : nil, category: f.userCategory != nil ? f.aiCategory : nil)
        let you = name(state: f.userState, category: f.userCategory)
        var parts = [ai.map { "Claude: \($0)" }, you.map { "ty: \($0)" }].compactMap { $0 }
        if !f.note.isEmpty { parts.append("„\(f.note)“") }
        return parts.joined(separator: ", ")
    }
}

// MARK: Pokročilé

private struct AdvancedSettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false

    private var database: URL { model.rulesURL.deletingLastPathComponent().appending(path: "mail.sqlite") }

    var body: some View {
        Form {
            Section {
                LabeledContent("Umístění") {
                    Text(database.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                LabeledContent("Velikost", value: size)
                HStack {
                    Spacer()
                    Button("Ukázat ve Finderu") { NSWorkspace.shared.activateFileViewerSelecting([database]) }
                }
            } header: {
                Text("Data")
            } footer: {
                Text("Pošta, kalendář i výsledky třídění jsou v jednom souboru v tomhle Macu.")
            }

            if model.isDemo || model.accounts.isEmpty {
                Section {
                    HStack {
                        Text("Ukázková pošta a kalendář")
                        Spacer()
                        Button("Obnovit…") { confirmReset = true }
                    }
                } header: {
                    Text("Ukázka")
                } footer: {
                    Text("Nahraje ukázková data znovu, podle dnešního data. Tvoje změny v nich zmizí.")
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Obnovit ukázková data?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Obnovit", role: .destructive) { model.loadDemo() }
            Button("Zrušit", role: .cancel) {}
        } message: {
            Text("Tvoje změny v ukázkové poště a kalendáři zmizí.")
        }
    }

    private var size: String {
        let bytes = ["", "-wal", "-shm"].reduce(Int64(0)) { sum, suffix in
            let path = database.path(percentEncoded: false) + suffix
            return sum + ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0)
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Checks a Claude API key by listing models, which costs no tokens. Nil means the key works.
enum ClaudeKey {
    static func verify(_ key: String) async -> String? {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=1")!)
        request.setValue(key.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-api-key")
        request.setValue(ClaudeClient.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.timeoutInterval = 15
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: return nil
            case 401: return "Klíč neplatí"
            case 403: return "Klíč nemá přístup"
            case let code: return "Ověření selhalo (\(code))"
            }
        } catch {
            return "Bez spojení s Claude API"
        }
    }
}
