import Foundation

/// University identity only. No dependency on a VPN vendor or a business API.
/// Each flow has its own cookie jar; callers may restore the same account's jar.
public actor UISAuthorization {
    private let session: URLSession
    private let diagnostic: @Sendable (UISDiagnostic) -> Void
    private var callback: URL?
    private var pending: UISPending?
    private var puzzle: (id: UUID, token: String, method: UISMethod)?
    private var retryDates: [UISMethod: Date] = [:]
    private var busy = false
    private var cancelled = false

    public init(cookies: Data? = nil, diagnostic: @escaping @Sendable (UISDiagnostic) -> Void = { _ in }) {
        self.diagnostic = diagnostic
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 120
        session = URLSession(configuration: configuration, delegate: UISRedirects(), delegateQueue: nil)
        if let cookies, let saved = try? JSONDecoder().decode([SavedCookie].self, from: cookies) {
            for entry in saved.prefix(64) {
                if let cookie = entry.cookie { configuration.httpCookieStorage?.setCookie(cookie) }
            }
        }
    }

    // Internal injection boundary for deterministic protocol tests, with no
    // listening test server and no real SMS/email delivery.
    init(configuration: URLSessionConfiguration, pending: UISPending,
         diagnostic: @escaping @Sendable (UISDiagnostic) -> Void = { _ in }) {
        self.diagnostic = diagnostic
        self.pending = pending
        session = URLSession(configuration: configuration, delegate: UISRedirects(), delegateQueue: nil)
    }

    public func codeRetryDate(method: UISMethod) -> Date { retryDates[method] ?? .distantPast }

    deinit { session.invalidateAndCancel() }

    public func savedCookies() throws -> Data {
        try Self.encodeCookies(session.configuration.httpCookieStorage?.cookies ?? [])
    }

    public nonisolated static func encodeCookies(_ cookies: [HTTPCookie]) throws -> Data {
        try JSONEncoder().encode(cookies
            .filter { $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == "id.fudan.edu.cn" }
            .map(SavedCookie.init))
    }

    public func cancel() {
        cancelled = true; pending = nil; puzzle = nil
        session.invalidateAndCancel()
    }

    /// `callback` is supplied by the relying party, never learned from an HTML form.
    /// It is returned to that party without consuming its one-time authorization code.
    public func begin(url: URL, callback: URL, username: String, password: String) async throws -> UISStep {
        try acquire(); defer { busy = false }
        guard UISProtocol.isIdentityURL(url), callback.scheme == "https",
              callback.user == nil, callback.password == nil, callback.port == nil || callback.port == 443 else {
            throw UISFailure.incompatible("authorization origin")
        }
        self.callback = callback
        let first = try await follow(URLRequest(url: url))
        switch first {
        case .callback(let url): return .authorized(url)
        case .page(let data, let url):
            if let form = try UISProtocol.form(data) { return try await finish(form) }
            let parameters = try UISProtocol.parameters(url)
            let methods = try await json("/authn/queryAuthMethods", body: ["lck": parameters.lck, "entityId": parameters.entity])
            if UISProtocol.code(methods) == 4340, let target = methods["visitUrl"] as? String,
               let destination = URL(string: target, relativeTo: UISProtocol.origin)?.absoluteURL {
                // finish/follow only permit the identity origin and the exact
                // relying-party callback, even for this server-directed route.
                return try await finish(URLRequest(url: destination))
            }
            guard UISProtocol.code(methods) == 200 else { throw UISFailure.rejected(UISProtocol.code(methods)) }
            if let type = methods["requestType"] as? String, ["policy_type", "supplement_type"].contains(type) {
                var context = UISPending(lck: parameters.lck, entityID: parameters.entity, chain: "", username: username)
                let challenge = try context.applyPolicy(methods)
                pending = context
                return .verification(challenge)
            }
            guard let items = methods["data"] as? [[String: Any]],
                  let passwordMethod = items.first(where: {
                      ($0["moduleCodes"] as? [String])?.first == "userAndPwd"
                          || ($0["moduleCodes"] == nil && $0["moduleCode"] as? String == "userAndPwd")
                  }),
                  let chain = passwordMethod["authChainCode"] as? String, !chain.isEmpty,
                  methods["requestType"] == nil || methods["requestType"] as? String == "chain_type" else {
                throw UISFailure.incompatible("password method")
            }
            pending = UISPending(lck: parameters.lck, entityID: parameters.entity, chain: chain, username: username)
            let key = try await json("/authn/getJsPublicKey", body: [:])
            guard let encoded = key["data"] as? String else { throw UISFailure.incompatible("public key") }
            let encrypted = try UISProtocol.encrypt(password: password, publicKey: encoded)
            let response = try await json("/authn/authExecute", body: pending!.payload(module: "userAndPwd",
                fields: ["loginName": username, "password": encrypted, "verifyCode": ""]))
            return try await accept(response)
        }
    }

    public func verificationImage(challenge: UUID, method: UISMethod) async throws -> Data? {
        try acquire(); defer { busy = false }
        let pending = try require(challenge, method)
        let value = try await json("/authn/verifyCodeIsNeed", body: ["lang": "zh_CN", "loginName": pending.username,
            "chainCode": pending.chain(for: method.rawValue), "authModuleCode": method.rawValue])
        guard value["result"] as? Bool == true || UISProtocol.scalar(value["result"]) == "1" else { return nil }
        guard let picture = value["pic"] as? String, let data = Self.imageData(picture) else {
            throw UISFailure.incompatible("verification image")
        }
        return data
    }

    /// Called only from an explicit user tap. Never auto-sends SMS/email.
    public func requestCode(challenge: UUID, method: UISMethod) async throws -> UISCodeDelivery {
        try acquire(); defer { busy = false }
        _ = try require(challenge, method)
        guard method == .sms || method == .email else { throw UISFailure.missingMethod }
        if let date = retryDates[method], date > Date() { return .cooldown(retryAt: date) }
        let policy = try await json("/captcha/checkOpen", query: ["type": method == .sms ? "sms" : "mail"])
        if UISProtocol.code(policy) == 200 {
            return .puzzle(try await fetchPuzzle(method: method))
        }
        // This is the official checkOpen contract: non-200 disables the slider.
        // sendSmsMsg/sendMailMsg remain responsible for enforcing server policy.
        return try await sendCode(method: method, point: nil, token: nil)
    }

    public func refreshPuzzle(challenge: UUID, method: UISMethod) async throws -> UISPuzzle {
        try acquire(); defer { busy = false }
        _ = try require(challenge, method)
        guard method == .sms || method == .email else { throw UISFailure.missingMethod }
        return try await fetchPuzzle(method: method)
    }

    private func fetchPuzzle(method: UISMethod) async throws -> UISPuzzle {
        puzzle = nil
        let response = try await json("/captcha/getBlockPuzzle")
        guard UISProtocol.code(response) == 200, let data = response["data"] as? [String: Any],
              let token = data["token"] as? String, !token.isEmpty,
              let background = data["originalImageBase64"] as? String, let piece = data["jigsawImageBase64"] as? String,
              let backgroundData = Self.imageData(background), let pieceData = Self.imageData(piece) else {
            throw UISFailure.incompatible("slider puzzle")
        }
        let id = UUID(); puzzle = (id, token, method)
        return UISPuzzle(id: id, background: backgroundData, piece: pieceData)
    }

    /// x is taken from the user's completed drag in the server's coordinate space.
    public func solvePuzzle(challenge: UUID, puzzleID: UUID, x: Double) async throws -> UISCodeDelivery {
        try acquire(); defer { busy = false }
        guard let puzzle, puzzle.id == puzzleID, x.isFinite, x > 0, x <= 310 else { throw UISFailure.expired }
        _ = try require(challenge, puzzle.method)
        self.puzzle = nil
        let point = String(decoding: try JSONSerialization.data(withJSONObject: ["x": Int(x), "y": 5], options: .sortedKeys), as: UTF8.self)
        return try await sendCode(method: puzzle.method, point: point, token: puzzle.token)
    }

    public func qrCode(challenge: UUID) async throws -> (image: Data, token: String) {
        try acquire(); defer { busy = false }
        let pending = try require(challenge, .qr)
        let response = try await json("/authn/getAuthQr", body: ["entityId": pending.entityID])
        guard UISProtocol.code(response) == 200, let data = response["data"] as? [String: Any],
              let message = data["qrMsg"] as? String, let token = data["qrToken"] as? String,
              !message.isEmpty, !token.isEmpty else { throw UISFailure.incompatible("QR challenge") }
        // qrMsg is an image src (data:image/png;base64,...), not the text
        // encoded by that QR. Encoding it again exceeds QR capacity.
        return (try UISProtocol.qrImage(message), token)
    }

    public func submit(challenge: UUID, method: UISMethod, code: String, imageCode: String = "") async throws -> UISStep {
        try acquire(); defer { busy = false }
        let pending = try require(challenge, method)
        let field: String
        switch method { case .sms: field = "smsCode"; case .email: field = "mailCode"; case .otp: field = "otpCode"; case .qr: field = "qrToken" }
        var fields: [String: Any] = ["loginName": pending.username, field: code]
        if !imageCode.isEmpty { fields["verifyCode"] = imageCode }
        let response = try await json("/authn/authExecute", body: pending.payload(module: method.rawValue, fields: fields), longPoll: method == .qr)
        return try await accept(response)
    }

    private func acquire() throws {
        guard !cancelled else { throw UISFailure.cancelled }
        guard !busy else { throw UISFailure.busy }
        busy = true
    }

    private func require(_ id: UUID, _ method: UISMethod) throws -> UISPending {
        guard let pending, pending.id == id else { throw UISFailure.expired }
        guard pending.methods.contains(method) else { throw UISFailure.missingMethod }
        return pending
    }

    private func sendCode(method: UISMethod, point: String?, token: String?) async throws -> UISCodeDelivery {
        guard let pending else { throw UISFailure.expired }
        let body: [String: Any] = ["loginName": pending.username, "lck": pending.lck,
            "pointJson": point as Any? ?? NSNull(), "token": token as Any? ?? NSNull()]
        let response: [String: Any]
        do { response = try await json(method == .sms ? "/authn/sendSmsMsg" : "/authn/sendMailMsg", body: body) }
        catch let error as URLError where [.timedOut, .networkConnectionLost].contains(error.code) {
            throw UISFailure.deliveryUncertain(error.code.rawValue)
        }
        guard UISProtocol.code(response) == 200 else {
            let message = (response["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UISFailure.deliveryRejected(UISProtocol.code(response),
                message?.isEmpty == false ? String(message!.prefix(300)) : "学校拒绝了发送请求，请刷新拼图或换一种验证方式")
        }
        let data = response["data"] as? [String: Any] ?? [:]
        let seconds = Double(UISProtocol.scalar(data["coolingTime"]) ?? "") ?? 60
        let retryAt = Date().addingTimeInterval(max(1, min(seconds, 3600)))
        retryDates[method] = retryAt
        return .sent(retryAt: retryAt)
    }

    private func accept(_ response: [String: Any]) async throws -> UISStep {
        guard UISProtocol.code(response) == 200 else { throw UISFailure.rejected(UISProtocol.code(response)) }
        if response["second"] as? Bool == true {
            guard var pending else { throw UISFailure.expired }
            let challenge = try pending.applySecond(response)
            self.pending = pending; puzzle = nil
            return .verification(challenge)
        }
        guard let token = response["loginToken"] as? String, !token.isEmpty else { throw UISFailure.incompatible("login token") }
        var request = URLRequest(url: UISProtocol.origin.appendingPathComponent("/idp/authCenter/authnEngine"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = UISProtocol.encodedForm([URLQueryItem(name: "loginToken", value: token)])
        return try await finish(request)
    }

    private func finish(_ request: URLRequest) async throws -> UISStep {
        var request = request
        for _ in 0..<4 {
            switch try await follow(request) {
            case .callback(let url): pending = nil; puzzle = nil; return .authorized(url)
            case .page(let data, _):
                guard let next = try UISProtocol.form(data) else { throw UISFailure.incompatible("authorization result") }
                request = next
            }
        }
        throw UISFailure.incompatible("authorization loop")
    }

    private enum Navigation { case callback(URL), page(Data, URL) }
    private func follow(_ original: URLRequest) async throws -> Navigation {
        var request = original
        for _ in 0..<12 {
            guard let url = request.url else { throw UISFailure.incompatible("redirect URL") }
            if matchesCallback(url) {
                guard request.httpMethod == nil || request.httpMethod == "GET" else { throw UISFailure.incompatible("callback method") }
                return .callback(url)
            }
            guard UISProtocol.isIdentityURL(url) else { throw UISFailure.incompatible("redirect origin") }
            let (data, response) = try await send(request)
            if [301, 302, 303, 307, 308].contains(response.statusCode) {
                guard let location = response.value(forHTTPHeaderField: "Location"),
                      let target = URL(string: location, relativeTo: url)?.absoluteURL else { throw UISFailure.incompatible("redirect") }
                if [307, 308].contains(response.statusCode) { request.url = target }
                else { request = URLRequest(url: target) }
            } else {
                guard response.statusCode == 200 else { throw UISFailure.rejected(response.statusCode) }
                return .page(data, url)
            }
        }
        throw UISFailure.incompatible("redirect loop")
    }

    private func matchesCallback(_ url: URL) -> Bool {
        guard let callback, url.scheme == callback.scheme, url.host == callback.host,
              (url.port ?? 443) == (callback.port ?? 443), url.path == callback.path,
              url.user == nil, url.password == nil, url.fragment == nil else { return false }
        let expected = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let actual = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return expected.allSatisfy { item in actual.filter { $0.name == item.name } == [item] }
    }

    private func json(_ path: String, query: [String: String] = [:], body: [String: Any]? = nil, longPoll: Bool = false) async throws -> [String: Any] {
        var components = URLComponents(url: UISProtocol.origin.appendingPathComponent("/idp" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: components.url!)
        if longPoll { request.timeoutInterval = 100 }
        if let body {
            request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let stage: UISDiagnostic.Stage?
        switch path {
        case "/authn/queryAuthMethods": stage = .methods
        case "/captcha/checkOpen": stage = .policy
        case "/captcha/getBlockPuzzle": stage = .puzzle
        case "/authn/sendSmsMsg": stage = .smsDelivery
        case "/authn/sendMailMsg": stage = .emailDelivery
        case "/authn/getAuthQr": stage = .qrImage
        case "/authn/authExecute": stage = .verification
        default: stage = nil
        }
        let start = ProcessInfo.processInfo.systemUptime
        var httpStatus: Int?
        do {
            let (data, response) = try await send(request)
            httpStatus = response.statusCode
            guard response.statusCode == 200, let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw UISFailure.incompatible("identity response")
            }
            if let stage { diagnostic(UISDiagnostic(stage: stage, httpStatus: httpStatus, resultCode: UISProtocol.code(value),
                errorCode: nil, elapsedMilliseconds: Int((ProcessInfo.processInfo.systemUptime - start) * 1000))) }
            return value
        } catch {
            if let stage { diagnostic(UISDiagnostic(stage: stage, httpStatus: httpStatus, resultCode: nil,
                errorCode: (error as NSError).code, elapsedMilliseconds: Int((ProcessInfo.processInfo.systemUptime - start) * 1000))) }
            throw error
        }
    }

    private func send(_ original: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        guard !cancelled else { throw UISFailure.cancelled }
        var request = original
        request.setValue("DanXi/2.4 UIS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard !cancelled else { throw UISFailure.cancelled }
        guard data.count <= 2 * 1024 * 1024, let response = response as? HTTPURLResponse else { throw UISFailure.incompatible("response size") }
        return (data, response)
    }

    private static func imageData(_ raw: String) -> Data? {
        let encoded = raw.hasPrefix("data:image/") ? String(raw.split(separator: ",", maxSplits: 1).last ?? "") : raw
        guard encoded.count <= 1024 * 1024 else { return nil }
        return Data(base64Encoded: encoded)
    }
}

private final class UISRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

private struct SavedCookie: Codable {
    let name: String, value: String, path: String
    let expires: Date?
    init(_ cookie: HTTPCookie) { name = cookie.name; value = cookie.value; path = cookie.path; expires = cookie.expiresDate }
    var cookie: HTTPCookie? {
        if let expires, expires <= Date() { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [.domain: "id.fudan.edu.cn", .path: path, .name: name, .value: value, .secure: "TRUE"]
        if let expires { properties[.expires] = expires }
        return HTTPCookie(properties: properties)
    }
}
