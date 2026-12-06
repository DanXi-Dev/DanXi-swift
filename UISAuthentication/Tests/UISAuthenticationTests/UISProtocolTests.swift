import XCTest
@testable import UISAuthentication

final class UISProtocolTests: XCTestCase {
    private func policy(_ type: String = "policy_type") -> [String: Any] {
        ["code": 200, "requestType": type, "userName": "test-user", "requestNumber": 17,
         "lck": "test-lock", "entityId": "vpn", "mobile": "138****1234", "data": [
            ["moduleCodes": ["userAndSms", "userAndOtp"], "authChainCode": "sms-chain"],
            ["moduleCodes": ["userAndMail"], "authChainCode": "mail-chain"]]]
    }

    func testRestoredSessionPolicyKeepsEachAlternativeChain() throws {
        var context = UISPending(lck: "test-lock", entityID: "vpn", chain: "", username: "test-user")
        let challenge = try context.applyPolicy(policy())
        XCTAssertEqual(challenge.methods, [.sms, .email]) // Never skip SMS to reach OTP in that chain.
        XCTAssertEqual(challenge.mobile, "138****1234")
        let payload = context.payload(module: "userAndMail", fields: ["mailCode": "fixture"])
        XCTAssertEqual(payload["authChainCode"] as? String, "mail-chain")
        XCTAssertEqual(payload["requestType"] as? String, "policy_type")
        XCTAssertEqual(payload["requestNumber"] as? String, "17")
        XCTAssertEqual(context.chain(for: "userAndSms"), "sms-chain")
    }

    func testSupplementationOffersOnlyFirstChainsModules() throws {
        var context = UISPending(lck: "test-lock", entityID: "vpn", chain: "", username: "test-user")
        let challenge = try context.applyPolicy(policy("supplement_type"))
        XCTAssertEqual(challenge.methods, [.sms, .otp])
        XCTAssertEqual(context.payload(module: "userAndOtp", fields: [:])["requestType"] as? String, "supplement_type")
        XCTAssertEqual(context.chain(for: "userAndOtp"), "sms-chain")
    }

    func testPolicyCannotReuseAnotherAccountOrAuthorizationContext() {
        for (field, value) in [("userName", "other-user"), ("lck", "other-lock"), ("entityId", "other-app"), ("requestType", "unknown")] {
            var context = UISPending(lck: "test-lock", entityID: "vpn", chain: "", username: "test-user")
            var response = policy(); response[field] = value
            XCTAssertThrowsError(try context.applyPolicy(response))
            XCTAssertTrue(context.methods.isEmpty)
        }
    }

    func testNextPolicyStepReplacesOldAlternativeChains() throws {
        var context = UISPending(lck: "test-lock", entityID: "vpn", chain: "", username: "test-user")
        _ = try context.applyPolicy(policy())
        _ = try context.applySecond(["moduleCodes": ["userAndOtp"], "authChainCode": "next-step", "userName": "test-user", "requestNumber": 18])
        let payload = context.payload(module: "userAndOtp", fields: [:])
        XCTAssertEqual(payload["requestType"] as? String, "policy_type")
        XCTAssertEqual(payload["authChainCode"] as? String, "next-step")
        XCTAssertEqual(payload["requestNumber"] as? String, "18")
    }

    func testServerOfferedMethodsAndRequestNumberArePreserved() throws {
        var context = UISPending(lck: "test-lock", entityID: "test-entity", chain: "password", username: "test-user")
        let challenge = try context.applySecond(["moduleCodes": ["userAndSms", "userAndOtp", "unrecognized"],
            "authChainCode": "second-chain", "userName": "test-user", "requestNumber": 42])
        XCTAssertEqual(challenge.methods, [.sms, .otp])
        let payload = context.payload(module: UISMethod.otp.rawValue, fields: ["otpCode": "123456"])
        XCTAssertEqual(payload["requestNumber"] as? String, "42")
        XCTAssertEqual(payload["authChainCode"] as? String, "second-chain")
        XCTAssertNil(payload["password"])
    }

    func testSecondFactorCannotSwitchIdentityOrInventMethods() {
        var context = UISPending(lck: "test", entityID: "test", chain: "test", username: "first")
        XCTAssertThrowsError(try context.applySecond(["moduleCodes": ["userAndSms"], "authChainCode": "x", "userName": "second", "requestNumber": "1"]))
        XCTAssertThrowsError(try context.applySecond(["moduleCodes": ["unknown"], "authChainCode": "x", "userName": "first", "requestNumber": "1"]))
    }

    func testIdentityOriginAndFormEncoding() throws {
        for value in ["http://id.fudan.edu.cn", "https://id.fudan.edu.cn.attacker.test", "https://user@id.fudan.edu.cn", "https://id.fudan.edu.cn:444"] {
            XCTAssertFalse(UISProtocol.isIdentityURL(URL(string: value)!))
        }
        let form = try XCTUnwrap(UISProtocol.form(Data("<form id='logon' action='/idp/result' method='post'><input name='code' value='a+b&amp;c'></form>".utf8)))
        XCTAssertEqual(String(decoding: form.httpBody!, as: UTF8.self), "code=a%2Bb%26c")
    }

    func testMalformedRSAKeyIsRejected() {
        for bytes: [UInt8] in [[], [0x30, 0], [0x30, 0x84, 0xff], [0x30, 3, 0x03, 2, 0]] {
            XCTAssertThrowsError(try UISProtocol.rsaSequence(Data(bytes)))
        }
    }
}
