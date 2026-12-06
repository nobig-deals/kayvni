import Foundation

/// What is worth a question before a message leaves: no subject, or words about an attachment in a message
/// that carries none (the app sends text only).
public enum SendCheck: Sendable, Equatable {
    case noSubject
    /// The word or file name that speaks of an attachment, as the owner wrote it.
    case attachment(String)

    public static func problems(subject: String, body: String, signature: String = "") -> [SendCheck] {
        var out: [SendCheck] = []
        if subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.noSubject) }
        if let word = attachmentWord(in: ownText(body, signature: signature)) { out.append(.attachment(word)) }
        return out
    }

    /// What the owner typed: without the quoted message under it and without the signature.
    static func ownText(_ body: String, signature: String) -> String {
        var lines: [Substring] = []
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // The line that introduces the quote ("Dne … napsal(a):", "On … wrote:") ends the owner's part.
            if trimmed.hasSuffix("napsal(a):") || trimmed.hasSuffix("wrote:") { break }
            if trimmed.hasPrefix(">") { continue }
            lines.append(line)
        }
        var text = lines.joined(separator: "\n")
        let sign = signature.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sign.isEmpty, let range = text.range(of: sign, options: .backwards) { text.removeSubrange(range) }
        return text
    }

    private static let words = try! NSRegularExpression(
        pattern: #"\b(v\s+příloze|příloh\w*|přikládám\w*|přiložen\w*|přiložil\w*|attach\w*|enclosed)\b|\b[\w-]+\.(pdf|docx?|xlsx?|pptx?|zip|csv|png|jpe?g)\b"#,
        options: [.caseInsensitive])

    static func attachmentWord(in text: String) -> String? {
        guard let match = words.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }
}
