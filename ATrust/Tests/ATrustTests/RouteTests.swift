import XCTest
@testable import ATrust

final class RouteTests: XCTestCase {
    private func route(_ host: String, protocolName: String = "tcp", l3: Bool = false) -> ATrustRoute {
        ATrustRoute(host: host, protocolName: protocolName, portMin: 443, portMax: 443,
                    appId: "test", nodeGroupId: "test", enableTcpPrefL3: l3)
    }

    func testTCPTunnelNeverUsesL3OrUDPPermission() {
        for entry in [route("service.example.test", l3: true), route("service.example.test", protocolName: "udp")] {
            XCTAssertNil(ATrustRouteTable(routes: [entry]).matchTcp(destinationHost: "service.example.test", port: 443))
        }
        let table = ATrustRouteTable(routes: [route("service.example.test")])
        XCTAssertNotNil(table.matchTcp(destinationHost: "service.example.test", port: 443))
        XCTAssertNil(table.matchTcp(destinationHost: "service.example.test", port: 80))
        XCTAssertNil(table.matchTcp(destinationHost: "service.example.test.evil.test", port: 443))
    }

    func testCIDRRangeAndWildcardKeepTheirBoundaries() {
        let cidr = ATrustRouteTable(routes: [route("10.2.3.0/24")])
        XCTAssertNotNil(cidr.matchTcp(destinationHost: "10.2.3.255", port: 443))
        XCTAssertNil(cidr.matchTcp(destinationHost: "10.2.4.0", port: 443))
        let range = ATrustRouteTable(routes: [route("10.2.3.4~10.2.3.8")])
        XCTAssertNotNil(range.matchTcp(destinationHost: "10.2.3.8", port: 443))
        XCTAssertNil(range.matchTcp(destinationHost: "10.2.3.9", port: 443))
        let wildcard = ATrustRouteTable(routes: [route("*.example.test")])
        XCTAssertNotNil(wildcard.matchTcp(destinationHost: "service.example.test", port: 443))
        XCTAssertNil(wildcard.matchTcp(destinationHost: "notexample.test", port: 443))
    }

    func testSignedJSONPreservesUnicodeAndControlEscapes() {
        let bytes = SangforJsonEncoder.encode(.object([
            SangforJsonMember("path", .string("/测试/\"\\\n\u{01}")),
            SangforJsonMember("count", .int(2))]))
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), #"{"path":"/测试/\"\\\n\u0001","count":2}"#)
    }
}
