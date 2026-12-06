import Foundation
import NodCore

/// Reads the calendar part of an invitation (iCalendar, RFC 5545) as far as the app shows it.
public enum ICS {
    /// The invitation or cancellation in the text, or nil for anything else (a published calendar, a reply).
    public static func invite(_ text: String, calendar: Calendar = .current) -> Invite? {
        var method = "", inEvent = false, done = false
        var uid = "", title = "", location = "", organizerName = "", organizerEmail = "", attendees = 0
        var start: (ts: Int64, allDay: Bool)?, end: (ts: Int64, allDay: Bool)?
        for line in unfolded(text) {
            guard let colon = valueStart(line) else { continue }
            let head = line[..<colon].split(separator: ";", omittingEmptySubsequences: false)
            let name = head[0].uppercased(), value = String(line[line.index(after: colon)...])
            var params: [String: String] = [:]
            for p in head.dropFirst() {
                let pair = p.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { params[pair[0].uppercased()] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
            if name == "METHOD" { method = value.uppercased() }
            if name == "BEGIN", value.uppercased() == "VEVENT", !done { inEvent = true; continue }
            if name == "END", value.uppercased() == "VEVENT" { inEvent = false; done = true }
            guard inEvent else { continue }
            switch name {
            case "UID": uid = value
            case "SUMMARY": title = plain(value)
            case "LOCATION": location = plain(value)
            case "DTSTART": start = time(value, params, calendar)
            case "DTEND": end = time(value, params, calendar)
            case "ORGANIZER":
                organizerName = params["CN"] ?? ""
                organizerEmail = address(value)
            case "ATTENDEE": attendees += 1
            default: break
            }
        }
        guard method == "REQUEST" || method == "CANCEL", !uid.isEmpty, let start else { return nil }
        // Without an end the event takes the day, or an hour.
        let finish = end?.ts ?? start.ts + (start.allDay ? 86_400 : 3_600)
        return Invite(uid: uid, method: method, title: title, start: start.ts, end: max(finish, start.ts), allDay: start.allDay,
                      location: location, organizerName: organizerName, organizerEmail: organizerEmail, attendees: attendees)
    }

    /// Lines with their continuations joined: a line that starts with a space or a tab carries on the one before.
    static func unfolded(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: true) {
            if let first = raw.first, first == " " || first == "\t", !out.isEmpty { out[out.count - 1] += raw.dropFirst() }
            else { out.append(String(raw)) }
        }
        return out
    }

    /// The colon that ends the name and its parameters; one inside a quoted parameter does not count.
    static func valueStart(_ line: String) -> String.Index? {
        var quoted = false
        for i in line.indices {
            if line[i] == "\"" { quoted.toggle() }
            else if line[i] == ":", !quoted { return i }
        }
        return nil
    }

    static func plain(_ value: String) -> String {
        value.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";").replacingOccurrences(of: "\\\\", with: "\\")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func address(_ value: String) -> String {
        value.lowercased().hasPrefix("mailto:") ? String(value.dropFirst(7)).lowercased() : ""
    }

    /// Outlook names time zones its own way; these are the ones Central European mail brings.
    private static let windowsZones = [
        "Central Europe Standard Time": "Europe/Prague", "Central European Standard Time": "Europe/Warsaw", "W. Europe Standard Time": "Europe/Berlin",
        "Romance Standard Time": "Europe/Paris", "GMT Standard Time": "Europe/London", "UTC": "UTC",
        "Eastern Standard Time": "America/New_York", "Pacific Standard Time": "America/Los_Angeles",
    ]

    /// "20261207", "20261207T130000Z" or "20261207T140000" with a TZID; an unknown zone counts as the owner's.
    static func time(_ value: String, _ params: [String: String], _ calendar: Calendar) -> (ts: Int64, allDay: Bool)? {
        let digits = value.filter(\.isNumber)
        guard digits.count >= 8, let y = Int(digits.prefix(4)), let mo = Int(digits.dropFirst(4).prefix(2)), let d = Int(digits.dropFirst(6).prefix(2)) else { return nil }
        let allDay = !value.contains("T")
        var parts = DateComponents(year: y, month: mo, day: d)
        if !allDay, digits.count >= 14 {
            parts.hour = Int(digits.dropFirst(8).prefix(2)); parts.minute = Int(digits.dropFirst(10).prefix(2)); parts.second = Int(digits.dropFirst(12).prefix(2))
        }
        var cal = calendar
        if value.hasSuffix("Z") { cal.timeZone = TimeZone(identifier: "UTC")! }
        else if !allDay, let id = params["TZID"], let zone = TimeZone(identifier: id) ?? windowsZones[id].flatMap(TimeZone.init(identifier:)) { cal.timeZone = zone }
        return cal.date(from: parts).map { (Int64($0.timeIntervalSince1970), allDay) }
    }
}
