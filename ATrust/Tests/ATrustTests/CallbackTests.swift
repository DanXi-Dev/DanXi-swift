import XCTest
@testable import ATrust
final class CallbackTests: XCTestCase {
    func testCallbackRejectsForeignOriginsAndCredentials() {
        XCTAssertTrue(ATrustConfiguration.fixture.isCallback(URL(string: "https://vpn.example.test/passport/v1/auth/httpsOauth2?sfDomain=id.example.test&code=test")!))
        for value in ["http://vpn.example.test/passport/v1/auth/httpsOauth2?sfDomain=id.example.test", "https://vpn.example.test.evil.example/passport/v1/auth/httpsOauth2?sfDomain=id.example.test", "https://vpn.example.test/passport/v1/auth/httpsOauth2?sfDomain=foreign", "https://user:password@vpn.example.test/passport/v1/auth/httpsOauth2?sfDomain=id.example.test"] {
            XCTAssertFalse(ATrustConfiguration.fixture.isCallback(URL(string: value)!))
        }
    }
}
