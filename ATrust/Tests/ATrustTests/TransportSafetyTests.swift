import XCTest
@testable import ATrust

final class TransportSafetyTests: XCTestCase {
    func testCallbackRejectsAmbiguousSecurityParameters() {
        let base = "https://vpn.example.test/passport/v1/auth/httpsOauth2?sfDomain=id.example.test"
        XCTAssertTrue(ATrustConfiguration.fixture.isCallback(URL(string: base + "&code=test&state=test")!))
        for suffix in ["&sfDomain=elsewhere", "&code=one&code=two", "&state=one&state=two", "#fragment"] {
            XCTAssertFalse(ATrustConfiguration.fixture.isCallback(URL(string: base + suffix)!))
        }
    }

    func testPolicyDenialDoesNotDiscardSession() {
        XCTAssertTrue(ATrustTransport.invalidatesSession(10000004))
        XCTAssertTrue(ATrustTransport.invalidatesSession(75500002))
        XCTAssertFalse(ATrustTransport.invalidatesSession(73600011))
        XCTAssertFalse(ATrustTransport.invalidatesSession(0))
    }

    func testRejectedAuthCompletesWithoutConnectRecord() throws {
        let json = Data(#"{"code":73600011,"message":"refused"}"#.utf8)
        var message = Data([5, 0x81, 0x53, 0]); message.append(ATrustL3Protocol.bigEndian16(UInt16(json.count))); message.append(json)
        let parser = ATrustTcpTunnelHandshakeParser()
        for byte in message { _ = try parser.add(Data([byte])) }
        XCTAssertEqual(parser.response?.authCode, 73600011)
        XCTAssertEqual(parser.response?.connectStatus, -1)
    }

    func testEmptyAndMalformedAuthCannotSucceed() throws {
        let empty = Data([5, 0x81, 0x53, 0, 0, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0])
        XCTAssertNotEqual(try ATrustTcpTunnelProtocol.parseServerResponse(empty).authCode, 0)
        XCTAssertThrowsError(try ATrustTcpTunnelProtocol.parseServerResponse(Data([5, 0x80])))
    }

    func testSignedBytesIncludeEmptySignatureField() throws {
        let request = ATrustTcpTunnelAuthRequest(sid: "test", appId: "test", url: "tcp://test:443", deviceId: "test",
            connectionId: "test", procHash: "test", userName: "test", lang: "en", destAddr: "test:443")
        let data = Data(request.unsignedJsonBytes())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["xRequestSig"] as? String, "")
        let key = Data([1, 2, 3])
        let expected = "CC800892CBFC32CA7CEDF6434C1BCE5091092CBCB18F6832052FFB4291C78310"
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"sid":"test","appId":"test","url":"tcp://test:443","deviceId":"test","connectionId":"test","procHash":"test","userName":"test","rcAppliedInfo":0,"lang":"en","destAddr":"test:443","env":{},"xRequestSig":""}"#)
        XCTAssertEqual(request.signature(signKey: [UInt8](key)), expected)
    }

    func testDNSChecksTransactionAndPointerLoops() throws {
        let query = try CampusDNS.query("forum.fduhole.com")
        var bytes = [UInt8](query)
        bytes[2] = 0x81; bytes[3] = 0x80; bytes[7] = 1
        bytes.append(contentsOf: [0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 10, 1, 2, 3])
        let answer = try CampusDNS.addresses(Data(bytes), query: query)
        XCTAssertEqual(answer.addresses, ["10.1.2.3"])
        XCTAssertEqual(answer.ttl, 60)
        bytes[0] ^= 1
        XCTAssertThrowsError(try CampusDNS.addresses(Data(bytes), query: query))
        bytes[0] ^= 1
        bytes[12] = 0xc0; bytes[13] = 12
        XCTAssertThrowsError(try CampusDNS.addresses(Data(bytes), query: query))
        XCTAssertThrowsError(try CampusDNS.query("bad..example"))
    }
}
