import Foundation
import XCTest
@testable import CampusNetwork

final class CampusHTTPClientTests: XCTestCase {
    private actor Transport: CampusHTTPTransport {
        nonisolated let route: CampusRoute = .embedded
        var requests: [URLRequest] = []
        let result: Result<(Data, URLResponse), Error>
        init(_ result: Result<(Data, URLResponse), Error>) { self.result = result }
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            requests.append(request)
            return try result.get()
        }
    }

    private func request(_ method: String = "GET", host: String = "forum.fduhole.com", path: String = "/api/holes") -> URLRequest {
        var request = URLRequest(url: URL(string: "https://\(host)\(path)?cursor=a%2Bb")!)
        request.httpMethod = method
        request.setValue("Bearer TEST", forHTTPHeaderField: "Authorization")
        if !["GET", "HEAD"].contains(method) { request.httpBody = Data("TEST_BODY".utf8) }
        return request
    }

    private func response(status: Int = 200, mime: String = "application/json") -> (Data, URLResponse) {
        (Data("{}".utf8), HTTPURLResponse(url: request().url!, statusCode: status, httpVersion: nil,
                                         headerFields: ["Content-Type": mime])!)
    }

    func testBusinessRequestsReachProviderUnchangedExactlyOnce() async throws {
        for method in ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"] {
            let transport = Transport(.success(response()))
            let client = CampusHTTPClient(transport: transport)
            let original = request(method)
            _ = try await client.data(for: original, expectsJSON: true)
            let received = await transport.requests
            XCTAssertEqual(received.count, 1, "No preflight, fallback or renewal request")
            XCTAssertEqual(received.first, original, "URL, query, method, body and bearer must be preserved")
            XCTAssertEqual(client.route, .embedded)
        }
    }

    func testEveryNetworkFailureStopsWithoutReplay() async throws {
        for method in ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"] {
            for code in [URLError.Code.timedOut, .networkConnectionLost, .secureConnectionFailed,
                         .serverCertificateUntrusted, .cannotFindHost, .badServerResponse] {
                let transport = Transport(.failure(URLError(code)))
                do {
                    _ = try await CampusHTTPClient(transport: transport).data(for: request(method))
                    XCTFail("Expected connection failure")
                } catch let error as CampusNetworkFailure {
                    XCTAssertEqual(error.code, code.rawValue)
                }
                let count = await transport.requests.count
                XCTAssertEqual(count, 1, "\(method) \(code): never automatically re-send")
            }
        }
    }

    func testAmbiguousMutationExplainsUncertainOutcome() async throws {
        let transport = Transport(.failure(URLError(.timedOut)))
        do {
            _ = try await CampusHTTPClient(transport: transport).data(for: request("POST"))
            XCTFail("Expected failure")
        } catch let error as CampusNetworkFailure {
            XCTAssertTrue(error.submissionUncertain)
            XCTAssertEqual((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError,
                           NSError(domain: NSURLErrorDomain, code: -1001))
        }
    }

    func testSideEffectGETUsesMutationPolicy() async throws {
        let email = request(host: "auth.fduhole.com", path: "/api/verify/email")
        XCTAssertFalse(CampusHTTPClient.isReadOnly(email))
        let transport = Transport(.failure(URLError(.networkConnectionLost)))
        do {
            _ = try await CampusHTTPClient(transport: transport).data(for: email)
            XCTFail("Expected failure")
        } catch let error as CampusNetworkFailure { XCTAssertTrue(error.submissionUncertain) }
        let count = await transport.requests.count
        XCTAssertEqual(count, 1)
    }

    func testJSONContractRejectsHTMLWithoutRenewingOrReplaying() async throws {
        for method in ["GET", "POST"] {
            let transport = Transport(.success(response(mime: "text/html")))
            do {
                _ = try await CampusHTTPClient(transport: transport).data(for: request(method), expectsJSON: true)
                XCTFail("A login page cannot masquerade as API success")
            } catch let error as CampusNetworkFailure {
                XCTAssertEqual(error.code, URLError.badServerResponse.rawValue)
                XCTAssertEqual(error.submissionUncertain, method == "POST")
            }
            let count = await transport.requests.count
            XCTAssertEqual(count, 1)
        }
    }

    func testClassroomHTMLAndBusinessAuthErrorsAreReturnedToCaller() async throws {
        for result in [response(mime: "text/html"), response(status: 401), response(status: 403)] {
            let transport = Transport(.success(result))
            let received = try await CampusHTTPClient(transport: transport).data(for: request())
            XCTAssertEqual((received.1 as? HTTPURLResponse)?.statusCode,
                           (result.1 as? HTTPURLResponse)?.statusCode)
            let count = await transport.requests.count
            XCTAssertEqual(count, 1)
        }
    }

    func testCancellationRemainsCancellation() async throws {
        let transport = Transport(.failure(URLError(.cancelled)))
        do {
            _ = try await CampusHTTPClient(transport: transport).data(for: request("POST"))
            XCTFail("Expected cancellation")
        } catch let error as URLError { XCTAssertEqual(error.code, .cancelled) }
        let count = await transport.requests.count
        XCTAssertEqual(count, 1)
    }

    func testAlreadyCancelledTaskNeverSends() async throws {
        let transport = Transport(.success(response()))
        let client = CampusHTTPClient(transport: transport)
        let original = request("POST")
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.data(for: original)
        }
        do { _ = try await operation.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        let count = await transport.requests.count
        XCTAssertEqual(count, 0)
    }

    func testScopeExcludesLookalikesCredentialsAndNonstandardPorts() {
        for url in ["https://forum.fduhole.com/api", "https://auth.fduhole.com:443/api", "https://danke.fduhole.com/api",
                    "https://image.fduhole.com/a.jpg", "http://10.64.130.6/?b=H2"] {
            XCTAssertTrue(CampusHTTPClient.handles(URL(string: url)!))
        }
        for url in ["https://forum.fduhole.com.evil.example/api", "http://forum.fduhole.com/api",
                    "https://forum.fduhole.com:8443/api", "https://user:pass@forum.fduhole.com/api",
                    "http://10.64.130.7/", "https://example.com/", "https://id.fudan.edu.cn/"] {
            XCTAssertFalse(CampusHTTPClient.handles(URL(string: url)!))
        }
    }

    func testActualDefaultProviderReportsOnlySystemRoute() {
        XCTAssertEqual(CampusHTTPClient().route, .system)
    }

    func testUpgradeRemovesOnlyRetiredStateAndPreservesUIS() throws {
        let suite = "CampusNetworkTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cookies = try XCTUnwrap(URLSessionConfiguration.ephemeral.httpCookieStorage)
        XCTAssertFalse(cookies === HTTPCookieStorage.shared)
        for host in ["webvpn.fudan.edu.cn", "id.fudan.edu.cn", "forum.fduhole.com"] {
            cookies.setCookie(try XCTUnwrap(HTTPCookie(properties: [
                .domain: host, .path: "/", .name: "TEST", .value: "LOCAL_TEST_ONLY"
            ])))
        }
        defaults.set(true, forKey: "enable-webvpn")
        defaults.set("direct", forKey: "community-route-mode")
        defaults.set(Data(), forKey: "webvpn-cookies")
        defaults.set("PRESERVE", forKey: "fdutools-test")
        LegacyStateMigration.run(defaults: defaults, cookies: cookies)
        XCTAssertNil(defaults.object(forKey: "enable-webvpn"))
        XCTAssertNil(defaults.object(forKey: "community-route-mode"))
        XCTAssertNil(defaults.object(forKey: "webvpn-cookies"))
        XCTAssertEqual(defaults.string(forKey: "fdutools-test"), "PRESERVE")
        XCTAssertEqual(Set((cookies.cookies ?? []).map(\.domain)), ["id.fudan.edu.cn", "forum.fduhole.com"])
    }
}
