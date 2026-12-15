import Foundation

/// Where the member's session token lives between launches.
public protocol TokenStore: Sendable {
    func read() -> String?
    func write(_ token: String) throws
    func delete()
    /// Deletes the token only if it is still `token`, in one step, so a sign-in that stores a new token meanwhile
    /// keeps it.
    func delete(ifStored token: String)
}

/// The token in memory only: forgotten on quit.
public final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(_ token: String? = nil) {
        self.token = token
    }

    public func read() -> String? { lock.withLock { token } }
    public func write(_ token: String) throws { lock.withLock { self.token = token } }
    public func delete() { lock.withLock { token = nil } }

    public func delete(ifStored token: String) {
        lock.withLock { if self.token == token { self.token = nil } }
    }
}

#if canImport(Security)
import Security

/// The token in the Keychain, readable once the device has been unlocked after a restart, kept on this
/// device only: never synced to iCloud and never restored onto another device from a backup.
public struct KeychainTokenStore: TokenStore {
    // Every change to the item goes through this lock, so the compare in `delete(ifStored:)` and its delete are one step
    private static let lock = NSLock()
    private let service = "com.floowstate.session"
    private let account = "token"

    public init() {}

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func write(_ token: String) throws {
        try Self.lock.withLock {
            _ = SecItemDelete(query as CFDictionary)
            var q = query
            q[kSecValueData as String] = Data(token.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(q as CFDictionary, nil)
            guard status == errSecSuccess else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
        }
    }

    public func delete() {
        Self.lock.withLock { _ = SecItemDelete(query as CFDictionary) }
    }

    public func delete(ifStored token: String) {
        Self.lock.withLock {
            if read() == token { _ = SecItemDelete(query as CFDictionary) }
        }
    }
}
#endif
