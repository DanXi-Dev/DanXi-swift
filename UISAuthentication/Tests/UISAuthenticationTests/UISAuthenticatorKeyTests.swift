import XCTest
@testable import UISAuthentication

final class UISAuthenticatorKeyTests: XCTestCase {
    private let seed = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    func testRFC6238VectorsAndRollover() throws {
        let key = try UISAuthenticatorKey("otpauth://totp/fixture?digits=8&secret=" + seed)
        XCTAssertEqual(key.code(at: Date(timeIntervalSince1970: 59)), "94287082")
        XCTAssertEqual(key.code(at: Date(timeIntervalSince1970: 1111111109)), "07081804")
        XCTAssertEqual(key.code(at: Date(timeIntervalSince1970: 1111111111)), "14050471")
        XCTAssertEqual(try UISAuthenticatorKey(seed.lowercased()).code(at: Date(timeIntervalSince1970: 59)), "287082")
    }

    func testUnsupportedOrCorruptCodesAreRejected() {
        for input in ["https://example.com", "otpauth://hotp/user?secret=" + seed,
                      "otpauth://totp/user?secret=MY&secret=ME", "otpauth://totp/user?secret=ME&period=0",
                      "otpauth://totp/user?secret=ME&algorithm=md5", "A=A", "MZ======", "123456"] {
            XCTAssertThrowsError(try UISAuthenticatorKey(input))
        }
    }
}
