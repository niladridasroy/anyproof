import Foundation
import Security
import WaCore

/// HTTP-provider API keys in the login Keychain, behind the core's `CredentialSource` callback. Keychain access
/// stays in Swift; the core receives a key only for the request that asked for it.
public final class KeychainCredentialSource: CredentialSource, @unchecked Sendable {
    public static let defaultService = "io.github.anyproof.AnyProof.provider-key"
    private let service: String

    public init(service: String = KeychainCredentialSource.defaultService) {
        self.service = service
    }

    public func credential(providerId: String) throws -> String {
        var query = baseQuery(providerId)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess:
            guard let data = item as? Data, let key = String(data: data, encoding: .utf8) else { throw CredentialError.Unavailable }
            return key
        case errSecItemNotFound:
            throw CredentialError.Missing
        default:
            throw CredentialError.Unavailable
        }
    }

    /// Existence check on attributes only, so macOS never asks for access to the secret.
    public func hasCredential(providerId: String) -> Bool {
        var query = baseQuery(providerId)
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Stores or replaces a key: this device only, never synchronised, readable only while the Mac is unlocked.
    public func store(_ key: String, providerId: String) throws {
        SecItemDelete(baseQuery(providerId) as CFDictionary)
        var attributes = baseQuery(providerId)
        attributes[kSecValueData] = Data(key.utf8)
        attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecAttrSynchronizable] = false
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw CredentialError.Unavailable }
    }

    public func remove(providerId: String) {
        SecItemDelete(baseQuery(providerId) as CFDictionary)
    }

    private func baseQuery(_ providerId: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: providerId]
    }
}
