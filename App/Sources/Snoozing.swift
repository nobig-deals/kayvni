import NodCore
import SwiftUI

extension Snooze {
    var title: String {
        switch self {
        case .laterToday: "Dnes večer"
        case .tomorrow: "Zítra ráno"
        case .weekend: "O víkendu"
        case .nextWeek: "Příští týden"
        }
    }
}

/// The days a reply reminder can wait.
enum RemindAfter: Int, CaseIterable {
    case tomorrow = 1, threeDays = 3, week = 7

    var title: String {
        switch self {
        case .tomorrow: "Zítra"
        case .threeDays: "Za 3 dny"
        case .week: "Za týden"
        }
    }
}

extension ThreadRow {
    /// What the app itself says about the conversation: until when it is snoozed, or why it came back on its own.
    var appNote: String? {
        if let until = snoozedUntil { return "Odloženo do: \(AppModel.dayAndTime(until))" }
        return switch note {
        case "woke": "Zpět z odložení"
        case "noReply": "Zatím bez odpovědi"
        default: nil
        }
    }
}

extension AppModel {
    /// "dnes 18:00", "zítra 8:00", "so 12. 12. 9:00".
    nonisolated static func dayAndTime(_ timestamp: Int64, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        var calendar = Calendar.current
        calendar.locale = Theme.cs
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Theme.cs))
        if calendar.isDate(date, inSameDayAs: now) { return "dnes \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "zítra \(time)" }
        return "\(date.formatted(Date.FormatStyle(locale: Theme.cs).weekday(.abbreviated).day().month(.defaultDigits))) \(time)"
    }

    /// Takes the conversations out of their lists until `date`; they come back on top then, or when new mail arrives in them.
    func snooze(_ ids: [Int64], until date: Date) {
        let until = Int64(date.timeIntervalSince1970)
        change(ids, "Odloženo do: \(Self.dayAndTime(until))") { try store.snooze($0, until: until) }
    }

    func unsnooze(_ ids: [Int64]) {
        change(ids, "Vráceno z odložení") { try store.unsnooze($0) }
    }

    /// Brings the conversation back in `days` days unless the other side answers first.
    func remind(_ threadId: Int64, in days: Int) {
        guard let ref = try? store.providerThread(threadId) else { return }
        let now = Int64(Date().timeIntervalSince1970), due = now + Int64(days) * 86_400
        try? store.setReplyReminder(accountId: ref.accountId, providerThreadId: ref.providerThreadId, dueAt: due, sentAt: now)
        undo = Undo(message: "Připomenu \(Self.dayAndTime(due)), když nikdo neodpoví.",
                    revert: { [store] in try? store.clearReplyReminder(threadId: threadId) }, threadId: threadId)
        loadDetail()
    }

    func cancelReminder(_ threadId: Int64) {
        try? store.clearReplyReminder(threadId: threadId)
        loadDetail()
    }

    /// Wakes what was snoozed until now and fires the reply reminders that are due. Runs twice a minute.
    func wake() {
        let back = ((try? store.wakeSnoozed()) ?? 0) + ((try? store.fireReplyReminders()) ?? 0)
        if back > 0 { reload() }
    }
}

/// The ways to snooze, for the right-click menu and the bar.
struct SnoozeChoices: View {
    @Environment(AppModel.self) private var model
    let ids: [Int64]

    var body: some View {
        ForEach(Snooze.allCases, id: \.self) { choice in
            if let date = choice.date() {
                Button("\(choice.title), \(AppModel.dayAndTime(Int64(date.timeIntervalSince1970)))") { model.snooze(ids, until: date) }
            }
        }
        Divider()
        Button("Vybrat den a čas…") { model.snoozeAsking = ids }
    }
}

/// Picking a day and time of one's own to snooze to.
struct SnoozeSheet: View {
    @Environment(AppModel.self) private var model
    let ids: [Int64]
    @State private var date = Snooze.tomorrow.date() ?? Date().addingTimeInterval(86_400)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(ids.count > 1 ? "Odložit \(plural(ids.count, "konverzaci", "konverzace", "konverzací"))" : "Odložit konverzaci")
                .font(.system(size: 15, weight: .semibold))
            Text("Zmizí ze seznamů a vrátí se nahoru ve zvolený čas, nebo dřív, když do ní přijde nová zpráva.")
                .foregroundStyle(Theme.sec).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            DatePicker("Vrátit", selection: $date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                .environment(\.locale, Theme.cs).padding(.top, 14)
            HStack(spacing: 8) {
                Button("Odložit") { model.snoozeAsking = nil; model.snooze(ids, until: date) }
                    .buttonStyle(PillButtonStyle()).keyboardShortcut(.defaultAction)
                Button("Zrušit") { model.snoozeAsking = nil }.buttonStyle(PillButtonStyle(prominent: false)).keyboardShortcut(.cancelAction)
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 420)
        .font(.system(size: 13))
        .foregroundStyle(Theme.text)
        .background(Color.white)
    }
}
