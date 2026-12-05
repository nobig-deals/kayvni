import AppKit
import NodCore
import NodSync
import SwiftUI
import UniformTypeIdentifiers

enum OnboardingStep: Int, CaseIterable {
    case welcome, google, calendars, signature, claude, done
}

/// First run: connect Gmail with Google Calendar, pick calendars, check the signature, add the Claude key,
/// and watch the mail come in. Each step can be left with one button.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if model.onboardingStep != .welcome, !model.addingAccount {
                HStack(spacing: 6) {
                    ForEach(OnboardingStep.allCases.dropFirst(), id: \.self) { step in
                        Capsule().fill(step.rawValue <= model.onboardingStep.rawValue ? Theme.accent : Color.black.opacity(0.1))
                            .frame(width: step == model.onboardingStep ? 22 : 8, height: 6)
                    }
                }
                .padding(.top, 20)
                .animation(.snappy, value: model.onboardingStep)
            }
            Group {
                switch model.onboardingStep {
                case .welcome: WelcomeStep()
                case .google: GoogleStep()
                case .calendars: CalendarsStep()
                case .signature: SignatureStep()
                case .claude: ClaudeStep()
                case .done: DoneStep()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 620, height: 680)
        .background(.white)
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
    }
}

/// Title, text, content, and the bottom bar shared by the steps.
private struct StepPage<Content: View>: View {
    @Environment(AppModel.self) private var model
    let title: String
    let text: String
    var next: String = "Pokračovat"
    var canGoOn = true
    var skip: String?
    var onSkip: (() -> Void)?
    var onNext: (() -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 22, weight: .semibold)).padding(.top, 26)
            Text(text).foregroundStyle(Theme.sec).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            ScrollView { content.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 18) }
                .scrollIndicators(.automatic)
            HStack {
                if let back = OnboardingStep(rawValue: model.onboardingStep.rawValue - 1), back != .welcome {
                    Button("Zpět") { model.onboardingStep = back }.buttonStyle(PillButtonStyle(prominent: false))
                }
                Spacer()
                if let skip {
                    Button(skip) { onSkip?() ?? advance() }.buttonStyle(PillButtonStyle(prominent: false)).keyboardShortcut(.cancelAction)
                }
                Button(next) { onNext?() ?? advance() }
                    .buttonStyle(PillButtonStyle()).keyboardShortcut(.defaultAction).disabled(!canGoOn).opacity(canGoOn ? 1 : 0.5)
            }
            .padding(.bottom, 22)
        }
        .padding(.horizontal, 36)
    }

    private func advance() {
        if let next = OnboardingStep(rawValue: model.onboardingStep.rawValue + 1) { model.onboardingStep = next }
    }
}

// MARK: Steps

private struct WelcomeStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104).padding(.top, 46)
            Text("Vítej v Kayvni").font(.system(size: 26, weight: .semibold)).padding(.top, 14)
            VStack(alignment: .leading, spacing: 14) {
                line("tray.full", "Claude přečte novou poštu a řekne ti, kdo co chce.")
                line("return", "Ke každé konverzaci navrhne další krok. Potvrdíš ho Enterem.")
                line("calendar", "Kalendář je hned vedle. Schůzku přidáš větou nebo hlasem.")
            }
            .padding(.top, 28)
            Spacer()
            HStack(spacing: 10) {
                Button("Zatím jen ukázka") { model.finishOnboarding(removeDemo: false) }.buttonStyle(PillButtonStyle(prominent: false))
                Button("Připojit Gmail") { model.onboardingStep = .google }.buttonStyle(PillButtonStyle()).keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 30)
        }
        .frame(maxWidth: .infinity)
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Theme.accent).frame(width: 24)
            Text(text).font(.system(size: 14))
        }
    }
}

private struct GoogleStep: View {
    @Environment(AppModel.self) private var model
    @State private var error: String?
    @State private var signIn: Task<Void, Never>?
    /// The four setup steps show until the first account is in, and again for each further one:
    /// a client made in Google's Personal mode works only for the address that made it.
    @State private var adding = false
    @State private var email = ""
    @State private var opened = false
    @State private var loaded: String?
    @State private var reuse = false
    @State private var dropping = false
    @State private var checking: Set<Int64> = []
    /// The account just signed in while adding one; it shows only if Google still needs an API turned on.
    @State private var added: Int64?

    private var emailOK: Bool {
        let parts = email.trimmingCharacters(in: .whitespaces).split(separator: "@")
        return parts.count == 2 && parts[1].contains(".")
    }
    private var address: String? { emailOK ? email.trimmingCharacters(in: .whitespaces) : nil }

    var body: some View {
        if model.addingAccount { addPage } else { firstRunPage }
    }

    private var firstRunPage: some View {
        let google = model.google
        let setup = google.googleAccounts.isEmpty || adding
        return StepPage(title: "Připoj Gmail a Google Kalendář",
                 text: setup
                    ? "Kayvni nemá vlastní přístup ke Gmailu. Vytvoříš mu ho jednou ve svém účtu Google, zabere to asi dvě minuty. Jdi popořadě."
                    : "Kayvni stáhne poštu za poslední dva měsíce a kalendář na čtyři měsíce dopředu.",
                 canGoOn: !google.googleAccounts.isEmpty && !google.signingIn && !adding && google.apisOff.isEmpty) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(google.googleAccounts) { account in accountRow(account) }
                if setup {
                    guide
                } else {
                    Button { adding = true } label: { Label("Přidat další účet Google", systemImage: "person.crop.circle.badge.plus") }
                        .buttonStyle(PillButtonStyle(prominent: false))
                }
                if let error { Text(error).foregroundStyle(Color(hex: 0xD92D20)).fixedSize(horizontal: false, vertical: true) }
                Text("Pošta zůstává v tomhle Macu. Claudovi jde jen nová pošta z posledních 14 dní, a jen když zadáš jeho klíč.")
                    .font(.system(size: 12)).foregroundStyle(Theme.ter).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One more account: the four steps, then the sheet closes. Calendars, signature and the Claude key stay as they are.
    private var addPage: some View {
        let google = model.google
        let account = added.flatMap { id in google.googleAccounts.first { $0.id == id } }
        return StepPage(title: "Přidej účet Google",
                        text: "Každá adresa potřebuje u Googlu vlastní přístup pro Kayvni. Zabere to asi dvě minuty, jdi popořadě.",
                        next: "Hotovo", canGoOn: account != nil && google.apisOff[added ?? 0] == nil,
                        skip: "Zrušit", onSkip: { signIn?.cancel(); model.finishAdding() }, onNext: { model.finishAdding() }) {
            VStack(alignment: .leading, spacing: 14) {
                if let account { accountRow(account) } else { guide }
                if let error { Text(error).foregroundStyle(Color(hex: 0xD92D20)).fixedSize(horizontal: false, vertical: true) }
                Text("Kalendář a podpis se převezmou z Googlu. Kalendáře změníš v Nastavení → Účty, podpis v Nastavení → Podpisy.")
                    .font(.system(size: 12)).foregroundStyle(Theme.ter).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: The four steps

    private var guide: some View {
        let google = model.google
        let haveFile = loaded != nil || reuse
        let current = !emailOK ? 1 : !(opened || haveFile) ? 2 : !haveFile ? 3 : 4
        return VStack(alignment: .leading, spacing: 18) {
            SetupStep(number: 1, current: current, title: "Napiš adresu, kterou chceš připojit") {
                TextField(String("jmeno@gmail.com"), text: $email)
                    .textFieldStyle(.roundedBorder).font(.system(size: 13.5)).frame(maxWidth: 300)
                    .textContentType(.emailAddress)
            }
            SetupStep(number: 2, current: current, title: "Vytvoř Kayvni přístup u Googlu") {
                Button {
                    NSWorkspace.shared.open(GoogleClientConfig.personalSetup(for: address))
                    opened = true
                } label: { Label("Otevřít stránku Googlu", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(PillButtonStyle(prominent: current == 2, small: true))
                VStack(alignment: .leading, spacing: 5) {
                    hint("Přihlas se adresou z\u{00A0}kroku 1. Napoprvé chce Google Cloud ještě zemi a souhlas s\u{00A0}podmínkami.")
                    hint("Na stránce nic neměň: zaškrtni souhlas a klikni na Pokračovat (Continue).")
                    hint("Ve vyskočeném okně klikni na Stáhnout JSON (Download JSON). Okno nezavírej dřív, podruhé ho Google nenabídne.")
                }
            }
            SetupStep(number: 3, current: current, title: "Načti stažený soubor") {
                dropZone
                if adding || model.addingAccount, google.config != nil, loaded == nil, !reuse {
                    Button("Mám jeden soubor pro všechny adresy (Google Workspace)") { reuse = true }
                        .buttonStyle(.link).font(.system(size: 12))
                }
            }
            SetupStep(number: 4, current: current, title: "Přihlas se") {
                if google.signingIn {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Dokonči přihlášení v prohlížeči…").foregroundStyle(Theme.sec)
                        Button("Zrušit") { signIn?.cancel() }.buttonStyle(PillButtonStyle(prominent: false, small: true))
                    }
                    hint("Google hlásí chybu? Nejspíš jsi vybral jinou adresu než v kroku 1. Klikni na Zrušit a zkus to znovu.")
                } else {
                    Button { start() } label: { Label("Přihlásit se Googlem", systemImage: "person.crop.circle.badge.checkmark") }
                        .buttonStyle(PillButtonStyle(prominent: current == 4, small: true))
                        .disabled(!haveFile).opacity(haveFile ? 1 : 0.5)
                    hint("V prohlížeči vyber \(address ?? "svou adresu"), nech zaškrtnutý Gmail i Kalendář a potvrď.")
                }
            }
            Link("Nejde to? Ruční postup na GitHubu", destination: URL(string: "https://github.com/nobig-deals/kayvni#connect-google")!)
                .font(.system(size: 12)).foregroundStyle(Theme.accentText)
        }
    }

    private var dropZone: some View {
        HStack(spacing: 12) {
            Image(systemName: loaded != nil ? "checkmark.circle.fill" : "doc.badge.arrow.up")
                .font(.system(size: 20)).foregroundStyle(loaded != nil ? Theme.ok : Theme.sec)
            VStack(alignment: .leading, spacing: 2) {
                Text(loaded.map { "Načteno: \($0)" } ?? "Přetáhni sem soubor ze Stažených")
                    .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if loaded == nil {
                    Text("Jmenuje se client_secret_….json").font(.system(size: 12)).foregroundStyle(Theme.ter)
                }
            }
            Spacer(minLength: 8)
            Button(loaded == nil ? "Vybrat soubor…" : "Jiný soubor…") { pickClient() }
                .buttonStyle(PillButtonStyle(prominent: false, small: true))
        }
        .padding(12)
        .background(dropping ? Theme.accent.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dropping ? Theme.accent : Color.black.opacity(0.18),
                                                                  style: StrokeStyle(lineWidth: 1, dash: loaded == nil ? [4, 3] : [])))
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            load(url)
            return true
        } isTargeted: { dropping = $0 }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.sec).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Accounts

    private func accountRow(_ account: Account) -> some View {
        let google = model.google
        let id = account.id ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(Color(css: account.color)).frame(width: 10, height: 10)
                Text(account.email).font(.system(size: 14, weight: .medium))
                Spacer()
                if google.apisOff[id] == nil {
                    Label("Připojeno", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.okText)
                } else {
                    Label("Ještě jeden krok", systemImage: "exclamationmark.circle.fill").foregroundStyle(Theme.warnText)
                }
            }
            if let url = google.apisOff[id] {
                Text("Google má pro tenhle přístup vypnutý Gmail nebo Kalendář. Klikni na Zapnout, v Googlu potvrď Povolit (Enable) a pak tady Zkusit znovu.")
                    .font(.system(size: 12)).foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Zapnout v Google Cloud") { NSWorkspace.shared.open(url) }.buttonStyle(PillButtonStyle(small: true))
                    Button("Zkusit znovu") {
                        checking.insert(id)
                        Task { await google.check(account); checking.remove(id); if google.apisOff[id] == nil { google.start() } }
                    }
                    .buttonStyle(PillButtonStyle(prominent: false, small: true)).disabled(checking.contains(id))
                    if checking.contains(id) { ProgressView().controlSize(.small) }
                }
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Actions

    private func start() {
        let google = model.google
        error = nil
        signIn = Task {
            do {
                let account = try await google.signIn(hint: address)
                model.reload()
                google.start()
                adding = false; email = ""; opened = false; loaded = nil; reuse = false
                if model.addingAccount {
                    if google.apisOff[account.id ?? 0] == nil { model.finishAdding() } else { added = account.id }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func pickClient() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.message = "Vyber soubor client_secret_….json, který ti Google právě stáhl"
        panel.prompt = "Načíst"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    private func load(_ url: URL) {
        do {
            try model.google.importClient(url)
            loaded = url.lastPathComponent
            reuse = false
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One numbered setup step: a dot that turns into a check when done, the title, and what to do.
private struct SetupStep<Content: View>: View {
    let number: Int
    let current: Int
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        let done = number < current
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Theme.ok : number == current ? Theme.accent : Color.black.opacity(0.08))
                if done {
                    Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.system(size: 12, weight: .semibold)).foregroundStyle(number == current ? Color.white : Theme.sec)
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(number > current ? Theme.sec : Theme.text)
                    .padding(.top, 2)
                content
            }
        }
    }
}

private struct CalendarsStep: View {
    @Environment(AppModel.self) private var model
    @State private var lists: [Int64: [GoogleCalendarAPI.CalendarInfo]] = [:]
    @State private var chosen: [Int64: Set<String>] = [:]

    var body: some View {
        StepPage(title: "Které kalendáře ukázat?",
                 text: "Vybrané kalendáře uvidíš v týdnu vedle pošty. Události, které vytvoříš v Kayvni, půjdou do hlavního kalendáře účtu.",
                 onNext: save) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(model.google.googleAccounts) { account in
                    let id = account.id ?? 0
                    VStack(alignment: .leading, spacing: 8) {
                        Text(account.email).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.sec)
                        if let list = lists[id] {
                            ForEach(list) { cal in
                                Toggle(isOn: Binding(get: { chosen[id, default: []].contains(cal.id) },
                                                     set: { on in if on { chosen[id, default: []].insert(cal.id) } else { chosen[id, default: []].remove(cal.id) } })) {
                                    HStack(spacing: 8) {
                                        Circle().fill(Color(css: cal.backgroundColor ?? "#2F6FED")).frame(width: 9, height: 9)
                                        Text(cal.name)
                                        if cal.primary == true { Text("hlavní").font(.system(size: 11.5)).foregroundStyle(Theme.ter) }
                                    }
                                }
                                .toggleStyle(.checkbox)
                            }
                        } else {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Načítám kalendáře…").foregroundStyle(Theme.sec) }
                        }
                    }
                }
            }
        }
        .task {
            for account in model.google.googleAccounts {
                guard let id = account.id else { continue }
                lists[id] = await model.google.calendars(for: account)
                chosen[id] = Set(model.google.chosenCalendars(id) ?? lists[id]?.filter { $0.primary == true }.map(\.id) ?? [])
            }
        }
    }

    private func save() {
        for (id, set) in chosen { model.google.setChosenCalendars(Array(set), for: id) }
        model.onboardingStep = .signature
        Task { await model.google.syncAll(calendars: true) }
    }
}

private struct SignatureStep: View {
    @Environment(AppModel.self) private var model
    @State private var texts: [Int64: String] = [:]

    var body: some View {
        StepPage(title: "Podpis",
                 text: "Vloží se pod každou novou zprávu a odpověď. Pokud ho máš v Gmailu, je převzatý odtamtud.",
                 onNext: save) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(model.google.googleAccounts) { account in
                    let id = account.id ?? 0
                    VStack(alignment: .leading, spacing: 6) {
                        Text(account.email).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.sec)
                        TextEditor(text: Binding(get: { texts[id] ?? "" }, set: { texts[id] = $0 }))
                            .font(.system(size: 13.5)).scrollContentBackground(.hidden)
                            .padding(8).frame(height: 96)
                            .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
        .onAppear {
            for account in model.google.googleAccounts {
                if let id = account.id { texts[id] = (try? model.store.signature(accountId: id)) ?? "" }
            }
        }
    }

    private func save() {
        for (id, text) in texts { try? model.store.setSignature(text, accountId: id) }
        model.onboardingStep = .claude
    }
}

private struct ClaudeStep: View {
    @Environment(AppModel.self) private var model
    @State private var key = Keychain.apiKey ?? ""
    @State private var problem: String?
    @State private var checking = false
    @State private var works = false

    var body: some View {
        StepPage(title: "Claude",
                 text: "Claude čte novou poštu, navrhuje další kroky a čte věty pro kalendář. Potřebuje tvůj klíč Claude API; ukládá se jen do Klíčenky.",
                 next: key.isEmpty ? "Přeskočit" : "Pokračovat") {
            VStack(alignment: .leading, spacing: 12) {
                SecureField("Klíč Claude API (sk-ant-…)", text: $key)
                    .textFieldStyle(.roundedBorder).font(.system(size: 13.5))
                    .onChange(of: key) { _, new in Keychain.apiKey = new; works = false; problem = nil }
                HStack(spacing: 10) {
                    Button("Ověřit klíč") {
                        checking = true
                        Task { problem = await ClaudeKey.verify(key); works = problem == nil; checking = false }
                    }
                    .buttonStyle(PillButtonStyle(prominent: false, small: true)).disabled(key.isEmpty || checking)
                    if checking { ProgressView().controlSize(.small) }
                    if works { Label("Klíč funguje", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.okText) }
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color(hex: 0xD92D20)) }
                    Spacer()
                    Link("Kde klíč vzít", destination: URL(string: "https://console.anthropic.com/settings/keys")!).font(.system(size: 12.5))
                }
                Text("Poštu třídí Claude Haiku, který je levný a na třídění stačí. Odpovědi a připomínky píše Claude Sonnet, jen když jsou potřeba. Změníš to v Nastavení → Claude.")
                    .foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true)
                Text("Bez klíče se pošta stáhne, ale nebude roztříděná. Kolik Claude stojí, uvidíš v Nastavení, v záložce Spotřeba.")
                    .font(.system(size: 12)).foregroundStyle(Theme.ter).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DoneStep: View {
    @Environment(AppModel.self) private var model
    @State private var removeDemo = true

    var body: some View {
        StepPage(title: "Hotovo",
                 text: "Kayvni teď stahuje kalendář a poštu. Okno můžeš otevřít hned: pošta přibývá od nejnovější a stav uvidíš i dole v levém panelu.",
                 next: "Otevřít Kayvni", onNext: { model.finishOnboarding(removeDemo: removeDemo && model.hasDemo) }) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(model.google.googleAccounts) { AccountSyncCard(account: $0) }
                ClaudeSyncLine()
                if model.hasDemo {
                    Toggle("Smazat ukázkovou poštu a kalendář", isOn: $removeDemo).toggleStyle(.checkbox)
                }
            }
        }
    }
}
