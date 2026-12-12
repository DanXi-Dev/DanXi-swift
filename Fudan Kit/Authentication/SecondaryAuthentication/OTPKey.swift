import Foundation
import CryptoKit
import Security

/// A user-provisioned RFC 6238 authenticator. Never include its input in diagnostics.
public struct OTPKey {
    public enum Failure: LocalizedError {
        case invalidKey, unsupported, storage

        public var errorDescription: String? {
            switch self {
            case .invalidKey:
                return String(localized: "Invalid key. Use the QR code or key shown when setting up your one-time password.", bundle: .module)
            case .unsupported:
                return String(localized: "This QR code isn’t supported. Scan the QR code for your one-time password.", bundle: .module)
            case .storage:
                return String(localized: "Cannot access the keychain. Unlock your device and try again.", bundle: .module)
            }
        }
    }

    public let base32Secret: String
    private let secret: SymmetricKey
    private let algorithm: String
    private let digits: Int
    private let period: Int
    fileprivate let provisioningValue: String

    public init(_ input: String) throws {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 4096 else { throw Failure.invalidKey }
        var encoded = value
        var algorithm = "SHA1", digits = 6, period = 30
        if value.contains("://") {
            guard let uri = URLComponents(string: value),
                  uri.scheme?.lowercased() == "otpauth", uri.host?.lowercased() == "totp",
                  uri.user == nil, uri.password == nil, uri.port == nil, uri.fragment == nil else {
                throw Failure.unsupported
            }
            let items = uri.queryItems ?? []
            func parameter(_ name: String) throws -> String? {
                let matches = items.filter { $0.name.lowercased() == name }
                guard matches.count <= 1 else { throw Failure.invalidKey }
                if let item = matches.first {
                    guard let value = item.value, !value.isEmpty else { throw Failure.invalidKey }
                    return value
                }
                return nil
            }
            guard let key = try parameter("secret") else { throw Failure.invalidKey }
            encoded = key
            algorithm = try parameter("algorithm")?.uppercased() ?? "SHA1"
            digits = Int(try parameter("digits") ?? "6") ?? 0
            period = Int(try parameter("period") ?? "30") ?? 0
            guard ["SHA1","SHA256","SHA512"].contains(algorithm), [6,8].contains(digits),
                  (1...300).contains(period) else { throw Failure.unsupported }
        }
        let compact = encoded.filter { !$0.isWhitespace }.uppercased()
        let symbols = compact.prefix { $0 != "=" }
        let padding = compact.dropFirst(symbols.count)
        guard padding.allSatisfy({ $0 == "=" }), padding.isEmpty || (padding.count < 8 && compact.count.isMultiple(of: 8)),
              [0,2,4,5,7].contains(symbols.count % 8) else { throw Failure.invalidKey }
        var buffer = 0, bits = 0, bytes = Data()
        for char in symbols.utf8 {
            let symbol: Int
            switch char {
            case 65...90: symbol = Int(char) - 65
            case 50...55: symbol = Int(char) - 50 + 26
            default: throw Failure.invalidKey
            }
            buffer = buffer << 5 | symbol
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8(buffer >> bits))
                buffer &= (1 << bits) - 1
            }
        }
        guard !bytes.isEmpty, buffer == 0 else { throw Failure.invalidKey }
        self.base32Secret = String(symbols)
        self.secret = SymmetricKey(data: bytes)
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
        self.provisioningValue = value
    }

    /// Rebuild the QR payload from validated fields, including non-default parameters.
    public func provisioningURL(account: String) -> String {
        var uri = URLComponents()
        uri.scheme = "otpauth"
        uri.host = "totp"
        uri.path = "/Fudan:" + account
        uri.queryItems = [
            URLQueryItem(name: "secret", value: base32Secret),
            URLQueryItem(name: "issuer", value: "Fudan"),
            URLQueryItem(name: "algorithm", value: algorithm),
            URLQueryItem(name: "digits", value: String(digits)),
            URLQueryItem(name: "period", value: String(period))
        ]
        return uri.string ?? provisioningValue
    }

    public func code(at date: Date = Date()) -> String {
        let counter = UInt64(max(0, date.timeIntervalSince1970) / Double(period)).bigEndian
        let message = withUnsafeBytes(of: counter) { Data($0) }
        let digest: [UInt8]
        switch algorithm {
        case "SHA512": digest = Array(HMAC<SHA512>.authenticationCode(for: message, using: secret))
        case "SHA256": digest = Array(HMAC<SHA256>.authenticationCode(for: message, using: secret))
        default: digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: secret))
        }
        let offset = Int(digest[digest.count - 1] & 15)
        let binary = digest[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x7fffffff
        return String(format: "%0*u", digits, binary % (digits == 8 ? 100_000_000 : 1_000_000))
    }
}

public enum OTPKeyStore {
    private static func query(for account: String) throws -> [CFString: Any] {
        guard !account.isEmpty else { throw OTPKey.Failure.storage }
        return [kSecClass: kSecClassGenericPassword, kSecAttrService: "io.github.danxi.uis.totp",
                kSecAttrAccount: account, kSecAttrSynchronizable: false]
    }

    public static func load(for account: String) throws -> OTPKey? {
        var query = try query(for: account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { throw OTPKey.Failure.storage }
        return try OTPKey(value)
    }

    public static func save(_ key: OTPKey, for account: String) throws {
        let query = try query(for: account)
        let fields: [CFString: Any] = [kSecValueData: Data(key.provisioningValue.utf8),
                                      kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw OTPKey.Failure.storage }
    }

    public static func remove(for account: String) throws {
        let status = SecItemDelete(try query(for: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw OTPKey.Failure.storage }
    }
}
