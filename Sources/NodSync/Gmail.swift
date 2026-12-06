import Foundation
import NodCore

/// The Gmail REST calls the app uses.
public struct GmailAPI: Sendable {
    public let session: GoogleSession
    public init(session: GoogleSession) { self.session = session }

    static let base = "https://gmail.googleapis.com/gmail/v1/users/me/"

    func url(_ path: String, _ query: [(String, String)] = []) -> URL {
        var c = URLComponents(string: Self.base + path)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        return c.url!
    }

    public struct Profile: Decodable, Sendable { public var emailAddress: String; public var historyId: String }

    // Each call first waits for its Gmail quota units (developers.google.com/workspace/gmail/api/reference/quota).
    public func profile() async throws -> Profile {
        await session.spend(1)
        return try await session.json(Profile.self, url("profile"))
    }

    /// One page of message ids matching a Gmail search, newest first. Spam and trash are left out.
    public func messageIds(query: String, pageToken: String?) async throws -> (ids: [String], next: String?) {
        struct Page: Decodable { struct Ref: Decodable { var id: String }; var messages: [Ref]?; var nextPageToken: String? }
        var q = [("q", query), ("maxResults", "500")]
        if let pageToken { q.append(("pageToken", pageToken)) }
        await session.spend(5)
        let page = try await session.json(Page.self, url("messages", q))
        return ((page.messages ?? []).map(\.id), page.nextPageToken)
    }

    /// The full message, or nil when it no longer exists. An invitation's calendar part, which Gmail hands over
    /// as an attachment, is fetched and put in its place, so the message reads the same as one that has it inline.
    public func message(_ id: String) async throws -> GmailMessage? {
        await session.spend(60)
        do {
            var message = try await session.json(GmailMessage.self, url("messages/\(id)", [("format", "full")]))
            if let attachment = message.payload?.missingCalendar, let data = try? await self.attachment(messageId: id, attachment) {
                message.payload?.fillCalendar(data)
            }
            return message
        }
        catch GoogleError.http(let status, _) where status == 404 { return nil }
    }

    /// An attachment's content, base64url as Gmail sends it.
    func attachment(messageId: String, _ attachmentId: String) async throws -> String {
        struct Attachment: Decodable { var data: String }
        await session.spend(5)
        return try await session.json(Attachment.self, url("messages/\(messageId)/attachments/\(attachmentId)")).data
    }

    public struct HistoryPage: Decodable, Sendable {
        public struct Item: Decodable, Sendable { public struct Ref: Decodable, Sendable { public var id: String }; public var message: Ref }
        public struct Record: Decodable, Sendable {
            public var messagesAdded: [Item]?
            public var labelsAdded: [Item]?
            public var labelsRemoved: [Item]?
        }
        public var history: [Record]?
        public var nextPageToken: String?
        public var historyId: String?
    }

    /// Changes since a history id. Throws `historyExpired` when Gmail no longer keeps them.
    public func history(since historyId: String, pageToken: String?) async throws -> HistoryPage {
        var q = [("startHistoryId", historyId), ("maxResults", "500")]
        if let pageToken { q.append(("pageToken", pageToken)) }
        await session.spend(2)
        do { return try await session.json(HistoryPage.self, url("history", q)) }
        catch GoogleError.http(let status, _) where status == 404 { throw GoogleError.historyExpired }
    }

    public func modifyThread(_ id: String, add: [String] = [], remove: [String] = []) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["addLabelIds": add, "removeLabelIds": remove])
        await session.spend(10)
        _ = try await session.data("POST", url("threads/\(id)/modify"), body: body)
    }

    public func trashThread(_ id: String) async throws {
        await session.spend(20)
        _ = try await session.data("POST", url("threads/\(id)/trash"))
    }
    public func untrashThread(_ id: String) async throws {
        await session.spend(10)
        _ = try await session.data("POST", url("threads/\(id)/untrash"))
    }

    public struct Sent: Decodable, Sendable { public var id: String; public var threadId: String }

    /// Sends a message built by `MailComposer`; returns Gmail's ids of the sent message and of its conversation.
    @discardableResult
    public func send(raw: String, threadId: String?) async throws -> Sent {
        var object: [String: Any] = ["raw": raw]
        if let threadId { object["threadId"] = threadId }
        await session.spend(100)
        return try await session.json(Sent.self, url("messages/send"), method: "POST", body: try JSONSerialization.data(withJSONObject: object))
    }

    public struct SendAs: Decodable, Sendable {
        public var sendAsEmail: String
        public var displayName: String?
        public var signature: String?
        public var isPrimary: Bool?
        public var isDefault: Bool?
    }

    /// Addresses the account sends as, with their Gmail signatures (HTML).
    public func sendAs() async throws -> [SendAs] {
        struct List: Decodable { var sendAs: [SendAs]? }
        await session.spend(1)
        return try await session.json(List.self, url("settings/sendAs")).sendAs ?? []
    }
}

/// A message as `messages.get?format=full` returns it.
public struct GmailMessage: Decodable, Sendable {
    public struct Header: Decodable, Sendable { public var name: String; public var value: String }
    public struct Body: Decodable, Sendable { public var size: Int?; public var data: String?; public var attachmentId: String? }
    public struct Part: Decodable, Sendable {
        public var mimeType: String?
        public var filename: String?
        public var headers: [Header]?
        public var body: Body?
        public var parts: [Part]?

        var isCalendar: Bool { ["text/calendar", "application/ics"].contains((mimeType ?? "").lowercased()) }

        /// The attachment id of the first calendar part, when no calendar part came with its content.
        var missingCalendar: String? {
            var found: String?
            func look(_ part: Part) -> Bool {   // true: a calendar part with content exists, nothing is missing
                if part.isCalendar {
                    if part.body?.data != nil { return true }
                    if found == nil { found = part.body?.attachmentId }
                }
                return part.parts?.contains(where: look) ?? false
            }
            return look(self) ? nil : found
        }

        /// Puts the fetched content into the first calendar part that lacks it.
        @discardableResult
        mutating func fillCalendar(_ data: String) -> Bool {
            if isCalendar, body?.data == nil, body?.attachmentId != nil { body?.data = data; return true }
            guard var children = parts else { return false }
            for i in children.indices {
                if children[i].fillCalendar(data) { parts = children; return true }
            }
            return false
        }
    }
    public var id: String
    public var threadId: String
    public var labelIds: [String]?
    public var snippet: String?
    public var internalDate: String?
    public var sizeEstimate: Int?
    public var payload: Part?

    public var labels: Set<String> { Set(labelIds ?? []) }
    public func header(_ name: String) -> String? {
        payload?.headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

public enum GmailMapper {
    /// Turns a Gmail message into what the store ingests. Nil for messages in Spam or Trash, which sync handles separately.
    public static func incoming(_ m: GmailMessage, accountId: Int64, ownAddress: String) -> IncomingMessage? {
        let labels = m.labels
        if labels.contains("SPAM") || labels.contains("TRASH") { return nil }
        let from = Address.parse(MIMEWords.decode(m.header("From") ?? ""))
        var flags: MessageFlags = []
        if labels.contains("UNREAD") { flags.insert(.unread) }
        if labels.contains("STARRED") { flags.insert(.flagged) }
        if labels.contains("DRAFT") { flags.insert(.draft) }
        if labels.contains("SENT") || from.address.caseInsensitiveCompare(ownAddress) == .orderedSame { flags.insert(.sent) }
        let content = m.payload.map(Content.init) ?? Content()
        if content.hasAttachment { flags.insert(.attachment) }
        let recipients = ["To", "Cc"].compactMap { m.header($0) }.map(MIMEWords.decode).filter { !$0.isEmpty }
        let text = content.plain ?? content.html.map(HTMLText.plain) ?? ""
        let hint: MailCategory? = labels.contains("CATEGORY_PROMOTIONS") ? .newsletter : labels.contains("CATEGORY_SOCIAL") ? .notification : nil
        let unsubscribe = flags.contains(.sent) ? nil : ListUnsubscribe.parse(
            header: m.header("List-Unsubscribe"), post: m.header("List-Unsubscribe-Post"), authentication: m.header("Authentication-Results"))
        return IncomingMessage(
            accountId: accountId, providerId: m.id, providerThreadId: m.threadId,
            messageIdHeader: m.header("Message-ID") ?? m.header("Message-Id"),
            date: (Int64(m.internalDate ?? "") ?? 0) / 1000,
            fromName: from.name, fromAddr: from.address, recipients: recipients,
            subject: MIMEWords.decode(m.header("Subject") ?? ""),
            snippet: HTMLText.entities(m.snippet ?? ""), bodyText: text,
            bodyHTML: content.html.map { Data($0.utf8) }, flags: flags, size: m.sizeEstimate ?? 0,
            inInbox: labels.contains("INBOX"), hint: hint, unsubscribe: unsubscribe,
            invite: flags.contains(.sent) ? nil : content.calendar.flatMap { ICS.invite($0) })
    }

    /// The readable parts of a MIME tree: first plain text, first HTML, and whether files are attached.
    struct Content {
        var plain: String?
        var html: String?
        /// The first text/calendar part: what an invitation is made of.
        var calendar: String?
        var hasAttachment = false

        init() {}
        init(_ part: GmailMessage.Part) { walk(part) }

        private mutating func walk(_ part: GmailMessage.Part) {
            let type = (part.mimeType ?? "").lowercased()
            // An invitation's calendar part is read whether it sits inline or as a small attached file.
            if part.isCalendar, calendar == nil, let data = part.body?.data.flatMap(Base64URL.decode) {
                calendar = Self.string(data, charset: Self.charset(part.headers?.first { $0.name.lowercased() == "content-type" }?.value))
            }
            if let name = part.filename, !name.isEmpty { hasAttachment = true; return }
            if let children = part.parts, !children.isEmpty { children.forEach { walk($0) }; return }
            guard let data = part.body?.data.flatMap(Base64URL.decode) else { return }
            let charset = Self.charset(part.headers?.first { $0.name.lowercased() == "content-type" }?.value)
            let text = Self.string(data, charset: charset)
            if type == "text/plain", plain == nil { plain = text }
            if type == "text/html", html == nil { html = text }
        }

        static func charset(_ contentType: String?) -> String? {
            guard let contentType, let range = contentType.range(of: "charset=", options: .caseInsensitive) else { return nil }
            return contentType[range.upperBound...].split(separator: ";").first.map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased()
            }
        }

        /// Valid UTF-8 is read as UTF-8 whatever the header says: parts can arrive already re-encoded while the
        /// header still names windows-1250, and reading them by the header turned "Dobrý" into "DobrĂ˝".
        /// Real windows-1250 or latin-2 text with accented letters is not valid UTF-8, so it still goes by its charset.
        static func string(_ data: Data, charset: String?) -> String {
            if let s = String(data: data, encoding: .utf8) { return s }
            if let charset, charset != "utf-8", charset != "us-ascii" {
                let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
                if cf != kCFStringEncodingInvalidId,
                   let s = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) { return s }
            }
            return String(decoding: data, as: UTF8.self)
        }
    }
}

/// Reads the List-Unsubscribe headers of a message (RFC 2369 and RFC 8058).
public enum ListUnsubscribe {
    /// `header` is List-Unsubscribe ("<https://…>, <mailto:…>"), `post` is List-Unsubscribe-Post and
    /// `authentication` the receiving server's Authentication-Results. Nil when the header names no usable way.
    public static func parse(header: String?, post: String?, authentication: String?) -> Unsubscribe? {
        guard let header else { return nil }
        var url: String?, mailto: String?
        for part in header.split(separator: "<", omittingEmptySubsequences: false).dropFirst() {
            guard let end = part.firstIndex(of: ">") else { continue }
            let link = part[..<end].filter { !$0.isWhitespace }
            let lower = link.lowercased()
            if lower.hasPrefix("https://") || lower.hasPrefix("http://") { if url == nil, URL(string: link) != nil { url = link } }
            else if lower.hasPrefix("mailto:"), link.contains("@") { if mailto == nil { mailto = link } }
        }
        guard url != nil || mailto != nil else { return nil }
        // One click only over https, when the list asks for it, and when the mail's signature passed.
        let asked = post?.lowercased().replacingOccurrences(of: " ", with: "").contains("list-unsubscribe=one-click") == true
        let signed = authentication?.lowercased().contains("dkim=pass") == true
        return Unsubscribe(url: url, mailto: mailto, oneClick: asked && signed && url?.lowercased().hasPrefix("https://") == true)
    }

    /// A `mailto:` link as the message to send: where to, and the subject and text the list asked for.
    public static func mail(_ mailto: String) -> (to: String, subject: String, body: String)? {
        guard let parts = URLComponents(string: mailto), parts.scheme?.lowercased() == "mailto" else { return nil }
        let to = (parts.path.removingPercentEncoding ?? parts.path).trimmingCharacters(in: .whitespaces)
        guard to.contains("@") else { return nil }
        func item(_ name: String) -> String? { parts.queryItems?.first { $0.name.lowercased() == name }?.value }
        return (to, item("subject") ?? "unsubscribe", item("body") ?? "unsubscribe")
    }
}

/// "Radka Lípová <radka@example.com>" split into its name and address.
public enum Address {
    public static func parse(_ text: String) -> (name: String, address: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let open = t.lastIndex(of: "<"), let close = t.lastIndex(of: ">"), open < close {
            let name = t[..<open].trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).replacingOccurrences(of: "\\\"", with: "\"")
            return (name, String(t[t.index(after: open)..<close]).trimmingCharacters(in: .whitespaces))
        }
        return ("", t)
    }

    /// Splits a recipient list on commas that are not inside quotes or angle brackets.
    public static func list(_ text: String) -> [String] {
        var out: [String] = [], current = "", quoted = false, angle = false
        for ch in text {
            switch ch {
            case "\"": quoted.toggle(); current.append(ch)
            case "<": angle = true; current.append(ch)
            case ">": angle = false; current.append(ch)
            case "," where !quoted && !angle, ";" where !quoted && !angle:
                if !current.trimmingCharacters(in: .whitespaces).isEmpty { out.append(current.trimmingCharacters(in: .whitespaces)) }
                current = ""
            default: current.append(ch)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { out.append(current.trimmingCharacters(in: .whitespaces)) }
        return out
    }
}

/// RFC 2047 encoded words, "=?UTF-8?B?...?=" and "=?iso-8859-2?Q?...?=", in headers.
public enum MIMEWords {
    public static func decode(_ text: String) -> String {
        guard text.contains("=?") else { return text }
        let pattern = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#)
        // Whitespace between two encoded words is not part of the text.
        let joined = text.replacingOccurrences(of: #"\?=\s+=\?"#, with: "?==?", options: .regularExpression)
        var out = "", last = joined.startIndex
        for match in pattern.matches(in: joined, range: NSRange(joined.startIndex..., in: joined)) {
            guard let whole = Range(match.range, in: joined), let cs = Range(match.range(at: 1), in: joined),
                  let enc = Range(match.range(at: 2), in: joined), let payload = Range(match.range(at: 3), in: joined) else { continue }
            out += joined[last..<whole.lowerBound]
            let charset = String(joined[cs]).lowercased()
            let data: Data?
            if joined[enc].lowercased() == "b" {
                data = Data(base64Encoded: String(joined[payload]))
            } else {
                data = quotedPrintable(String(joined[payload]).replacingOccurrences(of: "_", with: " "))
            }
            out += data.map { GmailMapper.Content.string($0, charset: charset) } ?? String(joined[whole])
            last = whole.upperBound
        }
        out += joined[last...]
        return out
    }

    static func quotedPrintable(_ s: String) -> Data {
        var bytes: [UInt8] = []
        let u = Array(s.utf8)
        var i = 0
        while i < u.count {
            if u[i] == UInt8(ascii: "="), i + 2 < u.count, let v = UInt8(String(bytes: u[(i + 1)...(i + 2)], encoding: .ascii) ?? "", radix: 16) {
                bytes.append(v); i += 3
            } else { bytes.append(u[i]); i += 1 }
        }
        return Data(bytes)
    }

    /// Encodes a header value when it is not plain ASCII.
    public static func encode(_ text: String) -> String {
        guard !text.allSatisfy(\.isASCII) else { return text }
        return "=?UTF-8?B?\(Data(text.utf8).base64EncodedString())?="
    }
}

/// Mail in HTML made readable as text: blocks become lines, tags and styles go, entities are decoded.
public enum HTMLText {
    public static func plain(_ html: String) -> String {
        var s = html
        for tag in ["style", "script", "head", "title"] {
            s = s.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</(p|div|tr|li|h[1-6]|blockquote|table)>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<li[^>]*>", with: "• ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = entities(s)
        s = s.replacingOccurrences(of: "[ \t\u{00A0}]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The mail's HTML as a page to draw. Whatever doctype it brought is replaced by the plain one, so every mail
    /// is laid out by the same rules (as in webmail, where it sits inside a standards page) and its height can be measured.
    public static func document(_ html: String) -> String {
        "<!doctype html>" + html.replacingOccurrences(of: "^\\s*(<\\?xml[^>]*>\\s*)?<!doctype[^>]*>", with: "", options: [.regularExpression, .caseInsensitive])
    }

    public static func entities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var s = text
        let named = ["&nbsp;": "\u{00A0}", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&#39;": "'",
                     "&ndash;": "–", "&mdash;": "—", "&hellip;": "…", "&bdquo;": "„", "&ldquo;": "“", "&rdquo;": "”", "&euro;": "€", "&copy;": "©"]
        for (k, v) in named { s = s.replacingOccurrences(of: k, with: v) }
        let numeric = try! NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);")
        var out = "", last = s.startIndex
        for m in numeric.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let whole = Range(m.range, in: s), let hex = Range(m.range(at: 1), in: s), let num = Range(m.range(at: 2), in: s) else { continue }
            out += s[last..<whole.lowerBound]
            if let v = UInt32(s[num], radix: s[hex].isEmpty ? 10 : 16), let scalar = Unicode.Scalar(v) { out.append(Character(scalar)) }
            last = whole.upperBound
        }
        out += s[last...]
        return out
    }
}

/// Builds a plain-text message for `messages.send`.
public struct MailComposer: Sendable {
    public var fromName: String
    public var fromAddress: String
    public var to: [String]
    public var cc: [String] = []
    public var subject: String
    public var body: String
    /// Message-ID being answered, and the thread's earlier ids, so the reply lands in the same conversation everywhere.
    public var inReplyTo: String?
    public var references: [String] = []

    public init(fromName: String, fromAddress: String, to: [String], cc: [String] = [], subject: String, body: String,
                inReplyTo: String? = nil, references: [String] = []) {
        self.fromName = fromName; self.fromAddress = fromAddress; self.to = to; self.cc = cc; self.subject = subject
        self.body = body; self.inReplyTo = inReplyTo; self.references = references
    }

    static func header(_ address: String) -> String {
        let (name, addr) = Address.parse(address)
        return name.isEmpty ? addr : "\(MIMEWords.encode(name)) <\(addr)>"
    }

    /// The RFC 5322 message.
    public var message: String {
        var lines = [
            "From: \(Self.header(fromName.isEmpty ? fromAddress : "\(fromName) <\(fromAddress)>"))",
            "To: \(to.map(Self.header).joined(separator: ", "))",
        ]
        if !cc.isEmpty { lines.append("Cc: \(cc.map(Self.header).joined(separator: ", "))") }
        lines.append("Subject: \(MIMEWords.encode(subject))")
        if let inReplyTo { lines.append("In-Reply-To: \(inReplyTo)") }
        if !references.isEmpty { lines.append("References: \(references.joined(separator: " "))") }
        lines += ["MIME-Version: 1.0", "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64", ""]
        let encoded = Data(body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n").utf8)
            .base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return lines.joined(separator: "\r\n") + "\r\n" + encoded + "\r\n"
    }

    /// `message` in the base64url form Gmail's `raw` field takes.
    public var raw: String { Base64URL.encode(Data(message.utf8)) }
}
