import Foundation
import Security
import CryptoKit

/// Device-only Keychain storage, separate from UIS and community credentials.
struct ATrustSessionStore: Sendable {
    private let service: String
    private let account: String
    init(service: String, account: String) { self.service = service; self.account = Data(SHA256.hash(data: Data(account.utf8))).hex }
    func load() throws -> Data? { try read(account) }
    func save(_ data: Data) throws { try write(data, key: account) }
    func remove() throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ATrustFailure.gateway("keychain", Int(status)) }
    }
    func deviceID() throws -> String {
        if let data = try read("device-identifier"), let id = String(data: data, encoding: .utf8), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString
        try write(Data(id.utf8), key: "device-identifier")
        return id
    }
    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: key, kSecAttrSynchronizable as String: false]
    }
    private func read(_ key: String) throws -> Data? {
        var query = query(key)
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ATrustFailure.gateway("keychain", Int(status)) }
        return result as? Data
    }
    private func write(_ data: Data, key: String) throws {
        guard data.count <= 65536 else { throw ATrustFailure.invalidResponse("saved state size") }
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let added = SecItemAdd(query(key).merging(attributes) { _, new in new } as CFDictionary, nil)
            guard added == errSecSuccess else { throw ATrustFailure.gateway("keychain", Int(added)) }
        } else if status != errSecSuccess { throw ATrustFailure.gateway("keychain", Int(status)) }
    }
}
