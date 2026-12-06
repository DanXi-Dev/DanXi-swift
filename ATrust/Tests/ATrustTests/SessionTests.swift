import XCTest
@testable import ATrust

final class SessionTests: XCTestCase {
    private let gateway = ATrustConfiguration.fixture.gateway

    private func storage() -> HTTPCookieStorage {
        URLSessionConfiguration.ephemeral.httpCookieStorage!
    }

    private func cookie(_ name: String, path: String = "/", domain: String = "vpn.example.test", expires: Date? = nil) -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: "fixture-" + name, .domain: domain, .path: path,
            .secure: "TRUE", HTTPCookiePropertyKey("HttpOnly"): "TRUE",
        ]
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)!
    }

    func testRestartRetainsPathScopedAndSessionCookiesWithoutBroadeningPaths() throws {
        let source = storage(), destination = storage()
        let expires = Date().addingTimeInterval(3600)
        source.setCookie(cookie("sid"))
        source.setCookie(cookie("passport", path: "/passport", expires: expires))
        source.setCookie(cookie("controller", path: "/controller"))
        XCTAssertEqual(source.cookies(for: gateway)?.count, 1) // Old save lost the other two.
        let saved = try ATrustSavedSession.encode(deviceID: "device", storage: source, gateway: gateway)
        try ATrustSavedSession.restore(saved, deviceID: "device", storage: destination, gateway: gateway)
        XCTAssertEqual(destination.cookies?.count, 3)
        XCTAssertEqual(destination.cookies(for: gateway)?.map(\.name), ["sid"])
        let passport = try XCTUnwrap(destination.cookies(for: gateway.appendingPathComponent("passport/v1/public/authConfig"))?.first { $0.name == "passport" })
        XCTAssertEqual(passport.path, "/passport")
        XCTAssertTrue(passport.isSecure)
        XCTAssertTrue(passport.isHTTPOnly)
        XCTAssertEqual(try XCTUnwrap(passport.expiresDate).timeIntervalSince1970, expires.timeIntervalSince1970, accuracy: 1)
        XCTAssertNil(destination.cookies?.first { $0.name == "sid" }?.expiresDate)
    }

    func testDoesNotRestoreExpiredCookiesOrOtherHosts() throws {
        let source = storage(), destination = storage()
        source.setCookie(cookie("expired", expires: Date().addingTimeInterval(30)))
        source.setCookie(cookie("sid"))
        source.setCookie(cookie("foreign", domain: "id.example.test"))
        let saved = try ATrustSavedSession.encode(deviceID: "device", storage: source, gateway: gateway)
        try ATrustSavedSession.restore(saved, deviceID: "device", storage: destination, gateway: gateway, now: Date().addingTimeInterval(60))
        XCTAssertEqual(destination.cookies?.map(\.name), ["sid"])
    }

    func testBuild746SaveIsCompatibleAndForeignCookieIsRejected() throws {
        let data = Data(#"{"deviceID":"device","cookies":[{"name":"sid","value":"old-fixture","domain":"vpn.example.test","path":"/"},{"name":"foreign","value":"fixture","domain":"vpn.example.test.evil.test","path":"/"}]}"#.utf8)
        let destination = storage()
        try ATrustSavedSession.restore(data, deviceID: "device", storage: destination, gateway: gateway)
        XCTAssertEqual(destination.cookies?.map(\.value), ["old-fixture"])
        XCTAssertEqual(destination.cookies?.first?.isSecure, true)
    }

    func testInvalidSaveAndDeviceMismatchDoNotInstallCookies() throws {
        let source = storage(), destination = storage()
        source.setCookie(cookie("sid"))
        let data = try ATrustSavedSession.encode(deviceID: "device", storage: source, gateway: gateway)
        XCTAssertThrowsError(try ATrustSavedSession.restore(data, deviceID: "other", storage: destination, gateway: gateway))
        XCTAssertThrowsError(try ATrustSavedSession.restore(Data("{}".utf8), deviceID: "device", storage: destination, gateway: gateway))
        XCTAssertTrue(destination.cookies?.isEmpty ?? true)
    }

    func testParentDomainCookieRetainsScopeAndRejectsSiblingHosts() throws {
        let source = storage(), destination = storage()
        source.setCookie(cookie("parent", domain: ".example.test"))
        source.setCookie(cookie("sibling", domain: "id.example.test"))
        let saved = try ATrustSavedSession.encode(deviceID: "device", storage: source, gateway: gateway)
        try ATrustSavedSession.restore(saved, deviceID: "device", storage: destination, gateway: gateway)
        XCTAssertEqual(destination.cookies?.map(\.name), ["parent"])
        XCTAssertEqual(destination.cookies?.first?.domain, ".example.test")
    }

    private func control(mode: String) -> ATrustControl {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SessionProtocol.self]
        configuration.httpAdditionalHeaders = ["Fixture-Mode": mode]
        return ATrustControl(configuration: .fixture, deviceID: "device", sessionConfiguration: configuration)
    }

    private var legacySave: Data {
        Data(#"{"deviceID":"device","cookies":[{"name":"sid","value":"old-fixture","domain":"vpn.example.test","path":"/"}]}"#.utf8)
    }

    func testRestoreValidatesGatewayAndKeepsSessionCookie() async throws {
        let control = control(mode: "valid")
        let session = try await control.restore(legacySave)
        XCTAssertEqual(session.username, "fixture-user")
        XCTAssertEqual(session.sid, "old-fixture")
        let restored = storage()
        try ATrustSavedSession.restore(try await control.savedState(), deviceID: "device", storage: restored, gateway: gateway)
        XCTAssertEqual(restored.cookies?.first { $0.name == "sid" }?.value, "old-fixture")
    }

    func testSnapshotSavesLatestCookieAfterRotation() throws {
        let source = storage(), restored = storage()
        try ATrustSavedSession.restore(legacySave, deviceID: "device", storage: source, gateway: gateway)
        // URLProtocol fixtures do not perform Foundation's Set-Cookie handling;
        // install the parsed response cookie exactly as the HTTP cookie jar does.
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": "sid=rotated-fixture; Path=/; Secure; HttpOnly"], for: gateway) {
            source.setCookie(cookie)
        }
        let saved = try ATrustSavedSession.encode(deviceID: "device", storage: source, gateway: gateway)
        try ATrustSavedSession.restore(saved, deviceID: "device", storage: restored, gateway: gateway)
        XCTAssertEqual(restored.cookies?.first { $0.name == "sid" }?.value, "rotated-fixture")
    }

    func testOnlyExplicitLoggedOutStateRequestsInteraction() async {
        for mode in ["logged-out", "malformed", "unknown", "network"] {
            do {
                _ = try await control(mode: mode).restore(legacySave)
                XCTFail("Expected failure for \(mode)")
            } catch ATrustFailure.interactionRequired {
                XCTAssertEqual(mode, "logged-out")
            } catch ATrustFailure.invalidResponse {
                XCTAssertTrue(["malformed", "unknown"].contains(mode))
            } catch {
                XCTAssertEqual(mode, "network")
                XCTAssertEqual((error as NSError).code, URLError.timedOut.rawValue)
            }
        }
    }
}

/// Only fixture URLs can reach this protocol; no real gateway or UIS is used.
private final class SessionProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "vpn.example.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let mode = request.value(forHTTPHeaderField: "Fixture-Mode") ?? "valid"
        if mode == "network" { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
        let payload: [String: Any]
        let headers = ["Content-Type": "application/json"]
        switch request.url!.path {
        case "/passport/v1/public/authConfig":
            var data: [String: Any] = ["antiMITMAttackData": ["devicePubKeyMod": "fixture", "devicePubKeyExp": "fixture", "challenge": "fixture", "enable": 0]]
            if mode != "malformed" { data["isLogin"] = mode == "logged-out" ? 0 : 1 }
            if mode == "unknown" { data["isLogin"] = 2 }
            payload = data
        case "/passport/v1/user/onlineInfo": payload = ["username": "fixture-user"]
        case "/controller/v1/user/clientResource": payload = [:]
        default: client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["code": 0, "data": payload]))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
