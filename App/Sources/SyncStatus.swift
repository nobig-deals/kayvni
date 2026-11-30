import NodCore
import NodSync
import SwiftUI

/// What the Google sync and Claude are doing right now, said in words: after onboarding, and at the foot
/// of the sidebar while it runs. A long first read with no word on it looks like a hang.
@MainActor
enum SyncWords {
    /// Gmail lets one user fetch about 90 full messages a minute (see GoogleSession.unitsPerMinute).
    static let messagesPerMinute = 90

    static func remaining(_ p: GmailSync.Progress) -> String {
        let minutes = Int((Double(p.total - p.done) / Double(messagesPerMinute)).rounded(.up))
        return minutes <= 1 ? "zbývá chvilka" : "zbývá asi \(minutes) min"
    }

    static func count(_ n: Int) -> String { n.formatted(.number.locale(Theme.cs)) }

    /// A rough price of sorting `n` conversations with the chosen models; a third of them get a draft.
    static func triageCost(_ n: Int, model: AppModel) -> String {
        let perConversation: [String: Double] = ["claude-opus-5-5": 0.018, "claude-sonnet-5-5": 0.009, "claude-haiku-5-5": 0.0005]
        var usd = perConversation[model.triageModel] ?? 0.018
        if model.draftModel != model.triageModel { usd += (perConversation[model.draftModel] ?? 0.018) / 3 }
        return Usage.usd(usd * Double(n))
    }
}

/// One account after onboarding: the calendar, the mail with its progress and time left.
struct AccountSyncCard: View {
    @Environment(AppModel.self) private var model
    let account: Account

    var body: some View {
        let google = model.google
        let id = account.id ?? 0
        VStack(alignment: .leading, spacing: 10) {
            Text(account.email).font(.system(size: 13, weight: .semibold))
            if google.calendarSync[id] != nil || google.lastSync[id] != nil {
                Label("Kalendář je načtený", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.okText)
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Načítám kalendář…").foregroundStyle(Theme.sec) }
            }
            if let p = google.progress[id], p.total > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(p.done), total: Double(p.total))
                    Text("Stahuju poštu za poslední dva měsíce: \(SyncWords.count(p.done)) z \(SyncWords.count(p.total)) zpráv, \(SyncWords.remaining(p)). Google pustí zhruba \(SyncWords.messagesPerMinute) zpráv za minutu, nejnovější jdou první.")
                        .font(.system(size: 12)).foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true)
                }
            } else if let error = google.errors[id] {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12))
                    .foregroundStyle(Color(hex: 0xD92D20)).fixedSize(horizontal: false, vertical: true)
            } else if google.lastSync[id] != nil {
                Label("Pošta za poslední dva měsíce je stažená", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.okText)
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Zjišťuju, kolik pošty je ke stažení…").foregroundStyle(Theme.sec) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// What Claude does with the mail: waits for the download, sorts, or waits for a click on a big backlog.
struct ClaudeSyncLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let waiting = model.queue["pending"] ?? 0
        let downloading = model.google.progress.values.contains { $0.total > 0 }
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "sparkle").foregroundStyle(Theme.accent).frame(width: 16)
            Group {
                if Keychain.apiKey == nil {
                    Text("Bez klíče Claude poštu netřídí. Klíč přidáš v Nastavení → Claude.")
                } else if model.isTriaging {
                    Text("Claude třídí: zbývá \(SyncWords.count(model.queueTotal)) konverzací.")
                } else if downloading {
                    Text("Claude počká, až se pošta stáhne. Pak roztřídí konverzace s novou zprávou z posledních 14 dní\(waiting > 0 ? " (zatím \(SyncWords.count(waiting)))" : "").")
                } else if waiting > 30 {
                    Text("Ke třídění čeká \(SyncWords.count(waiting)) konverzací, odhadem za \(SyncWords.triageCost(waiting, model: model)). Spustíš to tlačítkem Roztřídit v Příchozích.")
                } else {
                    Text("Claude má všechno roztříděné.")
                }
            }
            .font(.system(size: 12.5)).foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The sidebar's line while Google sync runs or fails. Nothing when all is quiet.
struct SidebarSyncLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let google = model.google
        let running = google.progress.values.filter { $0.total > 0 }
        if !running.isEmpty {
            let p = GmailSync.Progress(done: running.map(\.done).reduce(0, +), total: running.map(\.total).reduce(0, +))
            VStack(alignment: .leading, spacing: 5) {
                Text("Stahuju poštu: \(SyncWords.count(p.done)) z \(SyncWords.count(p.total))").font(.system(size: 11.5))
                ProgressView(value: Double(p.done), total: Double(p.total)).controlSize(.mini)
                Text(SyncWords.remaining(p)).font(.system(size: 11)).foregroundStyle(Theme.sec)
            }
            .padding(.horizontal, 8).padding(.bottom, 10)
            .help("Google pustí zhruba \(SyncWords.messagesPerMinute) zpráv za minutu. Nejnovější pošta jde první, Claude ji roztřídí po stažení.")
        } else if !google.errors.isEmpty {
            Button {
                UserDefaults.standard.set("accounts", forKey: "settingsTab")
                openSettings()
            } label: {
                Label("Synchronizace hlásí chybu", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.warnText)
                    .padding(.horizontal, 8).padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(google.errors.values.first ?? "")
        }
    }
}
