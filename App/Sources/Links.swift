import Foundation
import SwiftUI

/// Mail is shown as plain text; this makes the web addresses and e-mail addresses in it clickable.
@MainActor enum Links {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let cache: NSCache<NSString, Holder> = { let c = NSCache<NSString, Holder>(); c.countLimit = 200; return c }()
    private final class Holder { let text: AttributedString; init(_ text: AttributedString) { self.text = text } }

    /// The text with every address it contains turned into a link. A web address opens in the browser; what an
    /// e-mail address does is up to the view (the mail starts a new message).
    static func attributed(_ text: String) -> AttributedString {
        if let hit = cache.object(forKey: text as NSString) { return hit.text }
        var out = AttributedString(text)
        let whole = NSRange(text.startIndex..., in: text)
        for match in detector?.matches(in: text, range: whole) ?? [] {
            guard let url = match.url, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme),
                  let range = Range(match.range, in: text), let lower = AttributedString.Index(range.lowerBound, within: out),
                  let upper = AttributedString.Index(range.upperBound, within: out) else { continue }
            out[lower..<upper].link = url
            out[lower..<upper].underlineStyle = .single
        }
        cache.setObject(Holder(out), forKey: text as NSString)
        return out
    }
}
