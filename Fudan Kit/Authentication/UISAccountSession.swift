import Foundation
import CryptoKit
import KeychainAccess
import UISAuthentication

/// Shared UIS session handoff for native relying parties. Account-scoped and
/// independent of each relying party's own credentials or gateway cookies.
public enum UISAccountSession {
    private static var keychain: Keychain {
        Keychain(service: "io.github.danxi.identity.sessions").accessibility(.afterFirstUnlockThisDeviceOnly).synchronizable(false)
    }
    private static func key(_ username: String) -> String {
        SHA256.hash(data: Data(username.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    public static func load(username: String) throws -> Data? { try keychain.getData(key(username)) }
    public static func save(_ cookies: Data, username: String) throws {
        guard cookies.count <= 65536 else { throw UISFailure.incompatible("saved cookies") }
        try keychain.set(cookies, key: key(username))
    }
    public static func remove(username: String) throws { try keychain.remove(key(username)) }
    static func save(_ cookies: [HTTPCookie], username: String) throws {
        try save(UISAuthorization.encodeCookies(cookies), username: username)
    }
}
