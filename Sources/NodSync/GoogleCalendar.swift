import Foundation
import NodCore

/// Google Calendar REST calls: calendars, events in a window, and writing the owner's changes back.
public struct GoogleCalendarAPI: Sendable {
    public let session: GoogleSession
    public init(session: GoogleSession) { self.session = session }

    static let base = "https://www.googleapis.com/calendar/v3/"

    func url(_ path: String, _ query: [(String, String)] = []) -> URL {
        var c = URLComponents(string: Self.base + path)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        return c.url!
    }

    static func escape(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: Form.allowed) ?? id }

    public struct CalendarInfo: Decodable, Sendable, Hashable, Identifiable {
        public var id: String
        public var summary: String?
        public var primary: Bool?
        public var backgroundColor: String?
        public var accessRole: String?
        public var name: String { summary ?? id }
        public var writable: Bool { accessRole == "owner" || accessRole == "writer" }
    }

    public func calendars() async throws -> [CalendarInfo] {
        struct List: Decodable { var items: [CalendarInfo]?; var nextPageToken: String? }
        var out: [CalendarInfo] = [], token: String?
        repeat {
            let page = try await session.json(List.self, url("users/me/calendarList", token.map { [("pageToken", $0)] } ?? []))
            out += page.items ?? []
            token = page.nextPageToken
        } while token != nil
        return out
    }

    public struct Event: Codable, Sendable {
        public struct Time: Codable, Sendable { public var dateTime: String?; public var date: String?; public var timeZone: String? }
        public struct Person: Codable, Sendable {
            public var email: String?
            public var displayName: String?
            public var responseStatus: String?
            public var isSelf: Bool?
            enum CodingKeys: String, CodingKey { case email, displayName, responseStatus, isSelf = "self" }
        }
        public var id: String?
        public var status: String?
        public var summary: String?
        public var description: String?
        public var location: String?
        public var start: Time?
        public var end: Time?
        public var attendees: [Person]?
        public var hangoutLink: String?
    }

    /// Single events (recurring ones expanded) that overlap the window.
    public func events(calendarId: String, from: Date, to: Date) async throws -> [Event] {
        struct Page: Decodable { var items: [Event]?; var nextPageToken: String? }
        var out: [Event] = [], token: String?
        repeat {
            var q = [("timeMin", Self.stamp(from)), ("timeMax", Self.stamp(to)), ("singleEvents", "true"), ("maxResults", "250")]
            if let token { q.append(("pageToken", token)) }
            let page = try await session.json(Page.self, url("calendars/\(Self.escape(calendarId))/events", q))
            out += page.items ?? []
            token = page.nextPageToken
        } while token != nil
        return out
    }

    /// Creates an event; with `meet` Google adds a Meet link. Invitations go out to the attendees.
    public func insert(calendarId: String, _ event: CalendarEvent, meet: Bool) async throws -> Event {
        var body = Self.body(event)
        if meet {
            body["conferenceData"] = ["createRequest": ["requestId": UUID().uuidString, "conferenceSolutionKey": ["type": "hangoutsMeet"]]]
        }
        return try await session.json(Event.self, url("calendars/\(Self.escape(calendarId))/events",
                                                      [("conferenceDataVersion", "1"), ("sendUpdates", "all")]),
                                      method: "POST", body: try JSONSerialization.data(withJSONObject: body))
    }

    public func patch(calendarId: String, eventId: String, _ event: CalendarEvent) async throws -> Event {
        try await session.json(Event.self, url("calendars/\(Self.escape(calendarId))/events/\(Self.escape(eventId))", [("sendUpdates", "all")]),
                               method: "PATCH", body: try JSONSerialization.data(withJSONObject: Self.body(event)))
    }

    /// Deletes an event; one already gone counts as deleted.
    public func delete(calendarId: String, eventId: String) async throws {
        do { _ = try await session.data("DELETE", url("calendars/\(Self.escape(calendarId))/events/\(Self.escape(eventId))", [("sendUpdates", "all")])) }
        catch GoogleError.http(let status, _) where status == 404 || status == 410 {}
    }

    static func body(_ e: CalendarEvent) -> [String: Any] {
        var body: [String: Any] = [
            "summary": e.title,
            "description": e.notes,
            "location": e.location,
            "start": ["dateTime": stamp(Date(timeIntervalSince1970: TimeInterval(e.start)))],
            "end": ["dateTime": stamp(Date(timeIntervalSince1970: TimeInterval(e.end)))],
        ]
        let people = e.attendees.filter { $0.email.contains("@") }
        if !people.isEmpty { body["attendees"] = people.map { ["email": $0.email, "displayName": $0.name] } }
        return body
    }

    static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    static func parse(_ text: String?) -> Int64? {
        guard let text else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: text) { return Int64(d.timeIntervalSince1970) }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text).map { Int64($0.timeIntervalSince1970) }
    }
}

public enum GoogleEventMapper {
    /// A Google event as the app stores it, or nil for what the week view does not show yet:
    /// cancelled events, all-day events, and invitations the owner declined.
    public static func event(_ g: GoogleCalendarAPI.Event, calendarId: String, accountId: Int64) -> CalendarEvent? {
        guard g.status != "cancelled", let id = g.id,
              let start = GoogleCalendarAPI.parse(g.start?.dateTime), let end = GoogleCalendarAPI.parse(g.end?.dateTime) else { return nil }
        let me = g.attendees?.first { $0.isSelf == true }
        if me?.responseStatus == "declined" { return nil }
        let attendees = (g.attendees ?? []).filter { $0.isSelf != true }.map { p in
            Attendee(name: p.displayName ?? p.email ?? "", email: p.email ?? "",
                     response: p.responseStatus == "accepted" ? "accepted" : p.responseStatus == "declined" ? "declined" : "pending")
        }
        return CalendarEvent(accountId: accountId, providerId: "\(calendarId)|\(id)", title: g.summary ?? "(bez názvu)", start: start, end: end,
                             location: g.location ?? "", notes: g.description.map(HTMLText.plain) ?? "",
                             video: g.hangoutLink == nil ? "" : "meet", videoURL: g.hangoutLink,
                             status: me?.responseStatus == "needsAction" ? "tentative" : "confirmed", attendees: attendees)
    }

    /// "calendarId|eventId" back to its parts.
    public static func split(_ providerId: String) -> (calendarId: String, eventId: String)? {
        guard let bar = providerId.lastIndex(of: "|") else { return nil }
        return (String(providerId[..<bar]), String(providerId[providerId.index(after: bar)...]))
    }
}

/// Keeps the account's chosen Google calendars mirrored in the store and sends the owner's changes back.
public struct GoogleCalendarSync: Sendable {
    public let api: GoogleCalendarAPI
    public let store: Store
    public let accountId: Int64
    public let calendarIds: [String]
    /// Where events created in the app go.
    public let defaultCalendar: String
    public var pastDays = 30
    public var futureDays = 120

    public init(api: GoogleCalendarAPI, store: Store, accountId: Int64, calendarIds: [String], defaultCalendar: String = "primary") {
        self.api = api; self.store = store; self.accountId = accountId; self.calendarIds = calendarIds; self.defaultCalendar = defaultCalendar
    }

    /// Reads the window from Google. Returns how many local rows changed.
    @discardableResult
    public func pull(now: Date = Date()) async throws -> Int {
        let from = now.addingTimeInterval(-Double(pastDays) * 86_400), to = now.addingTimeInterval(Double(futureDays) * 86_400)
        var changed = 0
        for calendarId in calendarIds {
            let remote = try await api.events(calendarId: calendarId, from: from, to: to)
                .compactMap { GoogleEventMapper.event($0, calendarId: calendarId, accountId: accountId) }
            changed += try store.mirrorEvents(remote, accountId: accountId, providerPrefix: "\(calendarId)|",
                                              from: Int64(from.timeIntervalSince1970), to: Int64(to.timeIntervalSince1970))
        }
        return changed
    }

    /// Sends new, edited and deleted events to Google. Returns how many went through.
    @discardableResult
    public func push() async throws -> Int {
        var sent = 0
        for (event, deleted) in try store.pendingEvents(accountId: accountId) {
            guard let id = event.id else { continue }
            let remote = event.providerId.flatMap(GoogleEventMapper.split)
            if deleted {
                if let remote { try await api.delete(calendarId: remote.calendarId, eventId: remote.eventId) }
                try store.purgeEvent(id)
            } else if let remote {
                let saved = try await api.patch(calendarId: remote.calendarId, eventId: remote.eventId, event)
                try store.markEventSynced(id, providerId: event.providerId!, videoURL: saved.hangoutLink)
            } else {
                let saved = try await api.insert(calendarId: defaultCalendar, event, meet: event.video == "meet")
                guard let remoteId = saved.id else { continue }
                try store.markEventSynced(id, providerId: "\(defaultCalendar)|\(remoteId)", videoURL: saved.hangoutLink)
            }
            sent += 1
        }
        return sent
    }
}
