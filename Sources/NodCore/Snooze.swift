import Foundation

/// The times a conversation can be snoozed to with one click.
public enum Snooze: String, Sendable, CaseIterable {
    case laterToday, tomorrow, weekend, nextWeek

    /// When the choice brings the conversation back, or nil when it makes no sense now
    /// (this evening after five, the weekend on a weekend).
    public func date(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        func at(_ hour: Int, daysFromToday days: Int) -> Date? {
            calendar.date(byAdding: .day, value: days, to: today).flatMap { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: $0) }
        }
        // 1 is Sunday, 7 Saturday.
        let weekday = calendar.component(.weekday, from: now)
        switch self {
        case .laterToday: return calendar.component(.hour, from: now) < 17 ? at(18, daysFromToday: 0) : nil
        case .tomorrow: return at(8, daysFromToday: 1)
        case .weekend: return weekday == 1 || weekday == 7 ? nil : at(9, daysFromToday: 7 - weekday)
        case .nextWeek: return at(8, daysFromToday: (9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7)
        }
    }
}
