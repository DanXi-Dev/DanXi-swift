import XCTest
import Foundation
@testable import UISAuthentication
@testable import UISAuthenticationUI

/// In-process URLProtocol only: never sends a real code or starts a server.
final class UISDeliveryTests: XCTestCase {
    static let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aO1sAAAAASUVORK5CYII="

    override func setUp() {
        super.setUp()
        IdentityStub.reset()
    }

    private func flow(_ handler: @escaping (URLRequest) throws -> [String: Any]) -> (UISAuthorization, UISChallenge) {
        IdentityStub.handler = handler
        var pending = UISPending(lck: "test-lock", entityID: "test-entity", chain: "first", username: "test-user")
        let challenge = try! pending.applySecond(["moduleCodes": ["userAndSms", "userAndMail", "qr"],
            "authChainCode": "second", "userName": "test-user", "requestNumber": "42",
            "mobile": "138****1234", "mail": "t***@example.test"])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IdentityStub.self]
        return (UISAuthorization(configuration: configuration, pending: pending), challenge)
    }

    private func puzzleResponse() -> [String: Any] {
        ["code": "200", "data": ["token": "test-puzzle", "originalImageBase64": Self.png, "jigsawImageBase64": Self.png]]
    }

    func testBeginWithExistingSSOGoesDirectlyToNativeVerification() async throws {
        let (flow, _) = flow { request in
            switch request.url!.path {
            case "/idp/login": return [:]
            case "/idp/authn/queryAuthMethods":
                return ["code": 200, "requestType": "policy_type", "userName": "test-user", "requestNumber": "17",
                    "lck": "test-lock", "entityId": "vpn", "mobile": "138****1234", "data": [
                        ["moduleCodes": ["userAndSms"], "authChainCode": "sms-chain"],
                        ["moduleCodes": ["userAndMail"], "authChainCode": "mail-chain"]]]
            case "/idp/authn/verifyCodeIsNeed":
                XCTAssertEqual(try IdentityStub.body(request)["chainCode"] as? String, "mail-chain")
                return ["code": 200, "result": false]
            case "/idp/authn/authExecute":
                let body = try IdentityStub.body(request)
                XCTAssertEqual(body["requestType"] as? String, "policy_type")
                XCTAssertEqual(body["authChainCode"] as? String, "mail-chain")
                XCTAssertEqual(body["requestNumber"] as? String, "17")
                XCTAssertNil((body["authPara"] as? [String: Any])?["password"])
                return ["code": 4300]
            default: XCTFail("Must not submit password or send any code"); return [:]
            }
        }
        let result = try await flow.begin(url: URL(string: "https://id.fudan.edu.cn/idp/login#/login?lck=test-lock&entityId=vpn")!,
            callback: URL(string: "https://vpn.fudan.edu.cn/callback")!, username: "test-user", password: "unused-fixture")
        guard case .verification(let challenge) = result else { return XCTFail("Expected native verification") }
        XCTAssertEqual(challenge.methods, [.sms, .email])
        _ = try await flow.verificationImage(challenge: challenge.id, method: .email)
        do { _ = try await flow.submit(challenge: challenge.id, method: .email, code: "fixture"); XCTFail() }
        catch UISFailure.rejected(4300) { }
        XCTAssertEqual(IdentityStub.paths, ["/idp/login", "/idp/authn/queryAuthMethods", "/idp/authn/verifyCodeIsNeed", "/idp/authn/authExecute"])
    }

    func testBootstrapServerRejectionIsNotReportedAsPasswordParsingFailure() async throws {
        let (flow, _) = flow { request in request.url!.path == "/idp/login" ? [:] : ["code": 4339] }
        do {
            _ = try await flow.begin(url: URL(string: "https://id.fudan.edu.cn/idp/login#/login?lck=test-lock&entityId=vpn")!,
                callback: URL(string: "https://vpn.fudan.edu.cn/callback")!, username: "test-user", password: "unused-fixture")
            XCTFail()
        } catch UISFailure.rejected(4339) { }
        XCTAssertEqual(IdentityStub.paths.count, 2)
    }

    func testPasswordModuleCodesSelectsOnlyFirstAuthenticationStep() async throws {
        let (flow, _) = flow { request in
            switch request.url!.path {
            case "/idp/login": return [:]
            case "/idp/authn/queryAuthMethods":
                return ["code": 200, "requestType": "chain_type", "data": [
                    ["moduleCodes": ["userAndSms", "userAndPwd"], "authChainCode": "must-not-skip"],
                    ["moduleCodes": ["userAndPwd"], "authChainCode": "password-chain"]]]
            case "/idp/authn/getJsPublicKey": return [:] // Stop before any password submission.
            default: XCTFail("Unexpected password submission"); return [:]
            }
        }
        do {
            _ = try await flow.begin(url: URL(string: "https://id.fudan.edu.cn/idp/login#/login?lck=test-lock&entityId=vpn")!,
                callback: URL(string: "https://vpn.fudan.edu.cn/callback")!, username: "test-user", password: "unused-fixture")
            XCTFail()
        } catch UISFailure.incompatible("public key") { }
        XCTAssertEqual(IdentityStub.paths.last, "/idp/authn/getJsPublicKey")
    }

    func testBootstrapAuthorizedRedirectReturnsCallbackWithoutConsumingIt() async throws {
        let target = "https://vpn.fudan.edu.cn/callback?state=fixture&code=fixture"
        let (flow, _) = flow { request in
            request.url!.path == "/idp/login" ? [:] : ["code": 4340, "visitUrl": target]
        }
        let result = try await flow.begin(url: URL(string: "https://id.fudan.edu.cn/idp/login#/login?lck=test-lock&entityId=vpn")!,
            callback: URL(string: "https://vpn.fudan.edu.cn/callback?state=fixture")!, username: "test-user", password: "unused-fixture")
        guard case .authorized(let url) = result else { return XCTFail() }
        XCTAssertEqual(url.absoluteString, target)
        XCTAssertEqual(IdentityStub.paths.count, 2)
    }

    func testBootstrapRedirectCannotEscapeIdentityOrExpectedCallback() async throws {
        let (flow, _) = flow { request in
            request.url!.path == "/idp/login" ? [:] : ["code": 4340, "visitUrl": "https://untrusted.test/callback?code=fixture"]
        }
        do {
            _ = try await flow.begin(url: URL(string: "https://id.fudan.edu.cn/idp/login#/login?lck=test-lock&entityId=vpn")!,
                callback: URL(string: "https://vpn.fudan.edu.cn/callback")!, username: "test-user", password: "unused-fixture")
            XCTFail()
        } catch UISFailure.incompatible("redirect origin") { }
        XCTAssertEqual(IdentityStub.paths.count, 2)
    }

    func testPhoneComesFromUniversityAndPreservesMasking() {
        let (_, challenge) = flow { _ in [:] }
        XCTAssertEqual(challenge.mobile, "138****1234")
        XCTAssertEqual(challenge.email, "t***@example.test")
    }

    func testRequestCodeRequiresPuzzleBeforeAnyDelivery() async throws {
        let (flow, challenge) = flow { request in
            if request.url!.path.hasSuffix("checkOpen") { return ["code": "200"] }
            XCTAssertTrue(request.url!.path.hasSuffix("getBlockPuzzle"))
            return self.puzzleResponse()
        }
        guard case .puzzle = try await flow.requestCode(challenge: challenge.id, method: .sms) else { return XCTFail("Expected puzzle") }
        XCTAssertEqual(IdentityStub.paths, ["/idp/captcha/checkOpen", "/idp/captcha/getBlockPuzzle"])
    }

    func testRejectedDeliveryIsNotSuccessAndTokenCannotBeReused() async throws {
        let (flow, challenge) = flow { request in
            if request.url!.path.hasSuffix("getBlockPuzzle") { return self.puzzleResponse() }
            XCTAssertEqual(request.url!.path, "/idp/authn/sendSmsMsg")
            let body = try IdentityStub.body(request)
            XCTAssertEqual(body["loginName"] as? String, "test-user")
            XCTAssertEqual(body["lck"] as? String, "test-lock")
            XCTAssertEqual(body["token"] as? String, "test-puzzle")
            let point = try JSONSerialization.jsonObject(with: Data((body["pointJson"] as! String).utf8)) as! [String: Int]
            XCTAssertEqual(point, ["x": 100, "y": 5])
            return ["code": "4301", "message": "滑块校验失败"]
        }
        let puzzle = try await flow.refreshPuzzle(challenge: challenge.id, method: .sms)
        do {
            _ = try await flow.solvePuzzle(challenge: challenge.id, puzzleID: puzzle.id, x: 100)
            XCTFail("Rejected send must throw")
        } catch UISFailure.deliveryRejected(let code, let message) {
            XCTAssertEqual(code, 4301); XCTAssertEqual(message, "滑块校验失败")
        }
        do {
            _ = try await flow.solvePuzzle(challenge: challenge.id, puzzleID: puzzle.id, x: 100)
            XCTFail("Consumed token must not be reused")
        } catch UISFailure.expired { }
        XCTAssertEqual(IdentityStub.paths.filter { $0.hasSuffix("sendSmsMsg") }.count, 1)
    }

    func testTimeoutDoesNotReplayDelivery() async throws {
        let (flow, challenge) = flow { request in
            if request.url!.path.hasSuffix("getBlockPuzzle") { return self.puzzleResponse() }
            throw URLError(.timedOut)
        }
        let puzzle = try await flow.refreshPuzzle(challenge: challenge.id, method: .sms)
        do {
            _ = try await flow.solvePuzzle(challenge: challenge.id, puzzleID: puzzle.id, x: 100)
            XCTFail("Expected timeout")
        } catch UISFailure.deliveryUncertain(let code) { XCTAssertEqual(code, URLError.timedOut.rawValue) }
        XCTAssertEqual(IdentityStub.paths.filter { $0.hasSuffix("sendSmsMsg") }.count, 1)
    }

    func testCooldownIsNotAnotherSuccessfulSendAndMethodsAreIndependent() async throws {
        let (flow, challenge) = flow { request in
            if request.url!.path.hasSuffix("checkOpen") { return ["code": "201"] }
            return ["code": "200", "data": ["coolingTime": 60]]
        }
        guard case .sent = try await flow.requestCode(challenge: challenge.id, method: .sms) else { return XCTFail() }
        guard case .cooldown = try await flow.requestCode(challenge: challenge.id, method: .sms) else { return XCTFail() }
        guard case .sent = try await flow.requestCode(challenge: challenge.id, method: .email) else { return XCTFail() }
        XCTAssertEqual(IdentityStub.paths.filter { $0.hasSuffix("sendSmsMsg") }.count, 1)
        XCTAssertEqual(IdentityStub.paths.filter { $0.hasSuffix("sendMailMsg") }.count, 1)
    }

    func testQRIsDecodedImageNotEncodedAgain() throws {
        XCTAssertEqual(try UISProtocol.qrImage("data:image/png;base64," + Self.png), Data(base64Encoded: Self.png))
        for value in ["https://untrusted.test/code.png", "data:image/svg+xml;base64,PHN2Zz4=", "data:image/png;base64,broken", "data:image/png;base64,"] {
            XCTAssertThrowsError(try UISProtocol.qrImage(value))
        }
    }

    @MainActor func testMethodSwitchClearsSentMessageAndDisplaysOriginalQRBitmap() async throws {
        let (flow, challenge) = flow { request in
            if request.url!.path.hasSuffix("getAuthQr") {
                return ["code": "200", "data": ["qrMsg": "data:image/png;base64," + Self.png, "qrToken": "test-qr"]]
            }
            return ["code": "4300"] // Finish polling without a real login.
        }
        let model = VerificationModel(flow: flow, challenge: challenge, completion: { _ in XCTFail("No login expected") })
        model.status = "验证码已发送"
        model.method = .qr
        await model.prepare()
        XCTAssertNil(model.status)
        XCTAssertEqual(model.qr?.width, 1)
        XCTAssertFalse(model.error?.contains("QR image") ?? false)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(IdentityStub.paths, ["/idp/authn/getAuthQr", "/idp/authn/authExecute"])
    }

    @MainActor func testPrepareDisablesCodeRequestUntilReady() async throws {
        let started = expectation(description: "Preparation request entered")
        let release = DispatchSemaphore(value: 0)
        let (flow, challenge) = flow { request in
            XCTAssertTrue(request.url!.path.hasSuffix("verifyCodeIsNeed"))
            started.fulfill()
            _ = release.wait(timeout: .now() + 2)
            return ["code": "200", "result": false]
        }
        let model = VerificationModel(flow: flow, challenge: challenge, completion: { _ in })
        let preparation = Task { await model.prepare() }
        await fulfillment(of: [started], timeout: 1)
        XCTAssertTrue(model.busy)
        model.requestCode()
        release.signal()
        await preparation.value
        XCTAssertFalse(model.busy)
        XCTAssertEqual(IdentityStub.paths, ["/idp/authn/verifyCodeIsNeed"])
    }

    @MainActor func testSwitchFromQRCodeCancelsPollBeforePreparingSMS() async throws {
        let polling = expectation(description: "QR poll started")
        let smsReady = expectation(description: "SMS preparation completed")
        let release = DispatchSemaphore(value: 0)
        let (flow, challenge) = flow { request in
            if request.url!.path.hasSuffix("getAuthQr") {
                return ["code": "200", "data": ["qrMsg": "data:image/png;base64," + Self.png, "qrToken": "test-qr"]]
            }
            if request.url!.path.hasSuffix("authExecute") {
                polling.fulfill()
                _ = release.wait(timeout: .now() + 3)
                return ["code": "4300"]
            }
            XCTAssertTrue(request.url!.path.hasSuffix("verifyCodeIsNeed"))
            smsReady.fulfill()
            return ["code": "200", "result": false]
        }
        let model = VerificationModel(flow: flow, challenge: challenge, completion: { _ in XCTFail() })
        model.method = .qr
        let qrPreparation = Task { await model.prepare() }
        await fulfillment(of: [polling], timeout: 1)
        model.method = .sms
        let smsPreparation = Task { await model.prepare() }
        await fulfillment(of: [smsReady], timeout: 1)
        release.signal()
        await qrPreparation.value
        await smsPreparation.value
        XCTAssertNil(model.qr)
        XCTAssertNil(model.error)
        XCTAssertNil(model.status)
        XCTAssertFalse(model.busy)
    }
}

private final class IdentityStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var recorded: [String] = []
    static var handler: ((URLRequest) throws -> [String: Any])!
    private let stateLock = NSLock()
    private var stopped = false
    static var paths: [String] { lock.lock(); defer { lock.unlock() }; return recorded }
    static func reset() { lock.lock(); recorded = []; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.recorded.append(request.url!.path); Self.lock.unlock()
        let handler = Self.handler!
        DispatchQueue.global().async {
            do {
                let object = try handler(self.request)
                let data = try JSONSerialization.data(withJSONObject: object)
                self.stateLock.lock(); let stopped = self.stopped; self.stateLock.unlock()
                guard !stopped else { return }
                self.client?.urlProtocol(self, didReceive: HTTPURLResponse(url: self.request.url!, statusCode: 200,
                    httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch { self.client?.urlProtocol(self, didFailWithError: error) }
        }
    }
    override func stopLoading() { stateLock.lock(); stopped = true; stateLock.unlock() }
    static func body(_ request: URLRequest) throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
}
