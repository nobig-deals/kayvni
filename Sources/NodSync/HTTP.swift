import Foundation

/// The network as the sync code sees it, so tests can answer from a script.
public protocol HTTPSession: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTP: HTTPSession {
    public init() {}
    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GoogleError.badResponse("odpověď není HTTP") }
        return (data, http)
    }
}

public enum GoogleError: Error, Equatable, LocalizedError {
    /// The API answered with an error status.
    case http(status: Int, message: String)
    /// Sign-in failed, was cancelled, or Google no longer accepts the saved sign-in.
    case auth(String)
    case badResponse(String)
    /// Gmail no longer has changes that old; the mailbox is read again.
    case historyExpired
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .http(let status, let message): "Google odpověděl chybou \(status): \(message)"
        case .auth(let text): text
        case .badResponse(let text): "Nečekaná odpověď od Googlu: \(text)"
        case .historyExpired: "Gmail už nemá tak staré změny."
        case .cancelled: "Přihlášení bylo zrušeno."
        }
    }

    /// The Gmail or Calendar API is off in the project of the OAuth client.
    public var isAPIDisabled: Bool {
        guard case .http(403, let message) = self else { return false }
        return message.contains("has not been used in project") || message.contains("it is disabled") || message.contains("SERVICE_DISABLED")
    }
}

enum Form {
    static let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    static func encode(_ pairs: [(String, String)]) -> Data {
        Data(pairs.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
    }
}

enum Base64URL {
    static func decode(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension Array {
    func chunked(_ size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: size).map { self[$0..<Swift.min($0 + size, count)] }
    }
}
