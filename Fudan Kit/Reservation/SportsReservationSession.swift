import Foundation
import SwiftSoup
import Utils
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

/// The booking gateway requires a JavaScript challenge cookie in addition to SSO.
/// All HTTP traffic remains in URLSession, including authentication and mutations.
actor SportsReservationSession {
    static let shared = SportsReservationSession()
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"
    private static let origin = URL(string: "https://booking.fudan.edu.cn")!
    private var generation = UUID()
    private var credential: Credential?
    private var prepared = false
    private var queue: Task<Void, Never>?
    private var jobs: [UUID: Task<(Data, URLResponse), Error>] = [:]

    func reset() {
        generation = UUID()
        credential = nil
        prepared = false
        jobs.values.forEach { $0.cancel() }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let owner = CredentialStore.shared.credential
        if credential != owner {
            reset()
            credential = owner
        }
        let epoch = generation
        let previous = queue
        let id = UUID()
        let task = Task {
            await previous?.value
            try Task.checkCancellation()
            guard self.generation == epoch else { throw CancellationError() }
            let result = try await self.perform(request, epoch: epoch)
            guard self.generation == epoch, CredentialStore.shared.credential == owner else {
                throw CancellationError()
            }
            return result
        }
        jobs[id] = task
        queue = Task { _ = try? await task.value }
        defer { jobs.removeValue(forKey: id) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func perform(_ original: URLRequest, epoch: UUID) async throws -> (Data, URLResponse) {
        guard let url = original.url, url.scheme == "https", url.host == Self.origin.host else {
            throw URLError(.unsupportedURL)
        }
        var request = original
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let isRead = ["GET", "HEAD"].contains(request.httpMethod ?? "GET")
        if !isRead && !prepared { try await bootstrap(epoch: epoch) }
        var result = try await URLSession.campusSession.data(for: request)
        try check(epoch)
        if isChallenge(result) {
            try await solve(result.0, at: result.1.url ?? url, epoch: epoch)
            result = try await URLSession.campusSession.data(for: request)
        } else if isRead && isEmptyGatewayRejection(result) {
            // A stale verification cookie can produce an empty 400. Re-establish
            // it with a cookie-free read. Never replay an ambiguous mutation.
            try await bootstrap(epoch: epoch)
            result = try await URLSession.campusSession.data(for: request)
        }
        try check(epoch)
        if let response = result.1 as? HTTPURLResponse {
            prepared = (200...399).contains(response.statusCode)
        }
        return result
    }

    private func check(_ epoch: UUID) throws {
        try Task.checkCancellation()
        guard generation == epoch else { throw CancellationError() }
    }

    private func isChallenge(_ result: (Data, URLResponse)) -> Bool {
        (result.1 as? HTTPURLResponse)?.statusCode == 412 &&
            String(decoding: result.0, as: UTF8.self).contains("$_ts")
    }

    private func isEmptyGatewayRejection(_ result: (Data, URLResponse)) -> Bool {
        (result.1 as? HTTPURLResponse)?.statusCode == 400 &&
            result.1.mimeType == "text/html" &&
            String(decoding: result.0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func bootstrap(epoch: UUID) async throws {
        let url = Self.origin.appendingPathComponent("reservation/api/site/info")
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let result = try await URLSession.campusSession.data(for: request)
        try check(epoch)
        if let response = result.1 as? HTTPURLResponse {
            let headers = response.allHeaderFields.reduce(into: [String: String]()) { fields, pair in
                fields[String(describing: pair.key)] = String(describing: pair.value)
            }
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) {
                HTTPCookieStorage.shared.setCookie(cookie)
            }
        }
        guard isChallenge(result) else {
            guard let status = (result.1 as? HTTPURLResponse)?.statusCode, (200...299).contains(status) else {
                throw CampusError.customError(message: "预约平台的访问验证失败")
            }
            prepared = true
            return
        }
        try await solve(result.0, at: url, epoch: epoch)
        prepared = true
    }

    private func solve(_ data: Data, at url: URL, epoch: UUID) async throws {
        #if canImport(JavaScriptCore)
        let document = try SwiftSoup.parse(String(decoding: data, as: UTF8.self))
        var scripts: [String] = []
        var elements: [[String: Any]] = []
        for element in try document.select("meta, script") {
            var attributes: [String: String] = [:]
            for attribute in element.getAttributes()?.asList() ?? [] {
                attributes[attribute.getKey()] = attribute.getValue()
            }
            elements.append(["tag": element.tagName(), "attributes": attributes])
            guard element.tagName() == "script" else { continue }
            let source = try element.attr("src")
            if source.isEmpty {
                scripts.append(try element.html())
            } else {
                guard let scriptURL = URL(string: source, relativeTo: url)?.absoluteURL,
                      scriptURL.scheme == "https", scriptURL.host == url.host else {
                    throw CampusError.customError(message: "预约平台验证脚本的地址无效")
                }
                var request = URLRequest(url: scriptURL)
                request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
                request.setValue(url.absoluteString, forHTTPHeaderField: "Referer")
                let (body, response) = try await URLSession.campusSession.data(for: request)
                try check(epoch)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw CampusError.customError(message: "预约平台验证脚本加载失败")
                }
                scripts.append(String(decoding: body, as: UTF8.self))
            }
        }
        try check(epoch)
        try execute(scripts, elements: elements, at: url)
        #else
        throw CampusError.customError(message: "当前设备不支持预约平台所需的 JavaScript 验证，请在手机端使用")
        #endif
    }

    #if canImport(JavaScriptCore)
    private func execute(_ scripts: [String], elements: [[String: Any]], at url: URL) throws {
        guard let resource = Bundle.module.url(forResource: "BookingChallengeEnvironment", withExtension: "js"),
              let context = JSContext() else { throw URLError(.cannotDecodeContentData) }
        let environment = try String(contentsOf: resource, encoding: .utf8)
        let parseURL: @convention(block) (String) -> [String: String] = { address in
            guard let parsed = URL(string: address, relativeTo: url)?.absoluteURL else { return [:] }
            let host = parsed.host ?? ""
            let port = parsed.port.map(String.init) ?? ""
            let authority = host + (port.isEmpty ? "" : ":" + port)
            return ["href": parsed.absoluteString, "protocol": (parsed.scheme ?? "") + ":",
                    "host": authority, "hostname": host, "port": port, "pathname": parsed.path,
                    "search": parsed.query.map { "?" + $0 } ?? "", "hash": parsed.fragment.map { "#" + $0 } ?? "",
                    "origin": (parsed.scheme ?? "https") + "://" + authority]
        }
        context.setObject(parseURL, forKeyedSubscript: "nativeParseURL" as NSString)
        context.setObject(url.absoluteString, forKeyedSubscript: "pageURL" as NSString)
        context.setObject(Self.userAgent, forKeyedSubscript: "pageUserAgent" as NSString)
        context.setObject(elements, forKeyedSubscript: "pageElements" as NSString)
        let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        var values: [String: String] = [:]
        for cookie in cookies where !cookie.isHTTPOnly { values[cookie.name] = cookie.value }
        context.setObject(values, forKeyedSubscript: "initialCookies" as NSString)
        context.evaluateScript(environment)
        try checkJavaScript(context)
        for script in scripts {
            context.evaluateScript(script)
            try checkJavaScript(context)
        }
        guard let updates = context.objectForKeyedSubscript("cookieUpdates")?.toArray() as? [String], !updates.isEmpty else {
            throw CampusError.customError(message: "预约平台验证脚本未生成 Cookie")
        }
        for update in updates {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": update], for: url) {
                guard url.host == cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) else { continue }
                if let expires = cookie.expiresDate, expires <= Date() {
                    HTTPCookieStorage.shared.deleteCookie(cookie)
                } else {
                    HTTPCookieStorage.shared.setCookie(cookie)
                }
            }
        }
    }

    private func checkJavaScript(_ context: JSContext) throws {
        if context.exception != nil {
            throw CampusError.customError(message: "预约平台验证脚本执行失败")
        }
    }
    #endif
}
