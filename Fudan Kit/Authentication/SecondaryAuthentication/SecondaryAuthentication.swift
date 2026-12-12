import Foundation

/// Holds the university challenge while the user completes secondary authentication.
public actor SecondaryAuthentication {
    private let session: URLSession
    private let service: URL
    private let credential: Credential
    public nonisolated let username: String
    private var pending: PendingChallenge?
    private var puzzle: (id: UUID, token: String, method: Method)?
    private var retryDates: [Method: Date] = [:]
    private var busy = false
    private var cancelled = false

    init(service: URL, credential: Credential, configuration: URLSessionConfiguration = .default) {
        self.service = service
        self.credential = credential
        username = credential.username
        session = URLSession(configuration: configuration, delegate: AuthenticationRedirectDelegate(), delegateQueue: nil)
    }

    public func codeRetryDate(method: Method) -> Date { retryDates[method] ?? .distantPast }

    deinit { session.invalidateAndCancel() }

    public func cancel() {
        cancelled = true; pending = nil; puzzle = nil
        session.invalidateAndCancel()
    }

    public func begin() async throws -> Step {
        let step = try await beginLogin()
        guard case .verification(let challenge) = step, challenge.methods.contains(.otp),
              let key = try OTPKeyStore.load(for: username),
              try await verificationImage(challenge: challenge.id, method: .otp) == nil else { return step }
        do {
            return try await submit(challenge: challenge.id, method: .otp, code: key.code())
        } catch Failure.rejected {
            // Let the user choose another method or remove an outdated local key.
            return step
        }
    }

    /// A key is only proven by an actual OTP challenge. A valid SSO cookie or
    /// password-only login must never be treated as proof of the imported key.
    func beginKeyVerification() async throws -> Challenge {
        guard case .verification(let challenge) = try await beginLogin(),
              challenge.methods.contains(.otp) else {
            throw CampusError.authenticationMessage(
                String(localized: "One-time password verification is unavailable. Try setting up by phone.", bundle: .module)
            )
        }
        return challenge
    }

    private func beginLogin() async throws -> Step {
        try acquire(); defer { busy = false }
        var login = URLComponents(url: AuthenticationAPI.idURL.appendingPathComponent("/authserver/login"), resolvingAgainstBaseURL: false)!
        login.queryItems = [URLQueryItem(name: "service", value: service.absoluteString)]
        let first = try await follow(constructRequest(login.url!))
        switch first {
        case .callback(let url): return try await completeLogin(url)
        case .page(let data, let url):
            let document = try decodeHTMLDocument(data)
            if try document.getElementById("logon") != nil {
                return try await finish(AuthenticationAPI.constructAuthenticationResultRequest(document: document))
            }
            let (lck, entity, result) = try await AuthenticationAPI.loginMethods(url: url, session: session)
            guard let methods = result.dictionaryObject else {
                throw Failure.incompatible(String(localized: "login methods", bundle: .module))
            }
            if responseCode(methods) == 4340, let target = methods["visitUrl"] as? String,
               let destination = URL(string: target, relativeTo: AuthenticationAPI.idURL)?.absoluteURL {
                // finish/follow only permit the identity origin and the exact
                // relying-party callback, even for this server-directed route.
                return try await finish(URLRequest(url: destination))
            }
            guard responseCode(methods) == 200 else { throw Failure.rejected(responseCode(methods)) }
            if let type = methods["requestType"] as? String, ["policy_type", "supplement_type"].contains(type) {
                var context = PendingChallenge(lck: lck, entityID: entity, chain: "", username: username)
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
                throw Failure.incompatible(String(localized: "password method", bundle: .module))
            }
            pending = PendingChallenge(lck: lck, entityID: entity, chain: chain, username: username)
            let parameters = AuthenticationAPI.Parameters(lck: lck, entityId: entity, chainCode: chain)
            let response = try await AuthenticationAPI.submitPassword(parameters: parameters, username: username,
                                                                      password: credential.password, session: session)
            guard let result = response.dictionaryObject else {
                throw Failure.incompatible(String(localized: "password response", bundle: .module))
            }
            return try await accept(result)
        }
    }

    public func verificationImage(challenge: UUID, method: Method) async throws -> Data? {
        try acquire(); defer { busy = false }
        let pending = try require(challenge, method)
        let value = try await json("/authn/verifyCodeIsNeed", body: ["lang": "zh_CN", "loginName": pending.username,
            "chainCode": pending.chain(for: method.rawValue), "authModuleCode": method.rawValue])
        guard value["result"] as? Bool == true || PendingChallenge.scalar(value["result"]) == "1" else { return nil }
        guard let picture = value["pic"] as? String, let data = Self.imageData(picture) else {
            throw Failure.incompatible(String(localized: "verification image", bundle: .module))
        }
        return data
    }

    /// Called only from an explicit user tap. Never auto-sends SMS/email.
    public func requestCode(challenge: UUID, method: Method) async throws -> CodeDelivery {
        try acquire(); defer { busy = false }
        _ = try require(challenge, method)
        guard method == .sms || method == .email else { throw Failure.missingMethod }
        if let date = retryDates[method], date > Date() { return .cooldown(retryAt: date) }
        let policy = try await json("/captcha/checkOpen", query: ["type": method == .sms ? "sms" : "mail"])
        if responseCode(policy) == 200 {
            return .puzzle(try await fetchPuzzle(method: method))
        }
        // This is the official checkOpen contract: non-200 disables the slider.
        // sendSmsMsg/sendMailMsg remain responsible for enforcing server policy.
        return try await sendCode(method: method, point: nil, token: nil)
    }

    public func refreshPuzzle(challenge: UUID, method: Method) async throws -> Puzzle {
        try acquire(); defer { busy = false }
        _ = try require(challenge, method)
        guard method == .sms || method == .email else { throw Failure.missingMethod }
        return try await fetchPuzzle(method: method)
    }

    private func fetchPuzzle(method: Method) async throws -> Puzzle {
        puzzle = nil
        let response = try await json("/captcha/getBlockPuzzle")
        guard responseCode(response) == 200, let data = response["data"] as? [String: Any],
              let token = data["token"] as? String, !token.isEmpty,
              let background = data["originalImageBase64"] as? String, let piece = data["jigsawImageBase64"] as? String,
              let backgroundData = Self.imageData(background), let pieceData = Self.imageData(piece) else {
            throw Failure.incompatible(String(localized: "slider puzzle", bundle: .module))
        }
        let id = UUID(); puzzle = (id, token, method)
        return Puzzle(id: id, background: backgroundData, piece: pieceData)
    }

    /// x is taken from the user's completed drag in the server's coordinate space.
    public func solvePuzzle(challenge: UUID, puzzleID: UUID, x: Double) async throws -> CodeDelivery {
        try acquire(); defer { busy = false }
        guard let puzzle, puzzle.id == puzzleID, x.isFinite, x > 0, x <= 310 else { throw Failure.expired }
        _ = try require(challenge, puzzle.method)
        self.puzzle = nil
        let point = String(decoding: try JSONSerialization.data(withJSONObject: ["x": Int(x), "y": 5], options: .sortedKeys), as: UTF8.self)
        return try await sendCode(method: puzzle.method, point: point, token: puzzle.token)
    }

    public func qrCode(challenge: UUID) async throws -> (image: Data, token: String) {
        try acquire(); defer { busy = false }
        let pending = try require(challenge, .qr)
        let response = try await json("/authn/getAuthQr", body: ["entityId": pending.entityID])
        guard responseCode(response) == 200, let data = response["data"] as? [String: Any],
              let message = data["qrMsg"] as? String, let token = data["qrToken"] as? String,
              !message.isEmpty, !token.isEmpty else {
            throw Failure.incompatible(String(localized: "QR challenge", bundle: .module))
        }
        // qrMsg is an image src (data:image/png;base64,...), not the text
        // encoded by that QR. Encoding it again exceeds QR capacity.
        let prefix = message.prefix(while: { $0 != "," }).lowercased()
        guard ["data:image/png;base64", "data:image/jpeg;base64", "data:image/gif;base64"].contains(prefix),
              let image = Self.imageData(message), !image.isEmpty else { throw Failure.invalidQRImage }
        return (image, token)
    }

    public func submit(challenge: UUID, method: Method, code: String, imageCode: String = "") async throws -> Step {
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
        guard !cancelled else { throw Failure.cancelled }
        guard CredentialStore.shared.credential == credential else { throw Failure.expired }
        guard !busy else { throw Failure.busy }
        busy = true
    }

    private func require(_ id: UUID, _ method: Method) throws -> PendingChallenge {
        guard let pending, pending.id == id else { throw Failure.expired }
        guard pending.methods.contains(method) else { throw Failure.missingMethod }
        return pending
    }

    private func sendCode(method: Method, point: String?, token: String?) async throws -> CodeDelivery {
        guard let pending else { throw Failure.expired }
        let body: [String: Any] = ["loginName": pending.username, "lck": pending.lck,
            "pointJson": point as Any? ?? NSNull(), "token": token as Any? ?? NSNull()]
        let response: [String: Any]
        do { response = try await json(method == .sms ? "/authn/sendSmsMsg" : "/authn/sendMailMsg", body: body) }
        catch let error as URLError where [.timedOut, .networkConnectionLost].contains(error.code) {
            throw Failure.deliveryUncertain(error.code.rawValue)
        }
        guard responseCode(response) == 200 else {
            let message = (response["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.deliveryRejected(responseCode(response),
                message?.isEmpty == false
                    ? String(message!.prefix(300))
                    : String(localized: "The university declined the request. Try a new puzzle or another verification method", bundle: .module))
        }
        let data = response["data"] as? [String: Any] ?? [:]
        let seconds = Double(PendingChallenge.scalar(data["coolingTime"]) ?? "") ?? 60
        let retryAt = Date().addingTimeInterval(max(1, min(seconds, 3600)))
        retryDates[method] = retryAt
        return .sent(retryAt: retryAt)
    }

    private func accept(_ response: [String: Any]) async throws -> Step {
        guard responseCode(response) == 200 else { throw Failure.rejected(responseCode(response)) }
        if response["second"] as? Bool == true {
            guard var pending else { throw Failure.expired }
            let challenge = try pending.applySecond(response)
            self.pending = pending; puzzle = nil
            return .verification(challenge)
        }
        guard let token = response["loginToken"] as? String, !token.isEmpty else {
            throw Failure.incompatible(String(localized: "login token", bundle: .module))
        }
        return try await finish(AuthenticationAPI.loginTokenRequest(token))
    }

    private func finish(_ request: URLRequest) async throws -> Step {
        var request = request
        for _ in 0..<4 {
            switch try await follow(request) {
            case .callback(let url): return try await completeLogin(url)
            case .page(let data, _):
                request = try AuthenticationAPI.constructAuthenticationResultRequest(document: decodeHTMLDocument(data))
            }
        }
        throw Failure.incompatible(String(localized: "authorization loop", bundle: .module))
    }

    private enum Navigation { case callback(URL), page(Data, URL) }
    private func follow(_ original: URLRequest) async throws -> Navigation {
        var request = original
        for _ in 0..<12 {
            guard let url = request.url else {
                throw Failure.incompatible(String(localized: "redirect URL", bundle: .module))
            }
            if matchesCallback(url) {
                guard request.httpMethod == nil || request.httpMethod == "GET" else {
                    throw Failure.incompatible(String(localized: "callback method", bundle: .module))
                }
                return .callback(url)
            }
            guard url.scheme == "https", url.host == AuthenticationAPI.idURL.host,
                  url.port == nil || url.port == 443, url.user == nil, url.password == nil else {
                throw Failure.incompatible(String(localized: "redirect origin", bundle: .module))
            }
            let (data, response) = try await send(request)
            if [301, 302, 303, 307, 308].contains(response.statusCode) {
                guard let location = response.value(forHTTPHeaderField: "Location"),
                      let target = URL(string: location, relativeTo: url)?.absoluteURL else {
                    throw Failure.incompatible(String(localized: "redirect", bundle: .module))
                }
                if [307, 308].contains(response.statusCode) { request.url = target }
                else { request = URLRequest(url: target) }
            } else {
                guard response.statusCode == 200 else { throw Failure.rejected(response.statusCode) }
                return .page(data, url)
            }
        }
        throw Failure.incompatible(String(localized: "redirect loop", bundle: .module))
    }

    private func matchesCallback(_ url: URL) -> Bool {
        url.scheme == service.scheme && url.host == service.host && (url.port ?? 443) == (service.port ?? 443)
            && url.path == service.path && url.user == nil && url.password == nil && url.fragment == nil
    }

    private func completeLogin(_ callback: URL) async throws -> Step {
        try await Authenticator.shared.completeLogin(callback: callback, credential: credential)
        pending = nil
        puzzle = nil
        return .authorized
    }

    private func json(_ path: String, query: [String: String] = [:], body: [String: Any]? = nil, longPoll: Bool = false) async throws -> [String: Any] {
        var components = URLComponents(url: AuthenticationAPI.idURL.appendingPathComponent("/idp" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request: URLRequest
        if let body {
            request = try constructJSONRequest(components.url!, payload: body)
        } else {
            request = constructRequest(components.url!)
        }
        if longPoll { request.timeoutInterval = 100 }
        let (data, response) = try await send(request)
        guard response.statusCode == 200, let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.incompatible(String(localized: "identity response", bundle: .module))
        }
        return result
    }

    private func responseCode(_ json: [String: Any]) -> Int {
        Int(PendingChallenge.scalar(json["code"]) ?? "") ?? -1
    }

    private func send(_ original: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        guard !cancelled else { throw Failure.cancelled }
        guard CredentialStore.shared.credential == credential else { throw Failure.expired }
        let (data, response) = try await session.data(for: original)
        try Task.checkCancellation()
        guard !cancelled else { throw Failure.cancelled }
        guard data.count <= 2 * 1024 * 1024, let response = response as? HTTPURLResponse else {
            throw Failure.incompatible(String(localized: "response size", bundle: .module))
        }
        return (data, response)
    }

    private static func imageData(_ raw: String) -> Data? {
        let encoded = raw.hasPrefix("data:image/") ? String(raw.split(separator: ",", maxSplits: 1).last ?? "") : raw
        guard encoded.count <= 1024 * 1024 else { return nil }
        return Data(base64Encoded: encoded)
    }
}

private final class AuthenticationRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
