import CryptoKit
import Foundation
import Network

/// The OAuth client the owner created in Google Cloud ("Desktop app"). Google says a desktop
/// client's secret cannot be kept secret; the app still keeps it in the Keychain, not in a file.
public struct GoogleClientConfig: Codable, Sendable, Equatable {
    public var clientId: String
    public var clientSecret: String
    /// The Google Cloud project the client belongs to; older saved clients don't have it.
    public var projectId: String?

    public init(clientId: String, clientSecret: String, projectId: String? = nil) {
        self.clientId = clientId; self.clientSecret = clientSecret; self.projectId = projectId
    }

    /// Reads the JSON file Google Cloud Console offers for download.
    public init(downloaded json: Data) throws {
        struct File: Decodable {
            struct Client: Decodable { var client_id: String; var client_secret: String; var project_id: String? }
            var installed: Client?
            var web: Client?
        }
        guard let file = try? JSONDecoder().decode(File.self, from: json), let c = file.installed ?? file.web else {
            throw GoogleError.auth("Tohle není soubor, který Google stáhl po vytvoření přístupu. Hledej ve Stažených soubor client_secret_….json.")
        }
        if file.installed == nil {
            throw GoogleError.auth("Tenhle přístup je pro web. Kayvni potřebuje typ Desktop app: vytvoř ho znovu podle kroku 2.")
        }
        self.init(clientId: c.client_id, clientSecret: c.client_secret, projectId: c.project_id)
    }

    /// The page that turns on the Gmail and Calendar APIs in the client's project. The client ID starts with
    /// the project number, so this works for clients saved before the project ID was kept.
    public var enableAPIs: URL {
        let project = projectId ?? String(clientId.prefix { $0 != "-" })
        var url = URLComponents(string: "https://console.cloud.google.com/flows/enableapi")!
        url.queryItems = [URLQueryItem(name: "apiid", value: "gmail.googleapis.com,calendar-json.googleapis.com"),
                          URLQueryItem(name: "project", value: project)]
        return url.url!
    }

    /// Google's Personal mode page: in one step it makes a project with the Workspace APIs on and a Desktop app
    /// client that only the signed-in account can use, with no app verification and no weekly sign-in.
    public static func personalSetup(for email: String?) -> URL {
        var url = URLComponents(string: "https://console.cloud.google.com/auth/overview/personal")!
        url.queryItems = [URLQueryItem(name: "apis", value: "ws"), URLQueryItem(name: "clientType", value: "desktop")]
        if let email, !email.isEmpty { url.queryItems?.append(URLQueryItem(name: "authuser", value: email)) }
        return url.url!
    }
}

public enum GoogleOAuth {
    /// Mail (read, label, trash, send), calendars (read and write events), and who signed in.
    public static let scopes = [
        "openid", "email", "profile",
        "https://www.googleapis.com/auth/gmail.modify",
        "https://www.googleapis.com/auth/calendar",
    ]

    public struct Grant: Sendable, Equatable {
        public var accessToken: String
        public var refreshToken: String
        public var expiresAt: Date
        public var email: String
        public var name: String
    }

    /// Opens Google sign-in in the browser and waits for it to come back to a one-time local address.
    public static func authorize(config: GoogleClientConfig, loginHint: String? = nil, http: HTTPSession = URLSessionHTTP(),
                                 open: @escaping @Sendable (URL) -> Void) async throws -> Grant {
        let server = try LoopbackServer()
        let port = try await server.start()
        let redirect = "http://127.0.0.1:\(port)"
        let verifier = makeVerifier()
        let state = UUID().uuidString
        let timer = Task { try? await Task.sleep(for: .seconds(300)); server.stop() }
        defer { timer.cancel(); server.stop() }
        open(authURL(config: config, redirect: redirect, challenge: challenge(for: verifier), state: state, loginHint: loginHint))
        let query = try await withTaskCancellationHandler { try await server.wait() } onCancel: { server.stop() }
        guard query["state"] == state else { throw GoogleError.auth("Odpověď z přihlášení nesedí. Zkus to znovu.") }
        if let error = query["error"] {
            throw GoogleError.auth(error == "access_denied" ? "Přihlášení jsi v Googlu zrušil." : "Google přihlášení odmítl (\(error)).")
        }
        guard let code = query["code"] else { throw GoogleError.auth("Google nevrátil kód přihlášení.") }
        return try await exchange(code: code, verifier: verifier, redirect: redirect, config: config, http: http)
    }

    static func authURL(config: GoogleClientConfig, redirect: String, challenge: String, state: String, loginHint: String?) -> URL {
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientId),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            // A refresh token comes only with offline access, and again only when consent is shown.
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ] + (loginHint.map { [URLQueryItem(name: "login_hint", value: $0)] } ?? [])
        return c.url!
    }

    static func makeVerifier() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var rng = SystemRandomNumberGenerator()
        return String((0..<64).map { _ in chars.randomElement(using: &rng)! })
    }

    static func challenge(for verifier: String) -> String {
        Base64URL.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    struct TokenResponse: Decodable {
        var access_token: String
        var expires_in: Int
        var refresh_token: String?
        var id_token: String?
        var scope: String?
    }

    static func exchange(code: String, verifier: String, redirect: String, config: GoogleClientConfig, http: HTTPSession) async throws -> Grant {
        let token = try await post([
            ("code", code), ("client_id", config.clientId), ("client_secret", config.clientSecret),
            ("redirect_uri", redirect), ("grant_type", "authorization_code"), ("code_verifier", verifier),
        ], http: http)
        // Google lets the user untick a permission on the consent screen; without mail or calendar the app cannot work.
        let granted = Set((token.scope ?? "").split(separator: " ").map(String.init))
        for needed in ["https://www.googleapis.com/auth/gmail.modify", "https://www.googleapis.com/auth/calendar"] where !granted.contains(needed) {
            throw GoogleError.auth("V Googlu je potřeba povolit přístup k \(needed.hasSuffix("calendar") ? "Kalendáři" : "Gmailu"). Přihlas se znovu a nech zaškrtnuté obojí.")
        }
        guard let refresh = token.refresh_token else { throw GoogleError.auth("Google nevrátil trvalé přihlášení. Zkus to znovu.") }
        let who = token.id_token.flatMap(identity) ?? (email: "", name: "")
        return Grant(accessToken: token.access_token, refreshToken: refresh,
                     expiresAt: Date().addingTimeInterval(TimeInterval(token.expires_in)), email: who.email, name: who.name)
    }

    /// A fresh access token for a saved sign-in.
    public static func refresh(_ refreshToken: String, config: GoogleClientConfig, http: HTTPSession) async throws -> (token: String, expiresAt: Date) {
        let token = try await post([
            ("client_id", config.clientId), ("client_secret", config.clientSecret),
            ("refresh_token", refreshToken), ("grant_type", "refresh_token"),
        ], http: http)
        return (token.access_token, Date().addingTimeInterval(TimeInterval(token.expires_in)))
    }

    private static func post(_ form: [(String, String)], http: HTTPSession) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Form.encode(form)
        let (data, response) = try await http.data(for: request)
        guard response.statusCode == 200 else {
            let error = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? "HTTP \(response.statusCode)"
            if error == "invalid_grant" { throw GoogleError.auth("Přihlášení ke Googlu už neplatí. Přihlas se znovu.") }
            if error == "invalid_client" { throw GoogleError.auth("Google nezná tohohle OAuth klienta. Zkontroluj soubor z Google Cloud Console.") }
            throw GoogleError.auth("Google odmítl přihlášení (\(error)).")
        }
        guard let token = try? JSONDecoder().decode(TokenResponse.self, from: data) else { throw GoogleError.badResponse("token") }
        return token
    }

    /// Email and name from the ID token Google returns with the "openid email profile" scopes.
    /// The token comes straight from Google over TLS, so its claims are read without checking the signature.
    static func identity(_ idToken: String) -> (email: String, name: String)? {
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2, let data = Base64URL.decode(String(parts[1])),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let email = claims["email"] as? String else { return nil }
        return (email, claims["name"] as? String ?? "")
    }
}

/// Holds an account's access token and refreshes it before it runs out; every Google call goes through here.
public actor GoogleSession {
    public nonisolated let config: GoogleClientConfig
    public nonisolated let refreshToken: String
    nonisolated let http: HTTPSession
    private var access: String?
    private var expiresAt: Date
    private var refreshing: Task<(token: String, expiresAt: Date), Error>?
    /// Waits between retries; tests make it instant.
    nonisolated let pause: @Sendable (Double) async -> Void
    /// Gmail lets one user spend 6,000 quota units a minute in a project, and a full message costs 60.
    /// Calls wait for room under this budget, so a long first read runs steadily instead of hitting the limit.
    nonisolated let unitsPerMinute: Int
    private var spent: [(at: Date, units: Int)] = []

    public init(config: GoogleClientConfig, refreshToken: String, accessToken: String? = nil, expiresAt: Date = .distantPast,
                http: HTTPSession = URLSessionHTTP(), unitsPerMinute: Int = 5_400,
                pause: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.config = config; self.refreshToken = refreshToken; self.access = accessToken; self.expiresAt = expiresAt
        self.http = http; self.unitsPerMinute = unitsPerMinute; self.pause = pause
    }

    /// Waits until the last minute leaves room for a call of this many Gmail quota units, then counts it.
    func spend(_ units: Int) async {
        while true {
            let now = Date()
            spent.removeAll { now.timeIntervalSince($0.at) >= 60 }
            let used = spent.reduce(0) { $0 + $1.units }
            if used + units <= unitsPerMinute || spent.isEmpty || Task.isCancelled {
                spent.append((now, units))
                return
            }
            try? await Task.sleep(for: .seconds(60 - now.timeIntervalSince(spent[0].at) + 0.05))
        }
    }

    func token(force: Bool = false) async throws -> String {
        if !force, let access, expiresAt.timeIntervalSinceNow > 60 { return access }
        if let refreshing { return try await refreshing.value.token }
        let task = Task { [config, refreshToken, http] in try await GoogleOAuth.refresh(refreshToken, config: config, http: http) }
        refreshing = task
        defer { refreshing = nil }
        let fresh = try await task.value
        access = fresh.token
        expiresAt = fresh.expiresAt
        return fresh.token
    }

    /// Sends a request with the account's token. Retries once with a new token after 401, and backs off on rate limits and server errors.
    public func data(_ method: String, _ url: URL, body: Data? = nil, contentType: String = "application/json") async throws -> Data {
        var attempt = 0
        var renewed = false, renewNow = false
        while true {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = 60
            request.setValue("Bearer \(try await token(force: renewNow))", forHTTPHeaderField: "Authorization")
            renewNow = false
            if let body {
                request.httpBody = body
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await http.data(for: request)
            let status = response.statusCode
            if (200..<300).contains(status) { return data }
            let message = Self.message(data)
            if status == 401, !renewed { renewed = true; renewNow = true; continue }
            // Per-minute quotas answer 403 "Quota exceeded …" or "User rate limit exceeded"; they clear within a minute.
            let rateLimited = status == 429 || (status == 403 && (message.localizedCaseInsensitiveContains("rate limit")
                                                                  || message.localizedCaseInsensitiveContains("quota exceeded")))
            if rateLimited, attempt < 6 {
                attempt += 1
                await pause(min(60, 5 * pow(2, Double(attempt))))
                continue
            }
            if status >= 500, attempt < 4 {
                attempt += 1
                await pause(pow(2, Double(attempt)))
                continue
            }
            throw GoogleError.http(status: status, message: message)
        }
    }

    public func json<T: Decodable>(_ type: T.Type, _ url: URL, method: String = "GET", body: Data? = nil) async throws -> T {
        let data = try await data(method, url, body: body)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw GoogleError.badResponse("\(T.self): \(error)") }
    }

    static func message(_ data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = object["error"] as? [String: Any], let text = error["message"] as? String { return text }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }
}

/// Receives the browser's redirect after Google sign-in on http://127.0.0.1:<port>, once, and only from this Mac.
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "kayvni.oauth.loopback")
    private let lock = NSLock()
    private var waiting: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: if once.take() { c.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error): if once.take() { c.resume(throwing: error) }
                case .cancelled: if once.take() { c.resume(throwing: GoogleError.cancelled) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
            listener.start(queue: queue)
        }
    }

    func wait() async throws -> [String: String] {
        try await withCheckedThrowingContinuation { c in
            let ready: Result<[String: String], Error>? = lock.withLock {
                if let result { return result }
                waiting = c
                return nil
            }
            if let ready { c.resume(with: ready) }
        }
    }

    func stop() {
        listener.cancel()
        finish(.failure(GoogleError.cancelled))
    }

    private func finish(_ outcome: Result<[String: String], Error>) {
        let c: CheckedContinuation<[String: String], Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = outcome
            defer { waiting = nil }
            return waiting
        }
        c?.resume(with: outcome)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let line = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let parts = line.split(separator: " ")
            let target = parts.count > 1 ? String(parts[1]) : "/"
            let items = URLComponents(string: "http://127.0.0.1" + target)?.queryItems ?? []
            var query: [String: String] = [:]
            for item in items { if let value = item.value, query[item.name] == nil { query[item.name] = value } }
            let isRedirect = query["code"] != nil || query["error"] != nil
            let body = isRedirect ? Self.page(signedIn: query["code"] != nil) : "Nenalezeno"
            let response = "HTTP/1.1 \(isRedirect ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\n"
                + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            if isRedirect { self?.finish(.success(query)) }
        }
    }

    static func page(signedIn: Bool) -> String {
        let text = signedIn ? "Přihlášeno. Vrať se do Kayvni, tohle okno můžeš zavřít." : "Přihlášení se nepovedlo. Vrať se do Kayvni a zkus to znovu."
        return """
        <!doctype html><html lang="cs"><meta charset="utf-8"><title>Kayvni</title>
        <body style="font: 17px -apple-system, sans-serif; display:grid; place-items:center; height:90vh; color:#1d1d1f">
        <p>\(text)</p></body></html>
        """
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.withLock { defer { done = true }; return !done } }
}
