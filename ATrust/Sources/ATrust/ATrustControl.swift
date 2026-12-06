import Foundation
import CryptoKit
import Security

public enum ATrustFailure: Error, LocalizedError {
    case invalidResponse(String), gateway(String, Int), interactionRequired(String), unauthorizedResource
    public var errorDescription: String? {
        switch self {
        case .invalidResponse(let phase): return "校园接入响应不兼容（\(phase)）。"
        case .gateway(let phase, let code): return "校园接入失败（\(phase)，\(code)）。"
        case .interactionRequired(let phase): return "需要完成校园验证（\(phase)）。"
        case .unauthorizedResource: return "校园 VPN 未授权访问该服务。"
        }
    }
}

public struct ATrustAuthorization: Sendable {
    public let id: UUID
    public let url: URL
}

public struct ATrustSession: Sendable {
    let configuration: ATrustConfiguration
    let sid: String
    let username: String
    let deviceID: String
    let connectionID: String
    let signKey: Data
    let resourceData: Data
    let certificateDigests: [String]
}

/// Owns the gateway session, never the community account or its tokens.
/// TLS validation uses system defaults, including on the OAuth callback.
public actor ATrustControl {
    public nonisolated let configuration: ATrustConfiguration
    private var gateway: URL { configuration.gateway }
    private let deviceID: String
    private let session: URLSession
    private let redirects = StopRedirects()
    private var csrf = ""
    private var signKey = Data()
    private var certificateDigests: [String] = []
    private var pending: ATrustAuthorization?
    private let platform: String
    public init(configuration: ATrustConfiguration, deviceID: String, platform: String = "iOS") {
        self.init(configuration: configuration, deviceID: deviceID, platform: platform, sessionConfiguration: .ephemeral)
    }
    init(configuration: ATrustConfiguration, deviceID: String, platform: String = "iOS", sessionConfiguration: URLSessionConfiguration) {
        self.configuration = configuration
        self.deviceID = deviceID
        self.platform = platform
        sessionConfiguration.timeoutIntervalForRequest = 20
        sessionConfiguration.timeoutIntervalForResource = 30
        session = URLSession(configuration: sessionConfiguration, delegate: redirects, delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    public func begin() async throws -> ATrustAuthorization {
        let data = try await config(needTicket: true)
        guard let servers = data["authServerInfoList"] as? [[String: Any]],
              let match = servers.first(where: { ($0["authType"] as? String) == "auth/httpsOauth2" && ($0["loginDomain"] as? String) == configuration.identityHost }),
              let rawURL = match["loginUrl"] as? String, let url = URL(string: rawURL),
              url.scheme == "https", url.host == configuration.identityHost, url.port == nil || url.port == 443,
              url.user == nil, url.password == nil, url.fragment == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = components.queryItems, Set(query.map(\.name)).count == query.count,
              components.queryItems?.first(where: { $0.name == "client_id" })?.value == configuration.oauthClientID,
              let redirect = components.queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
              let callback = URL(string: redirect), configuration.isCallback(callback) else {
            throw ATrustFailure.invalidResponse("authorization")
        }
        let authorization = ATrustAuthorization(id: UUID(), url: url)
        pending = authorization
        return authorization
    }

    public func restore(_ data: Data) async throws -> ATrustSession {
        try ATrustSavedSession.restore(data, deviceID: deviceID, storage: session.configuration.httpCookieStorage, gateway: gateway)
        let value = try await config()
        guard let isLogin = value["isLogin"] as? Int, [0, 1].contains(isLogin) else { throw ATrustFailure.invalidResponse("login state") }
        guard isLogin == 1 else { throw ATrustFailure.interactionRequired("identity") }
        return try await finish()
    }

    public func savedState() throws -> Data {
        try ATrustSavedSession.encode(deviceID: deviceID, storage: session.configuration.httpCookieStorage, gateway: gateway)
    }

    public func complete(_ authorization: ATrustAuthorization, callback: URL) async throws -> ATrustSession {
        guard pending?.id == authorization.id, configuration.isCallback(callback),
              let queries = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems,
              queries.first(where: { $0.name == "code" })?.value?.isEmpty == false else {
            throw ATrustFailure.invalidResponse("callback")
        }
        let expectedState = URLComponents(url: authorization.url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "state" })?.value
        let returnedState = queries.first(where: { $0.name == "state" })?.value
        guard expectedState == nil || expectedState == returnedState else { throw ATrustFailure.invalidResponse("state") }
        pending = nil
        let (_, response) = try await send(url: callback)
        guard response.statusCode == 302,
              let location = response.value(forHTTPHeaderField: "Location"),
              let url = URL(string: location, relativeTo: gateway)?.absoluteURL,
              url.scheme == "https", url.host == gateway.host, url.path == "/portal/shortcut.html",
              let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "data" })?.value,
              let payload = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let ticket = payload["ticket"] as? String, !ticket.isEmpty else {
            throw ATrustFailure.invalidResponse("oauth exchange")
        }
        _ = try await config(mod: true)
        let report: [String: Any] = ["ticket": ticket, "deviceId": deviceID,
            "env": ["endpoint": ["device_id": deviceID, "device": ["type": "browser"], "mac_addresses": [] as [String]]]]
        _ = try await json("/controller/v1/public/reportEnv", body: report, signed: true)
        var next = "auth/authCheck"
        for _ in 0..<8 {
            let value: [String: Any]
            switch next {
            case "": return try await finish()
            case "auth/authCheck", "auth/accessCheck":
                value = try await json("/passport/v1/" + next)
            case "auth/bindAuthDevice":
                // Register this client only; never evict another user's device.
                value = try await json("/passport/v1/" + next, body: ["unbindList": "", "reason": ""])
            default: throw ATrustFailure.interactionRequired(next)
            }
            next = value["nextService"] as? String ?? ""
            if next.isEmpty, let steps = value["nextServiceList"] as? [[String: Any]], !steps.isEmpty {
                next = steps[0]["authType"] as? String ?? "unsupported"
            }
        }
        throw ATrustFailure.invalidResponse("authentication loop")
    }

    private func finish() async throws -> ATrustSession {
        let info = try await json("/passport/v1/user/onlineInfo")
        guard let username = info["username"] as? String, !username.isEmpty else {
            throw ATrustFailure.invalidResponse("online identity")
        }
        let resource = try await json("/controller/v1/user/clientResource", body: ["resourceType":
            ["sdpPolicy": [:], "appList": [:], "featureCenter": [:],
             "uemSpace": ["params": ["action": "login"]]]])
        guard let sid = session.configuration.httpCookieStorage?.cookies(for: gateway)?.first(where: { $0.name == "sid" })?.value,
              !sid.isEmpty else { throw ATrustFailure.invalidResponse("session") }
        return ATrustSession(configuration: configuration, sid: sid, username: username, deviceID: deviceID,
            connectionID: UUID().uuidString.replacingOccurrences(of: "-", with: "").uppercased(),
            signKey: signKey, resourceData: try JSONSerialization.data(withJSONObject: resource), certificateDigests: certificateDigests)
    }

    private func config(mod: Bool = false, needTicket: Bool = false) async throws -> [String: Any] {
        var extra: [String: String] = [:]
        if mod { extra["mod"] = "1" }
        if needTicket { extra["needTicket"] = "1" }
        let data = try await json("/passport/v1/public/authConfig", extra: extra)
        csrf = data["csrfToken"] as? String ?? (data["security"] as? [String: Any])?["csrfToken"] as? String ?? ""
        guard let anti = data["antiMITMAttackData"] as? [String: Any],
              let modulus = anti["devicePubKeyMod"] as? String, let exponent = anti["devicePubKeyExp"] as? String,
              let challenge = anti["challenge"] as? String else { throw ATrustFailure.invalidResponse("signing material") }
        // This deployment currently disables its extra anti-MITM handshake.
        // Unknown enabled policy fails closed; system TLS always remains active.
        guard (anti["enable"] as? Int ?? 0) == 0 else { throw ATrustFailure.invalidResponse("gateway security policy") }
        let first = Data(SHA256.hash(data: Data((modulus + exponent + "3uW5IEy8KwDaOMK8uw1TmNr50U3aK1Qdu8b6vopXxGstzan3AJXxVNR6piuKi5Nq").utf8)))
        let second = Data(SHA256.hash(data: Data((first.hex + challenge).utf8)))
        signKey = Data(zip(first, second).map { $0 ^ $1 })
        // authConfig supplies base64 DER certificates, not precomputed hashes.
        certificateDigests = [anti["rsaCert"], anti["sm2encCert"]].compactMap { $0 as? String }
            .compactMap { Data(base64Encoded: $0) }.map { Data(SHA256.hash(data: $0)).hex }
        return data
    }

    private func json(_ path: String, extra: [String: String] = [:], body: [String: Any]? = nil, signed: Bool = false) async throws -> [String: Any] {
        var components = URLComponents(url: gateway.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        var parameters = ["clientType": "SDPClient", "platform": platform, "lang": "zh-CN"]
        parameters.merge(extra) { _, new in new }
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let bytes = try body.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
        let (data, response) = try await send(url: components.url!, body: bytes, signed: signed)
        guard response.statusCode == 200,
              let value = try JSONSerialization.jsonObject(with: data) as? [String: Any], let code = value["code"] as? Int else {
            throw ATrustFailure.invalidResponse(path.components(separatedBy: "/").last ?? "http")
        }
        guard code == 0 else { throw ATrustFailure.gateway(path.components(separatedBy: "/").last ?? "http", code) }
        return value["data"] as? [String: Any] ?? [:]
    }

    private func send(url: URL, body: Data? = nil, signed: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard url.scheme == "https", url.host == gateway.host, url.port == nil || url.port == 443 else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue(configuration.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json;charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(csrf, forHTTPHeaderField: "x-csrf-token")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "x-sdp-traceid")
        request.setValue(Data(gateway.host!.utf8).base64EncodedString(), forHTTPHeaderField: "x-sdp-rid")
        let env = try JSONSerialization.data(withJSONObject: ["deviceId": deviceID])
        request.setValue(env.base64EncodedString(), forHTTPHeaderField: "x-sdp-env")
        if signed {
            let path = url.path + (url.query.map { "?" + $0 } ?? "")
            var input = Data(path.utf8); input.append(body ?? Data())
            let signature = Data(HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: signKey))).hex
            request.setValue(signature, forHTTPHeaderField: "X-Request-Sig")
        }
        let (data, response) = try await session.data(for: request)
        guard data.count < 4 * 1024 * 1024, let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

private final class StopRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

extension Data {
    var hex: String { map { String(format: "%02X", $0) }.joined() }
}
