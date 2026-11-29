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
            if model.onboardingStep != .welcome {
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
        .frame(width: 620, height: 560)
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
                    Button(skip) { advance() }.buttonStyle(PillButtonStyle(prominent: false))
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

    var body: some View {
        let google = model.google
        StepPage(title: "Připoj Gmail a Google Kalendář",
                 text: "Přihlásíš se v prohlížeči. Kayvni pak stáhne poštu za poslední dva měsíce a kalendář na čtyři měsíce dopředu.",
                 canGoOn: !google.googleAccounts.isEmpty && !google.signingIn) {
            VStack(alignment: .leading, spacing: 14) {
                if google.config == nil {
                    clientSetup
                } else {
                    ForEach(google.googleAccounts) { account in
                        HStack(spacing: 10) {
                            Circle().fill(Color(css: account.color)).frame(width: 10, height: 10)
                            Text(account.email).font(.system(size: 14, weight: .medium))
                            Spacer()
                            Label("Připojeno", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.okText)
                        }
                        .padding(12)
                        .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                    }
                    if google.signingIn {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Dokonči přihlášení v prohlížeči…").foregroundStyle(Theme.sec)
                            Spacer()
                            Button("Zrušit") { signIn?.cancel() }.buttonStyle(PillButtonStyle(prominent: false, small: true))
                        }
                    } else {
                        Button {
                            error = nil
                            signIn = Task {
                                do { _ = try await google.signIn(); model.reload(); google.start() }
                                catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                            }
                        } label: {
                            Label(google.googleAccounts.isEmpty ? "Přihlásit se Googlem" : "Přidat další účet Google", systemImage: "person.crop.circle.badge.plus")
                        }
                        .buttonStyle(PillButtonStyle(prominent: google.googleAccounts.isEmpty))
                    }
                }
                if let error { Text(error).foregroundStyle(Color(hex: 0xD92D20)).fixedSize(horizontal: false, vertical: true) }
                Text("Pošta zůstává v tomhle Macu. Claudovi jde jen nová pošta z posledních 14 dní, a jen když zadáš jeho klíč.")
                    .font(.system(size: 12)).foregroundStyle(Theme.ter).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var clientSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Jednorázově: OAuth klient z Google Cloud").font(.system(size: 14, weight: .semibold))
            Text("Kayvni se ke Googlu přihlašuje přes tvého vlastního OAuth klienta typu Desktop app. Načti JSON, který sis u klienta stáhl z Google Cloud Console. Uloží se do Klíčenky a soubor pak můžeš smazat.")
                .foregroundStyle(Theme.sec).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            Button { pickClient() } label: { Label("Načíst soubor klienta…", systemImage: "doc.badge.arrow.up") }
                .buttonStyle(PillButtonStyle())
        }
        .padding(16)
        .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private func pickClient() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.message = "Vyber JSON s OAuth klientem (Desktop app) z Google Cloud Console"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.google.importClient(url); error = nil }
        catch { self.error = error.localizedDescription }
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
        @Bindable var model = model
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
                Picker("Model", selection: $model.triageModel) {
                    Text("Claude Opus 5.5, nejpřesnější").tag("claude-opus-5-5")
                    Text("Claude Sonnet 5.5").tag("claude-sonnet-5-5")
                    Text("Claude Haiku 5.5, nejlevnější").tag("claude-haiku-5-5")
                }
                .frame(maxWidth: 360)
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
        let google = model.google
        StepPage(title: "Hotovo", text: "Pošta se stahuje na pozadí. Okno můžeš otevřít hned, nové zprávy přibývají průběžně.",
                 next: "Otevřít Kayvni", onNext: { model.finishOnboarding(removeDemo: removeDemo && model.hasDemo) }) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(google.googleAccounts) { account in
                    let id = account.id ?? 0
                    VStack(alignment: .leading, spacing: 6) {
                        Text(account.email).font(.system(size: 13, weight: .semibold))
                        if let p = google.progress[id], p.total > 0 {
                            ProgressView(value: Double(p.done), total: Double(p.total))
                            Text("Stahuju poštu: \(p.done) z \(p.total) zpráv").font(.system(size: 12)).foregroundStyle(Theme.sec)
                        } else if let error = google.errors[id] {
                            Text(error).font(.system(size: 12)).foregroundStyle(Color(hex: 0xD92D20)).fixedSize(horizontal: false, vertical: true)
                        } else if google.lastSync[id] != nil {
                            Label("Pošta i kalendář jsou načtené", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.okText)
                        } else {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Připravuju stahování…").foregroundStyle(Theme.sec) }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                }
                if model.hasDemo {
                    Toggle("Smazat ukázkovou poštu a kalendář", isOn: $removeDemo).toggleStyle(.checkbox)
                }
                if Keychain.apiKey != nil {
                    Text("Nová pošta z posledních 14 dní půjde Claudovi. Když jí bude víc než 30 konverzací, spustíš třídění sám tlačítkem Roztřídit, ať víš, kolik to stojí.")
                        .font(.system(size: 12)).foregroundStyle(Theme.ter).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
