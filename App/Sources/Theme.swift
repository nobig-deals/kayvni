import SwiftUI

/// Colours and small shared pieces. Values match the approved prototype.
enum Theme {
    static let text = Color(hex: 0x1D1D1F)
    static let sec = Color(hex: 0x6E6E73)
    static let ter = Color(hex: 0xA1A1A6)
    static let sep = Color.black.opacity(0.09)
    static let accent = Color(hex: 0x0A7AFF)
    static let accentText = Color(hex: 0x0763CF)
    static let warn = Color(hex: 0xD9730D)
    static let warnText = Color(hex: 0xA8570A)
    static let ok = Color(hex: 0x2E9D6A)
    static let okText = Color(hex: 0x1F7A50)
    static let side = Color(hex: 0xE9EAEF)
    static let hover = Color.black.opacity(0.05)
    static let pick = Color.black.opacity(0.085)
    /// Saturday and Sunday columns in the week.
    static let weekend = Color.black.opacity(0.022)
    /// Time out of office in the calendar.
    static let away = Color(hex: 0xEDEDEF)
    static let cs = Locale(identifier: "cs_CZ")
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
    init(css: String) {
        self.init(hex: UInt32(css.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x2F6FED)
    }
}

/// "9:12" today, "včera", a weekday within the week, otherwise a date.
func shortTime(_ timestamp: Int64, now: Date = Date()) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
    var cal = Calendar.current
    cal.locale = Theme.cs
    if cal.isDate(date, inSameDayAs: now) { return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Theme.cs)) }
    if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return "včera" }
    if now.timeIntervalSince(date) < 6 * 86_400 { return date.formatted(Date.FormatStyle(locale: Theme.cs).weekday(.wide)) }
    return date.formatted(Date.FormatStyle(locale: Theme.cs).day().month(.defaultDigits))
}

/// Czech plural: 1 věc, 2 věci, 5 věcí.
func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    "\(n) " + (n == 1 ? one : (2...4).contains(n) ? few : many)
}

/// Filled capsule button, the one primary action of a panel.
struct PillButtonStyle: ButtonStyle {
    var prominent = true
    var small = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: small ? 12 : 13, weight: .semibold))
            .padding(.horizontal, small ? 11 : 15)
            .frame(height: small ? 24 : 30)
            .foregroundStyle(prominent ? Color.white : Theme.text)
            .background(prominent ? Theme.accent : Color.black.opacity(0.07), in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct IconButtonStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16.5))
            .foregroundStyle(Color(hex: 0x3A3A3C))
            .frame(width: 36, height: 34)
            .background(hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
            .onHover { hover = $0 }
    }
}
