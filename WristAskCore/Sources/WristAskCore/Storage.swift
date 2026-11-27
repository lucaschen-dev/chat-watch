import Foundation
import Security

/// Small protected key-value store. The watch uses the Keychain; tests use memory.
public protocol SecureStorage: Sendable {
    func read(_ key: String) throws -> Data?
    func write(_ data: Data, for key: String) throws
    func delete(_ key: String) throws
}

public struct KeychainError: Error, Equatable {
    public let status: OSStatus
}

/// Generic-password Keychain items that stay on this device and remain readable
/// after the first unlock, so the watch can renew tokens without the iPhone.
public final class KeychainStorage: SecureStorage {
    private let service: String

    public init(service: String) {
        self.service = service
    }

    private func baseQuery(_ key: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
        ]
    }

    public func read(_ key: String) throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return result as? Data
    }

    public func write(_ data: Data, for key: String) throws {
        let query = baseQuery(key)
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete(_ key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

public final class InMemoryStorage: SecureStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func read(_ key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    public func write(_ data: Data, for key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = data
    }

    public func delete(_ key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = nil
    }
}

/// One saved session: who signed in, with which registered client, and the tokens.
/// Stored as a single item so a refresh replaces every field together.
public struct CredentialRecord: Codable, Sendable, Equatable {
    public var email: String?
    public var issuer: String
    public var subject: String
    public var clientID: String
    public var hostID: String
    public var idToken: String?
    public var accessToken: String
    public var refreshToken: String?
    public var tokenType: String
    public var expiresIn: Int
    public var scopes: [String]
    public var savedAt: Date
    public var earliestRefreshAt: Date?

    public var accessTokenExpiry: Date {
        savedAt.addingTimeInterval(TimeInterval(expiresIn))
    }
}

/// The account/client mapping kept across sign-outs so the same registration is reused.
public struct AccountRegistration: Codable, Sendable, Equatable {
    public var clientID: String
    public var subject: String
    public var email: String?
    /// Kept when a session expires on its own; cleared on an explicit sign-out.
    public var idTokenHint: String?
    /// True when the user signed in but did not allow ChatGPT plan usage.
    public var needsPlanConsent: Bool
}

/// Typed access to everything the auth layer persists.
struct AuthVault: Sendable {
    let storage: SecureStorage

    private enum Key {
        static let hostID = "host-id"
        static let credentials = "credentials"
        static let registration = "registration"
        static let pendingAttempts = "pending-attempts"
        static let completedAttempts = "completed-attempts"
    }

    private func load<T: Decodable>(_ type: T.Type, _ key: String) throws -> T? {
        guard let data = try storage.read(key) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, _ key: String) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try storage.write(try encoder.encode(value), for: key)
    }

    /// A stable, opaque identifier for this watch. It is not a credential.
    func hostID() throws -> String {
        if let data = try storage.read(Key.hostID), let existing = String(data: data, encoding: .utf8), !existing.isEmpty {
            return existing
        }
        let created = "urn:uuid:\(UUID().uuidString.lowercased())"
        try storage.write(Data(created.utf8), for: Key.hostID)
        return created
    }

    func credentials() throws -> CredentialRecord? { try load(CredentialRecord.self, Key.credentials) }
    func setCredentials(_ record: CredentialRecord) throws { try save(record, Key.credentials) }
    func clearCredentials() throws { try storage.delete(Key.credentials) }

    func registration() throws -> AccountRegistration? { try load(AccountRegistration.self, Key.registration) }
    func setRegistration(_ registration: AccountRegistration) throws { try save(registration, Key.registration) }
    func clearRegistration() throws { try storage.delete(Key.registration) }

    func pendingAttempts() throws -> [LoginAttempt] { try load([LoginAttempt].self, Key.pendingAttempts) ?? [] }
    func setPendingAttempts(_ attempts: [LoginAttempt]) throws { try save(attempts, Key.pendingAttempts) }

    func completedAttempts() throws -> [String] { try load([String].self, Key.completedAttempts) ?? [] }
    func setCompletedAttempts(_ ids: [String]) throws { try save(ids, Key.completedAttempts) }
}

/// Holds a short background-execution grant while a token is being rotated, so
/// lowering the wrist mid-request does not strand a refresh token that was
/// already replaced on the server.
public enum ExpiringActivity {
    public static func run<T: Sendable>(_ reason: String, _ operation: @Sendable () async throws -> T) async throws -> T {
        #if os(iOS) || os(watchOS)
        let finished = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { expired in
            if expired {
                finished.signal()
            } else {
                finished.wait()
            }
        }
        defer { finished.signal() }
        #endif
        return try await operation()
    }
}
