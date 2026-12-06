import XCTest
@testable import ATrust

extension ATrustConfiguration {
    static let fixture = try! ATrustConfiguration(
        gateway: URL(string: "https://vpn.example.test")!, identityHost: "id.example.test",
        oauthClientID: "vpn", keychainService: "ATrustTests",
        nodePins: ["192.0.2.1:441": ["TEST_PIN"]],
        allowsDestination: { $0 == "service.example.test" && $1 == 443 })
}

final class ConfigurationTests: XCTestCase {
    func testDeploymentPinsNeverApplyToOtherNodesOrPorts() {
        let config = ATrustConfiguration.fixture
        XCTAssertEqual(config.nodeDigests(host: "192.0.2.1", port: 441, gateway: ["GATEWAY"]), ["GATEWAY", "TEST_PIN"])
        XCTAssertEqual(config.nodeDigests(host: "192.0.2.2", port: 441, gateway: []), [])
        XCTAssertEqual(config.nodeDigests(host: "192.0.2.1", port: 443, gateway: []), [])
    }

    func testScopeUsesInjectedPolicyAndRejectsCredentials() {
        let config = ATrustConfiguration.fixture
        XCTAssertTrue(config.allows(URL(string: "https://service.example.test/path")!))
        for url in ["https://service.example.test:8443/", "https://other.example.test/", "https://user:pass@service.example.test/", "ftp://service.example.test/"] {
            XCTAssertFalse(config.allows(URL(string: url)!))
        }
    }

    func testInvalidGatewayNeverCreatesConfiguration() {
        for url in ["http://vpn.example.test", "https://user:pass@vpn.example.test", "https://vpn.example.test/path", "https://vpn.example.test?query=1", "https://vpn.example.test#fragment"] {
            XCTAssertThrowsError(try ATrustConfiguration(gateway: URL(string: url)!, identityHost: "id.example.test", oauthClientID: "vpn", keychainService: "test", allowsDestination: { _, _ in false }))
        }
    }
}
