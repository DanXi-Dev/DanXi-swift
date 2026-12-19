import Foundation

/// Preserves WebVPN session cookies across app launches and selects healthy route nodes.
public enum WebVPNCookieStore {
    static let domain = "webvpn.fudan.edu.cn"
    static let loginURL = URL(string: "https://webvpn.fudan.edu.cn/login?cas_login=true")!
    private static let routeCookieName = "route"
    private static let storageKey = "webvpn-cookies"

    public static func isWebVPNHost(_ host: String?) -> Bool {
        host?.lowercased() == domain
    }

    public static func save() {
        let cookies = (HTTPCookieStorage.shared.cookies ?? [])
            .filter { isWebVPNCookie($0) && $0.name != routeCookieName }
            .map(PersistedCookie.init)

        if let data = try? JSONEncoder().encode(cookies) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    public static func restore() {
        dropRouteCookies()
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let cookies = try? JSONDecoder().decode([PersistedCookie].self, from: data) else {
            return
        }

        cookies.filter { $0.name != routeCookieName }
            .compactMap(\.cookie)
            .forEach(HTTPCookieStorage.shared.setCookie)
    }

    public static func clear() {
        UserDefaults.standard.removeObject(forKey: storageKey)
        dropRouteCookies()
    }

    static func hasRouteCookie() -> Bool {
        (HTTPCookieStorage.shared.cookies ?? []).contains {
            isWebVPNCookie($0) && $0.name == routeCookieName && !$0.value.isEmpty
        }
    }

    static func dropRouteCookies() {
        for cookie in HTTPCookieStorage.shared.cookies ?? []
        where isWebVPNCookie(cookie) && cookie.name == routeCookieName {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    static func selectHealthyRoute() async throws -> Bool {
        dropRouteCookies()
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        let winner = try await withThrowingTaskGroup(of: HTTPCookie?.self) { group in
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                return nil
            }
            group.addTask {
                for timeout in [0.6, 0.8, 1.0, 1.2, 1.5, 1.5, 1.5] {
                    try Task.checkCancellation()
                    do {
                        if let route = try await probeRoute(timeout: timeout) { return route }
                    } catch where isTransientError(error) {}
                }
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }

        guard let winner else { return false }
        HTTPCookieStorage.shared.setCookie(winner)
        return true
    }

    /// Isolate each probe so timed-out responses cannot overwrite live cookies.
    private static func probeRoute(timeout: TimeInterval) async throws -> HTTPCookie? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = constructRequest(loginURL)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 302,
              let location = http.value(forHTTPHeaderField: "Location"),
              URL(string: location)?.host?.lowercased() == "id.fudan.edu.cn" else { return nil }
        return session.configuration.httpCookieStorage?.cookies(for: loginURL)?.first {
            isWebVPNCookie($0) && $0.name == routeCookieName && !$0.value.isEmpty
        }
    }

    static func isTransientError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return [.timedOut, .cannotConnectToHost, .networkConnectionLost].contains(urlError.code)
    }

    private static func isWebVPNCookie(_ cookie: HTTPCookie) -> Bool {
        let host = cookie.domain.lowercased()
        return host == domain || host == ".\(domain)"
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct PersistedCookie: Codable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiresDate: Date?
    let isSecure: Bool

    init(_ cookie: HTTPCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        expiresDate = cookie.expiresDate
        isSecure = cookie.isSecure
    }

    var cookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path,
        ]
        if let expiresDate {
            properties[.expires] = expiresDate
        }
        if isSecure {
            properties[.secure] = "TRUE"
        }
        return HTTPCookie(properties: properties)
    }
}
