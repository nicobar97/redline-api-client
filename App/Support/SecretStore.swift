import Foundation
import Security

/// Abstraction over secret storage, so the model depends on a capability
/// rather than on the Keychain API directly (and tests can inject a fake).
protocol SecretStoring: AnyObject {
    func read(account: String) -> String?
    func save(_ value: String, account: String)
    func delete(account: String)
    /// Deletes those of `accounts` that exist, listing the stored ones once instead of
    /// asking for each (deleting a large collection names thousands of accounts).
    func delete(accounts: Set<String>)
}

/// Keychain account names in one place: a typo here would silently orphan a secret.
enum SecretAccount {
    static func environment(_ environmentId: String, _ name: String) -> String { "\(environmentId).\(name)" }
    static func collection(_ collectionId: String, _ name: String) -> String { "collection.\(collectionId).\(name)" }
    static func auth(_ requestKey: String) -> String { "auth.\(requestKey)" }
    /// A request's own cookies.
    static func cookies(_ requestKey: String) -> String { "cookies.\(requestKey)" }
    /// The cookies servers set for a collection's requests.
    static func cookieJar(_ collectionId: String) -> String { "cookiejar.\(collectionId)" }
}

/// Secrets live in the Keychain, never in workspace files (brief §3.3).
final class KeychainStore: SecretStoring {
    private let service: String

    /// `REDLINE_KEYCHAIN_SERVICE` isolates a test run from the real Keychain items.
    init(service: String = ProcessInfo.processInfo.environment["REDLINE_KEYCHAIN_SERVICE"] ?? "Redline") {
        self.service = service
    }

    func save(_ value: String, account: String) {
        let query = baseQuery(account: account)
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    func read(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    func delete(accounts: Set<String>) {
        guard !accounts.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return }
        for case let account as String in items.map({ $0[kSecAttrAccount as String] }) where accounts.contains(account) {
            delete(account: account)
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// Read-through in-memory cache over another secret store.
///
/// Variable resolution runs on every URL preview (i.e. on every keystroke), and a
/// `SecItemCopyMatching` round-trip per render made typing stall. Values are cached
/// after the first read (misses included) and invalidated on every write.
final class CachedSecretStore: SecretStoring {
    private enum Entry: Equatable {
        case present(String)
        case absent
    }

    private let backing: SecretStoring
    private var cache: [String: Entry] = [:]

    init(backing: SecretStoring) {
        self.backing = backing
    }

    func read(account: String) -> String? {
        switch cache[account] {
        case .present(let value): return value
        case .absent: return nil
        case nil:
            let value = backing.read(account: account)
            cache[account] = value.map(Entry.present) ?? .absent
            return value
        }
    }

    func save(_ value: String, account: String) {
        guard cache[account] != .present(value) else { return }
        backing.save(value, account: account)
        cache[account] = .present(value)
    }

    func delete(account: String) {
        guard cache[account] != .absent else { return }
        backing.delete(account: account)
        cache[account] = .absent
    }

    func delete(accounts: Set<String>) {
        backing.delete(accounts: accounts)
        for account in accounts { cache[account] = .absent }
    }
}
