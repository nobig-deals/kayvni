import Foundation
import NodCore

/// A JSON value, used for the output schema sent to the API.
public enum JSONValue: Codable, Sendable, Hashable, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral,
                       ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    case string(String), bool(Bool), number(Double), array([JSONValue]), object([String: JSONValue]), null

    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(uniqueKeysWithValues: elements)) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}

/// Body of `POST /v1/messages`, limited to what this app sends.
public struct MessagesRequest: Encodable, Sendable {
    public struct SystemBlock: Encodable, Sendable {
        public var type = "text"
        public var text: String
        public var cacheControl: CacheControl?
        enum CodingKeys: String, CodingKey { case type, text, cacheControl = "cache_control" }
        public init(_ text: String, cached: Bool = false) { self.text = text; cacheControl = cached ? CacheControl() : nil }
    }
    public struct CacheControl: Encodable, Sendable { public var type = "ephemeral" }
    public struct Turn: Encodable, Sendable {
        public var role: String
        public var content: String
        public init(role: String, content: String) { self.role = role; self.content = content }
    }
    public struct OutputConfig: Encodable, Sendable {
        public struct Format: Encodable, Sendable { public var type = "json_schema"; public var schema: JSONValue }
        public var effort: String?
        public var format: Format?
    }

    public var model: String
    public var maxTokens: Int
    public var system: [SystemBlock]
    public var messages: [Turn]
    public var outputConfig: OutputConfig?
    /// "default" lets the API re-run a declined request on another model. Needs the fallback beta header.
    public var fallbacks: String?

    enum CodingKeys: String, CodingKey {
        case model, maxTokens = "max_tokens", system, messages, outputConfig = "output_config", fallbacks
    }

    public init(model: String, maxTokens: Int, system: [SystemBlock], messages: [Turn], effort: String? = nil, schema: JSONValue? = nil) {
        self.model = model; self.maxTokens = maxTokens; self.system = system; self.messages = messages
        if effort != nil || schema != nil {
            outputConfig = OutputConfig(effort: effort, format: schema.map { .init(schema: $0) })
        }
        fallbacks = ClaudeClient.modelsWithServerFallback.contains(model) ? "default" : nil
    }
}

public struct MessagesResponse: Decodable, Sendable {
    public struct Block: Decodable, Sendable { public var type: String; public var text: String? }
    public struct Usage: Decodable, Sendable {
        public var inputTokens: Int
        public var outputTokens: Int
        public var cacheCreationInputTokens: Int?
        public var cacheReadInputTokens: Int?
        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens", outputTokens = "output_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens", cacheReadInputTokens = "cache_read_input_tokens"
        }
    }
    public var id: String
    public var model: String
    public var content: [Block]
    public var stopReason: String?
    public var usage: Usage
    enum CodingKeys: String, CodingKey { case id, model, content, stopReason = "stop_reason", usage }

    /// Text of the answer, without thinking or fallback blocks.
    public var text: String { content.filter { $0.type == "text" }.compactMap(\.text).joined() }
}

public enum ClaudeError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The API answered with an error status.
    case http(status: Int, type: String, message: String, retryAfter: TimeInterval?)
    /// The model declined to answer.
    case refusal
    /// The answer hit `max_tokens` before it was complete.
    case truncated
    /// The answer did not match the schema.
    case badOutput(String)
    case transport(String)

    public var isRetryable: Bool {
        switch self {
        case .http(let status, _, _, _): status == 408 || status == 409 || status == 429 || status >= 500
        case .transport: true
        case .refusal, .truncated, .badOutput: false
        }
    }
    public var retryAfter: TimeInterval? { if case .http(_, _, _, let r) = self { r } else { nil } }

    public var description: String {
        switch self {
        case .http(let status, let type, let message, _): "Claude API \(status) \(type): \(message)"
        case .refusal: "Claude declined to answer"
        case .truncated: "The answer was cut off at max_tokens"
        case .badOutput(let why): "Unexpected answer: \(why)"
        case .transport(let why): "Network error: \(why)"
        }
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClaudeError.transport("not an HTTP response") }
        return (data, http)
    }
}

/// Calls the Claude Messages API over plain HTTPS (there is no official Swift SDK).
public struct ClaudeClient: Sendable {
    public static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Models where a declined request can be re-run on another model by the API itself.
    static let modelsWithServerFallback: Set<String> = ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"]

    public var apiKey: String
    public var baseURL = URL(string: "https://api.anthropic.com")!
    public var transport: any HTTPTransport = URLSessionTransport()
    /// Retries after the first attempt, for rate limits, overload and network errors.
    public var maxRetries = 3
    public var sleep: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    /// What the calls are for, written next to their usage: "triage", "person" or "event".
    public var purpose = "triage"
    /// Called for every answered request, also for a refusal or a cut-off answer, since those are billed too.
    public var onUsage: (@Sendable (UsageEvent) -> Void)?

    public init(apiKey: String) { self.apiKey = apiKey }

    public func send(_ body: MessagesRequest) async throws -> MessagesResponse {
        var request = URLRequest(url: baseURL.appending(path: "v1/messages"))
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if body.fallbacks != nil { request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]   // stable bytes keep the prompt cache valid
        request.httpBody = try encoder.encode(body)

        var attempt = 0
        while true {
            do {
                return try await once(request)
            } catch let error as ClaudeError where error.isRetryable && attempt < maxRetries {
                await sleep(error.retryAfter ?? pow(2, Double(attempt)))
                attempt += 1
            }
        }
    }

    private func once(_ request: URLRequest) async throws -> MessagesResponse {
        let data: Data, http: HTTPURLResponse
        do { (data, http) = try await transport.send(request) }
        catch let error as ClaudeError { throw error }
        catch { throw ClaudeError.transport(error.localizedDescription) }

        guard http.statusCode == 200 else {
            struct Envelope: Decodable { struct E: Decodable { var type: String; var message: String }; var error: E }
            let e = try? JSONDecoder().decode(Envelope.self, from: data)
            throw ClaudeError.http(status: http.statusCode, type: e?.error.type ?? "unknown",
                                   message: e?.error.message ?? String(decoding: data.prefix(300), as: UTF8.self),
                                   retryAfter: http.value(forHTTPHeaderField: "retry-after").flatMap(TimeInterval.init))
        }
        let response: MessagesResponse
        do { response = try JSONDecoder().decode(MessagesResponse.self, from: data) }
        catch { throw ClaudeError.badOutput("response is not a message: \(error)") }
        let u = response.usage
        onUsage?(UsageEvent(model: response.model, purpose: purpose, inputTokens: u.inputTokens, outputTokens: u.outputTokens,
                            cacheWriteTokens: u.cacheCreationInputTokens ?? 0, cacheReadTokens: u.cacheReadInputTokens ?? 0))
        switch response.stopReason {
        case "refusal": throw ClaudeError.refusal
        case "max_tokens": throw ClaudeError.truncated
        default: return response
        }
    }
}
