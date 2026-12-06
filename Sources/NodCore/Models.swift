import Foundation
import GRDB

/// Where a thread stands from the user's point of view. Replaces folders.
/// What kind of mail a thread is. Shown as folders.
public enum MailCategory: String, Codable, Sendable, CaseIterable {
    /// From a real person and matters now: a client, a deadline, money, family.
    case important
    case normal
    case newsletter
    /// Automated: receipts, shipping, system and calendar notices.
    case notification
    case spam

    public var title: String {
        switch self {
        case .important: "Důležité"
        case .normal: "Běžné"
        case .newsletter: "Newslettery"
        case .notification: "Oznámení"
        case .spam: "Spam"
        }
    }
    /// Mail of these kinds from a known sender is filed without asking Claude.
    public var skipsTriage: Bool { self == .newsletter || self == .notification || self == .spam }
}

/// How the latest message from the other side sounds.
public enum Tone: String, Codable, Sendable, CaseIterable {
    case friendly, neutral, urgent, tense, negative
    public var title: String {
        switch self {
        case .friendly: "Přátelský"
        case .neutral: "Věcný"
        case .urgent: "Naléhavý"
        case .tense: "Napjatý"
        case .negative: "Negativní"
        }
    }
}

public enum ThreadState: String, Codable, Sendable, CaseIterable {
    /// The user has to do something.
    case me
    /// The user is waiting for someone else.
    case them
    /// Worth knowing, nothing to do.
    case fyi
    case done
}

public struct MessageFlags: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let unread = MessageFlags(rawValue: 1)
    public static let flagged = MessageFlags(rawValue: 2)
    public static let draft = MessageFlags(rawValue: 4)
    /// Written by the account owner.
    public static let sent = MessageFlags(rawValue: 8)
    public static let attachment = MessageFlags(rawValue: 16)
}

public struct Account: Codable, Sendable, Identifiable, Hashable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    /// "gmail", "graph" or "imap".
    public var kind: String
    public var email: String
    public var name: String
    public var color: String
    /// Provider cursor (Gmail historyId, Graph delta link, IMAP modseq), opaque to the store.
    public var syncState: Data?
    public var createdAt: Int64
    public static let databaseTableName = "account"

    public init(kind: String, email: String, name: String, color: String) {
        self.kind = kind; self.email = email; self.name = name; self.color = color
        createdAt = Int64(Date().timeIntervalSince1970)
    }
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// A message as a mail provider hands it over. The one shape every provider maps to.
public struct IncomingMessage: Sendable {
    public var accountId: Int64
    public var providerId: String
    public var providerThreadId: String
    public var messageIdHeader: String?
    public var date: Int64
    public var fromName: String
    public var fromAddr: String
    public var recipients: [String]
    public var subject: String
    public var snippet: String
    public var bodyText: String
    public var bodyHTML: Data?
    public var flags: MessageFlags
    public var size: Int
    public var inInbox: Bool
    /// What the provider already knows about the mail (Gmail's Promotions tab means a newsletter).
    /// Sets the thread's folder unless the owner chose one; newsletters and notices then skip Claude.
    public var hint: MailCategory?
    /// How to leave the mailing list the message came from, when its headers say.
    public var unsubscribe: Unsubscribe?
    /// The invitation the message carries.
    public var invite: Invite?

    public init(accountId: Int64, providerId: String, providerThreadId: String, messageIdHeader: String? = nil,
                date: Int64, fromName: String, fromAddr: String, recipients: [String] = [], subject: String,
                snippet: String, bodyText: String, bodyHTML: Data? = nil, flags: MessageFlags = [],
                size: Int = 0, inInbox: Bool = true, hint: MailCategory? = nil, unsubscribe: Unsubscribe? = nil, invite: Invite? = nil) {
        self.accountId = accountId; self.providerId = providerId; self.providerThreadId = providerThreadId
        self.messageIdHeader = messageIdHeader; self.date = date; self.fromName = fromName; self.fromAddr = fromAddr
        self.recipients = recipients; self.subject = subject; self.snippet = snippet; self.bodyText = bodyText
        self.bodyHTML = bodyHTML; self.flags = flags; self.size = size; self.inInbox = inInbox; self.hint = hint
        self.unsubscribe = unsubscribe; self.invite = invite
    }
}

/// An invitation to an event, or its cancellation, as the message's calendar part states it.
public struct Invite: Codable, Sendable, Hashable {
    /// The event's id, the same in every calendar the event is in.
    public var uid: String
    /// "REQUEST" for an invitation or its update, "CANCEL" for a cancelled event.
    public var method: String
    public var title: String
    public var start: Int64
    public var end: Int64
    public var allDay: Bool
    public var location: String
    public var organizerName: String
    public var organizerEmail: String
    /// How many people are invited, the owner among them.
    public var attendees: Int

    public init(uid: String, method: String = "REQUEST", title: String, start: Int64, end: Int64, allDay: Bool = false, location: String = "",
                organizerName: String = "", organizerEmail: String = "", attendees: Int = 0) {
        self.uid = uid; self.method = method; self.title = title; self.start = start; self.end = end; self.allDay = allDay
        self.location = location; self.organizerName = organizerName; self.organizerEmail = organizerEmail; self.attendees = attendees
    }

    public var isCancelled: Bool { method == "CANCEL" }
    var json: String? { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } }
    init?(json: String?) {
        guard let json, let value = try? JSONDecoder().decode(Invite.self, from: Data(json.utf8)) else { return nil }
        self = value
    }
}

/// How a mailing list takes an unsubscribe request, from the List-Unsubscribe headers of its mail.
public struct Unsubscribe: Codable, Sendable, Hashable {
    /// The list's unsubscribe address on the web.
    public var url: String?
    /// The `mailto:` link the list takes requests at, as written (it may carry a subject and a body).
    public var mailto: String?
    /// The web address takes the request itself, without a page to click through (RFC 8058), and the mail's
    /// DKIM signature passed, which the standard asks for before sending one.
    public var oneClick: Bool

    public init(url: String? = nil, mailto: String? = nil, oneClick: Bool = false) {
        self.url = url; self.mailto = mailto; self.oneClick = oneClick
    }

    var json: String? { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } }
    init?(json: String?) {
        guard let json, let value = try? JSONDecoder().decode(Unsubscribe.self, from: Data(json.utf8)) else { return nil }
        self = value
    }
}

/// A conversation's way out of its mailing list, for the reading pane.
public struct UnsubscribeOffer: Sendable, Hashable {
    public var how: Unsubscribe
    public var address: String
    public var name: String
    /// When the owner unsubscribed from this sender, nil when not yet.
    public var doneAt: Int64?
}

/// One row of a thread list, with Claude's conclusion when there is one.
public struct ThreadRow: Codable, Sendable, Identifiable, Hashable, FetchableRecord {
    public var id: Int64
    public var accountId: Int64
    public var subject: String
    public var snippet: String
    public var participants: String
    public var lastDate: Int64
    public var messageCount: Int
    public var unreadCount: Int
    public var state: ThreadState?
    public var topic: String?
    public var category: MailCategory?
    public var trashed: Bool
    public var chip: String?
    public var gist: String?
    /// What a list shows: Claude's gist, or the subject while there is none.
    public var title: String { gist.flatMap { $0.isEmpty ? nil : $0 } ?? subject }
    /// JSON of `Proposal`; nil once acted on or when Claude proposed nothing.
    public var proposal: String?
    public var actedAt: Int64?
    /// Where the thread is in Claude's queue: "pending", "running", "failed"; "done" or nil when nothing is waiting.
    public var jobStatus: String?
    public var jobError: String?
    /// Out of its lists until this time.
    public var snoozedUntil: Int64?
    /// Why the conversation came back on its own: "woke" after a snooze, "noReply" when a reminder found no answer.
    public var note: String?
    /// Claude is about to read it, is reading it, or could not.
    public var isInQueue: Bool { jobStatus == "pending" || jobStatus == "running" || jobStatus == "failed" }
}

public struct MessageRow: Codable, Sendable, Identifiable, Hashable, FetchableRecord {
    public var id: Int64
    public var threadId: Int64
    public var date: Int64
    public var fromName: String
    public var fromAddr: String
    public var recipients: String
    public var subject: String
    public var flags: Int
    public var text: String?
    /// The message came as HTML; `Store.messageHTML` reads it when the message is drawn.
    public var hasHTML: Bool = false
    public var isSent: Bool { MessageFlags(rawValue: flags).contains(.sent) }
}

/// What Claude suggests doing with a thread. Never executed without the user's confirmation.
public struct Proposal: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case reply, calendar, archive, remind, none }
    public var kind: Kind
    /// Button text: says exactly what happens.
    public var label: String
    /// A few words for the list row.
    public var short: String?
    public var summary: String
    public var draft: String?
    public var why: String?
    /// Where the thread goes once the user confirms: `.them` when they then wait for an answer.
    public var after: ThreadState?
    /// For `.calendar`: the events to add, shown to the user before anything is written.
    public var events: [ProposedEvent]?
    public init(kind: Kind, label: String, short: String? = nil, summary: String, draft: String? = nil, why: String? = nil,
                after: ThreadState? = nil, events: [ProposedEvent]? = nil) {
        self.kind = kind; self.label = label; self.short = short; self.summary = summary; self.draft = draft; self.why = why; self.after = after
        self.events = events
    }

    enum CodingKeys: String, CodingKey { case kind, label, short, summary, draft, why, after, events }

    /// Cleans the texts on the way in, so results saved before the cleanup was added show right too.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        label = ModelText.clean(try c.decode(String.self, forKey: .label))
        short = try c.decodeIfPresent(String.self, forKey: .short).map(ModelText.clean)
        summary = ModelText.clean(try c.decode(String.self, forKey: .summary))
        draft = try c.decodeIfPresent(String.self, forKey: .draft).map(ModelText.clean)
        why = try c.decodeIfPresent(String.self, forKey: .why).map(ModelText.clean)
        after = try c.decodeIfPresent(ThreadState.self, forKey: .after)
        events = try c.decodeIfPresent([ProposedEvent].self, forKey: .events)
    }
}

/// Text fields written by a model. Once in a while a string field carries on with the rest of the JSON
/// object, like `…nežádá."\n,"topic":"Bristell"}`; everything from that point is cut.
public enum ModelText {
    public static func clean(_ text: String) -> String {
        // Single quotes too: Haiku once wrote the rest of the object into a topic as 'tone':'neutral'.
        guard let leak = text.range(of: #"["']\s*[,}]\s*["'][A-Za-z_]+["']\s*:"#, options: .regularExpression)
                ?? text.range(of: #"["']\s*\}[\s}\]]*$"#, options: .regularExpression) else { return text }
        return String(text[..<leak.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// UTF-8 text that was read as a one-byte charset, "DobrĂ˝ den" for "Dobrý den". Versions before 0.1 stored
/// some Gmail bodies like that. Each run of letters whose bytes in that charset form one UTF-8 letter becomes
/// that letter again; anything else stays, so text mixed with correct letters (from HTML entities, say) is fixed too.
public enum Mojibake {
    /// Lead bytes of two-byte UTF-8 letters as windows-1250, latin-2, windows-1252 and latin-1 show them.
    static let marks: Set<Unicode.Scalar> = ["Ă", "Ä", "Ĺ", "Â", "Ã", "Å"]
    static let charsets: [String.Encoding] = [.windowsCP1250, .isoLatin2, .windowsCP1252, .isoLatin1]

    /// Letters of the languages this mail is in. Between two repairs that leave as few marks, the one with more of
    /// these wins: latin-2 text repaired as windows-1250 gives "å" where "á" belongs.
    static let letters = Set("áčďéěíňóřšťúůýžäöüôľĺŕąćęłńśźżőűÁČĎÉĚÍŇÓŘŠŤÚŮÝŽÄÖÜÔĽĹŔĄĆĘŁŃŚŹŻŐŰß–—„“”‚‘’…•€".unicodeScalars)
    /// Bytes a windows charset leaves undefined; decoding turns them into control characters of the same value.
    static let undefined: [String.Encoding: Set<UInt32>] = [.windowsCP1250: [0x81, 0x83, 0x88, 0x90, 0x98], .windowsCP1252: [0x81, 0x8D, 0x8F, 0x90, 0x9D]]

    /// The repaired text, or nil when there is nothing to repair.
    public static func repair(_ text: String) -> String? {
        let before = markCount(text)
        guard before > 0 else { return nil }
        var best: (text: String, marks: Int, letters: Int)?
        for charset in charsets {
            let fixed = repair(text, as: charset)
            let left = markCount(fixed)
            let known = fixed.unicodeScalars.reduce(0) { $0 + (letters.contains($1) ? 1 : 0) }
            guard left < before else { continue }
            if let b = best, (b.marks, -b.letters) <= (left, -known) { continue }
            best = (fixed, left, known)
        }
        return best?.text
    }

    static func markCount(_ text: String) -> Int { text.unicodeScalars.reduce(0) { $0 + (marks.contains($1) ? 1 : 0) } }

    static func repair(_ text: String, as charset: String.Encoding) -> String {
        let scalars = Array(text.unicodeScalars)
        var bytes: [Unicode.Scalar: UInt8?] = [:]
        func byte(_ s: Unicode.Scalar) -> UInt8? {
            if s.isASCII { return UInt8(s.value) }
            // Control characters 0x80–0x9F come from the byte of the same value, in latin charsets and in the gaps
            // of windows ones; Foundation will not encode them back.
            if (0x80...0x9F).contains(s.value), undefined[charset].map({ $0.contains(s.value) }) ?? true { return UInt8(s.value) }
            if let known = bytes[s] { return known }
            let data = String(s).data(using: charset)
            let b: UInt8? = data?.count == 1 ? data?.first : nil
            bytes[s] = b
            return b
        }
        var out = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            if let lead = byte(scalars[i]), (0xC2...0xF4).contains(lead) {
                let n = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : 2
                if i + n <= scalars.count {
                    let run = (0..<n).compactMap { byte(scalars[i + $0]) }
                    if run.count == n, run.dropFirst().allSatisfy({ $0 & 0xC0 == 0x80 }),
                       let letter = String(bytes: run, encoding: .utf8), letter.unicodeScalars.count == 1 {
                        out.append(contentsOf: letter.unicodeScalars)
                        i += n
                        continue
                    }
                }
            }
            out.append(scalars[i])
            i += 1
        }
        return String(out)
    }
}

/// One event Claude read out of a conversation. Dates are local; nothing is written until the user confirms.
public struct ProposedEvent: Codable, Sendable, Hashable {
    public var title: String
    /// "2026-12-16"
    public var date: String
    /// "16:00", 24-hour.
    public var start: String
    public var durationMinutes: Int
    public var location: String
    /// One line about what it is for, kept in the event's notes.
    public var note: String
    /// True when the conversation does not give the time or the length and Claude chose it.
    public var guessed: Bool

    public init(title: String, date: String, start: String, durationMinutes: Int, location: String = "", note: String = "", guessed: Bool = false) {
        self.title = title; self.date = date; self.start = start; self.durationMinutes = durationMinutes
        self.location = location; self.note = note; self.guessed = guessed
    }

    /// Start and end as Unix seconds in the given calendar's time zone; nil when the date or time does not parse.
    public func interval(in calendar: Calendar = .current) -> (start: Int64, end: Int64)? {
        let d = date.split(separator: "-").compactMap { Int($0) }, t = start.split(separator: ":").compactMap { Int($0) }
        guard d.count == 3, t.count == 2, (0..<24).contains(t[0]), (0..<60).contains(t[1]),
              let begin = calendar.date(from: DateComponents(year: d[0], month: d[1], day: d[2], hour: t[0], minute: t[1])) else { return nil }
        let s = Int64(begin.timeIntervalSince1970)
        return (s, s + Int64(max(5, durationMinutes)) * 60)
    }
}

public struct TriageRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public var threadId: Int64
    public var state: ThreadState
    public var chip: String
    public var gist: String
    /// JSON array of strings.
    public var points: String
    public var proposal: String?
    public var topic: String?
    public var category: String?
    /// "friendly", "neutral", "urgent", "tense" or "negative".
    public var tone: String?
    public var model: String
    public var promptVersion: Int
    public var inputHash: String
    public var createdAt: Int64
    public var actedAt: Int64?
    public var inputTokens: Int
    public var outputTokens: Int
    public static let databaseTableName = "triage"

    public init(threadId: Int64, state: ThreadState, chip: String, gist: String, points: [String], proposal: Proposal?,
                topic: String?, category: MailCategory? = nil, tone: Tone? = nil, model: String, promptVersion: Int, inputHash: String, inputTokens: Int = 0, outputTokens: Int = 0) {
        self.threadId = threadId; self.state = state; self.chip = chip; self.gist = gist
        self.points = (try? String(data: JSONEncoder().encode(points), encoding: .utf8)) ?? "[]"
        self.proposal = proposal.flatMap { try? String(data: JSONEncoder().encode($0), encoding: .utf8) }
        self.topic = topic; self.category = category?.rawValue; self.tone = tone?.rawValue; self.model = model; self.promptVersion = promptVersion; self.inputHash = inputHash
        createdAt = Int64(Date().timeIntervalSince1970); self.inputTokens = inputTokens; self.outputTokens = outputTokens
    }
    public var pointList: [String] { (try? JSONDecoder().decode([String].self, from: Data(points.utf8))) ?? [] }
    public var proposalValue: Proposal? { proposal.flatMap { try? JSONDecoder().decode(Proposal.self, from: Data($0.utf8)) } }
}

public struct ThreadFilter: Sendable, Hashable {
    public var accountId: Int64?
    public var state: ThreadState?
    public var topic: String?
    /// Nil shows every kind except spam.
    public var category: MailCategory?
    /// True shows only the trash; false hides it.
    public var trashed: Bool
    /// Only threads waiting for Claude, being read, or failed.
    public var queue: Bool
    /// True shows only the snoozed conversations. Otherwise a list narrowed to a state, topic, folder or the queue
    /// leaves them out, and the unnarrowed one (all mail) keeps them.
    public var snoozed: Bool
    public init(accountId: Int64? = nil, state: ThreadState? = nil, topic: String? = nil, category: MailCategory? = nil, trashed: Bool = false,
                queue: Bool = false, snoozed: Bool = false) {
        self.accountId = accountId; self.state = state; self.topic = topic; self.category = category; self.trashed = trashed; self.queue = queue
        self.snoozed = snoozed
    }
}

/// Where a thread was before a change, so the change can be taken back.
public struct ThreadSnapshot: Sendable, Hashable, FetchableRecord, Decodable {
    public var id: Int64
    public var state: String?
    public var category: String?
    public var categoryByUser: Bool
    public var trashed: Bool
    public var inInbox: Bool
    public var snoozedUntil: Int64?
    public var note: String?
}

/// The owner corrected Claude's sorting of one thread.
public struct Feedback: Codable, Sendable, Hashable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var threadId: Int64?
    public var sender: String
    public var subject: String
    public var aiState: String?
    public var aiCategory: String?
    public var userState: String?
    public var userCategory: String?
    public var note: String
    public var createdAt: Int64
    public static let databaseTableName = "feedback"

    public init(threadId: Int64?, sender: String, subject: String, aiState: String?, aiCategory: String?, userState: String?, userCategory: String?, note: String = "") {
        self.threadId = threadId; self.sender = sender; self.subject = subject; self.aiState = aiState; self.aiCategory = aiCategory
        self.userState = userState; self.userCategory = userCategory; self.note = note; createdAt = Int64(Date().timeIntervalSince1970)
    }
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// Position in a thread list. Paging by position stays fast at any depth; OFFSET does not.
public struct ThreadCursor: Sendable, Hashable {
    public var lastDate: Int64
    public var id: Int64
    public init(lastDate: Int64, id: Int64) { self.lastDate = lastDate; self.id = id }
    public init(after row: ThreadRow) { lastDate = row.lastDate; id = row.id }
}

public struct Attendee: Codable, Sendable, Hashable {
    public var name: String
    public var email: String
    /// "pending", "accepted" or "declined".
    public var response: String
    public init(name: String, email: String = "", response: String = "pending") {
        self.name = name; self.email = email; self.response = response
    }
}

public struct CalendarEvent: Codable, Sendable, Identifiable, Hashable {
    public var id: Int64?
    public var accountId: Int64
    /// Set once the event exists at the provider.
    public var providerId: String?
    public var title: String
    public var start: Int64
    public var end: Int64
    public var location: String
    public var latitude: Double?
    public var longitude: Double?
    public var notes: String
    /// "" or "meet".
    public var video: String
    public var videoURL: String?
    /// "confirmed", or "tentative" for an invitation not answered yet.
    public var status: String
    public var attendees: [Attendee]
    /// The conversation the event was added from, when it came from Claude's proposal.
    public var threadId: Int64?
    /// What kind of entry Google says it is. Out of office, working location and birthdays are not meetings,
    /// so the week draws them differently and leaves them out of clashes and free time.
    public var kind: Kind
    /// A whole-day entry: `start` and `end` are local midnights, `end` exclusive.
    public var allDay: Bool
    /// The event's id shared by every calendar it is in; an invitation in the mail carries the same one.
    public var icalUID: String?
    /// The owner's answer to the invitation: "" when not invited, else "needsAction", "accepted", "tentative" or "declined".
    /// A declined event stays stored, so its invitation can show the answer, and is left out of the calendar.
    public var myResponse: String

    /// Google Calendar's `eventType`, with the working location split by where the owner works.
    public enum Kind: String, Codable, Sendable, Hashable {
        case event, focusTime, outOfOffice, workingHome, workingOffice, workingElsewhere, birthday, fromGmail

        public var isWorkingLocation: Bool { self == .workingHome || self == .workingOffice || self == .workingElsewhere }
        /// Something the owner attends or blocks time for, as opposed to a status or a reminder.
        public var takesTime: Bool { self == .event || self == .fromGmail || self == .focusTime }
    }

    public init(id: Int64? = nil, accountId: Int64, providerId: String? = nil, title: String, start: Int64, end: Int64, location: String = "",
                latitude: Double? = nil, longitude: Double? = nil, notes: String = "", video: String = "",
                videoURL: String? = nil, status: String = "confirmed", attendees: [Attendee] = [], threadId: Int64? = nil,
                kind: Kind = .event, allDay: Bool = false, icalUID: String? = nil, myResponse: String = "") {
        self.icalUID = icalUID; self.myResponse = myResponse
        self.id = id; self.accountId = accountId; self.providerId = providerId; self.title = title; self.start = start; self.end = end
        self.location = location; self.latitude = latitude; self.longitude = longitude; self.notes = notes
        self.video = video; self.videoURL = videoURL; self.status = status; self.attendees = attendees; self.threadId = threadId
        self.kind = kind; self.allDay = allDay
    }
}

/// Someone the user has received mail from.
public struct Contact: Codable, Sendable, Hashable, FetchableRecord {
    public var name: String
    public var email: String
    public var messages: Int
    public init(name: String, email: String, messages: Int = 0) { self.name = name; self.email = email; self.messages = messages }
}

/// A message being written, or one waiting to be sent.
public struct Draft: Codable, Sendable, Identifiable, Hashable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var accountId: Int64
    /// Addresses separated by commas.
    public var recipients: String
    public var cc: String
    public var subject: String
    public var body: String
    public var replyToThreadId: Int64?
    /// "draft" while being written, "queued" once the user pressed send.
    public var state: String
    public var updatedAt: Int64
    /// Days after sending when the conversation comes back if nobody answered; nil for no reminder.
    public var remindDays: Int?
    public static let databaseTableName = "draft"

    public init(accountId: Int64, recipients: String = "", cc: String = "", subject: String = "", body: String = "", replyToThreadId: Int64? = nil) {
        self.accountId = accountId; self.recipients = recipients; self.cc = cc; self.subject = subject; self.body = body
        self.replyToThreadId = replyToThreadId; state = "draft"; updatedAt = Int64(Date().timeIntervalSince1970)
    }
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
    /// Nothing typed yet: not worth keeping.
    public var isBlank: Bool { recipients.isEmpty && cc.isEmpty && subject.isEmpty }
}

/// Everything the local data says about one person, for the contact panel.
public struct ContactProfile: Sendable, Hashable {
    public var name: String
    public var email: String
    /// Messages from them.
    public var received: Int
    /// The owner's messages in conversations with them.
    public var sent: Int
    public var first: Int64?
    public var last: Int64?
    public var accountIds: [Int64]
    /// Their conversations that wait for the owner or for them, newest first.
    public var open: [ThreadRow]
    public var topics: [String]
    /// Events they are invited to, upcoming first, then the latest past one.
    public var events: [CalendarEvent]
    public var note: ContactNote?
    public var stats: ContactStats = .init()
}

/// How the owner and one person write to each other, worked out from the mail itself.
public struct ContactStats: Sendable, Hashable {
    /// Messages both ways in each of the last 12 months, oldest first; the last one is this month.
    public var monthly: [Int] = Array(repeating: 0, count: 12)
    /// Median seconds until they answer the owner, and until the owner answers them.
    public var theirReply: Int?
    public var yourReply: Int?
    public var startedByThem = 0
    public var startedByYou = 0
    /// 1 = Monday … 7 = Sunday; hour 0–23. Of their messages.
    public var usualWeekday: Int?
    public var usualHour: Int?
    public var lastFromThem: Int64?
    public var lastFromYou: Int64?
    public var phone: String?
    public var formality = Formality.Reading()
    /// Tones of their latest conversations, oldest first.
    public var tones: [Tone] = []
    /// Their mail domain, unless it is a free mailbox.
    public var domain: String?
    public var colleagues: [Contact] = []
    public init() {}
}

public struct ContactNote: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public var address: String
    public var summary: String
    /// JSON array of strings.
    public var facts: String
    /// How many of their messages the note was written from; more mail since means it is out of date.
    public var messageCount: Int
    public var model: String
    public var createdAt: Int64
    public var company: String
    public var role: String
    /// "ty", "vy", "mixed" or "" when unknown.
    public var formality: String
    /// "good", "neutral", "strained", "bad" or "".
    public var sentiment: String
    public var sentimentNote: String
    public static let databaseTableName = "contact_note"
    public init(address: String, summary: String, facts: [String], messageCount: Int, model: String,
                company: String = "", role: String = "", formality: String = "", sentiment: String = "", sentimentNote: String = "") {
        self.address = address.lowercased(); self.summary = summary
        self.facts = (try? String(data: JSONEncoder().encode(facts), encoding: .utf8)) ?? "[]"
        self.messageCount = messageCount; self.model = model; createdAt = Int64(Date().timeIntervalSince1970)
        self.company = company; self.role = role; self.formality = formality; self.sentiment = sentiment; self.sentimentNote = sentimentNote
    }
    public var factList: [String] { (try? JSONDecoder().decode([String].self, from: Data(facts.utf8))) ?? [] }
}

/// One message as material for a summary about a person.
public struct PersonMessage: Sendable, Hashable, FetchableRecord, Decodable {
    public var date: Int64
    public var fromName: String
    public var fromAddr: String
    public var subject: String
    public var flags: Int
    public var text: String?
    public var isSent: Bool { MessageFlags(rawValue: flags).contains(.sent) }
    public init(date: Int64, fromName: String, fromAddr: String, subject: String, flags: Int, text: String?) {
        self.date = date; self.fromName = fromName; self.fromAddr = fromAddr; self.subject = subject; self.flags = flags; self.text = text
    }
}
