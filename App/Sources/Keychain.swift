import NodAI
import NodCore
import Foundation
import Security

/// Secrets live in the login keychain, never in a file: the Claude API key, the Google OAuth client,
/// and each Google account's sign-in.
enum Keychain {
    private static let service = "deals.nobig.kayvni"

    static var apiKey: String? {
        get { get("anthropic-api-key") }
        set { set("anthropic-api-key", newValue) }
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Nil or empty removes the item.
    static func set(_ account: String, _ value: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
        SecItemAdd(base.merging([kSecValueData as String: Data(value.utf8)]) { $1 } as CFDictionary, nil)
    }
}

extension ClaudeClient {
    /// A client with the owner's key that writes every call's tokens and price to the usage table.
    /// The demo client is not metered: its answers are scripted and cost nothing.
    static func metered(key: String, purpose: String, store: Store) -> ClaudeClient {
        var client = ClaudeClient(apiKey: key)
        client.purpose = purpose
        client.onUsage = { event in try? store.recordUsage(event) }
        return client
    }
}
