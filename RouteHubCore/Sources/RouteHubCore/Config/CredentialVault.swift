import Foundation
import MCP
import Security
import Synchronization

/// Every secret the hub handles: OAuth tokens, header values and environment values.
///
/// They live in the Keychain. When this build cannot use it, they are kept in memory and lost
/// on quit. There is no fallback to a file.
public struct CredentialVault: Sendable {
    public enum Storage: Hashable, Sendable {
        case keychain
        case memory(reason: String)
    }

    public let storage: Storage
    private let backend: any Backend

    /// The Keychain, or memory when this build has no access to it.
    ///
    /// The Keychain needs an app signed with a team: macOS answers -34018 otherwise.
    public static func keychain(service: String) async -> CredentialVault {
        do {
            try await KeychainOAuthTokenStorage(service: service).verifyAccess()
            return CredentialVault(storage: .keychain, backend: KeychainBackend(service: service))
        } catch {
            let status = (error as? KeychainOAuthTokenStorage.StorageError)?.status
            let reason =
                status == errSecMissingEntitlement
                ? "This build is not signed with a development team, so macOS denies access to the Keychain (-34018)."
                : "The Keychain is not available: \(error.localizedDescription)"
            return .memory(reason: reason)
        }
    }

    public static func memory(reason: String) -> CredentialVault {
        CredentialVault(storage: .memory(reason: reason), backend: MemoryBackend())
    }

    /// The header or environment values of an MCP, by name.
    func secrets(for id: String) async throws -> [String: String] {
        try await backend.secrets(for: id)
    }

    func setSecrets(_ secrets: [String: String], for id: String) async throws {
        try await backend.setSecrets(secrets, for: id)
    }

    /// Each MCP has a store of its own: the SDK keys tokens by resource URL, and two MCPs may
    /// share a URL with different accounts.
    func tokenStorage(for id: String) -> any OAuthTokenStorage {
        backend.tokenStorage(for: id)
    }

    func clearTokens(for id: String) async throws {
        try await backend.clearTokens(for: id)
    }

    fileprivate protocol Backend: Sendable {
        func secrets(for id: String) async throws -> [String: String]
        func setSecrets(_ secrets: [String: String], for id: String) async throws
        func tokenStorage(for id: String) -> any OAuthTokenStorage
        func clearTokens(for id: String) async throws
    }
}

private final class MemoryBackend: CredentialVault.Backend {
    private struct State {
        var secrets: [String: [String: String]] = [:]
        var tokens: [String: InMemoryOAuthTokenStorage] = [:]
    }
    private let state = Mutex(State())

    func secrets(for id: String) -> [String: String] {
        state.withLock { $0.secrets[id] ?? [:] }
    }

    func setSecrets(_ secrets: [String: String], for id: String) {
        state.withLock { $0.secrets[id] = secrets.isEmpty ? nil : secrets }
    }

    func tokenStorage(for id: String) -> any OAuthTokenStorage {
        state.withLock { state in
            if let existing = state.tokens[id] { return existing }
            let storage = InMemoryOAuthTokenStorage()
            state.tokens[id] = storage
            return storage
        }
    }

    func clearTokens(for id: String) {
        state.withLock { $0.tokens[id] = nil }
    }
}

private struct KeychainBackend: CredentialVault.Backend {
    let service: String

    /// `SecItem` calls block, so they stay off the Swift concurrency threads.
    private static let queue = DispatchQueue(label: "routehub.keychain")

    func tokenStorage(for id: String) -> any OAuthTokenStorage { keychainTokens(for: id) }

    func clearTokens(for id: String) async throws { try await keychainTokens(for: id).clearAll() }

    private func keychainTokens(for id: String) -> KeychainOAuthTokenStorage {
        KeychainOAuthTokenStorage(service: "\(service).oauth.\(id)")
    }

    private func query(for id: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "\(service).secrets",
            kSecAttrAccount as String: id,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    func secrets(for id: String) async throws -> [String: String] {
        try await perform {
            var query = query(for: id)
            query[kSecReturnData as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return [:] }
            try check(status)
            guard let data = result as? Data else { return [:] }
            return try JSONDecoder().decode([String: String].self, from: data)
        }
    }

    func setSecrets(_ secrets: [String: String], for id: String) async throws {
        try await perform {
            let identity = query(for: id)
            guard !secrets.isEmpty else {
                let status = SecItemDelete(identity as CFDictionary)
                if status != errSecItemNotFound { try check(status) }
                return
            }
            let values: [String: Any] = [
                kSecValueData as String: try JSONEncoder().encode(secrets),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let status = SecItemUpdate(identity as CFDictionary, values as CFDictionary)
            if status == errSecItemNotFound {
                let item = identity.merging(values) { _, new in new }
                try check(SecItemAdd(item as CFDictionary, nil))
            } else {
                try check(status)
            }
        }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw KeychainOAuthTokenStorage.StorageError(status: status)
        }
    }

    private func perform<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            Self.queue.async { continuation.resume(with: Result(catching: operation)) }
        }
    }
}
