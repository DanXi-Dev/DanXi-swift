import Foundation

/// Preserves WebVPN session cookies across app launches and manages route node health.
public enum WebVPNCookieStore {
    public static let domain = "webvpn.fudan.edu.cn"
    public static let loginURL = URL(string: "https://webvpn.fudan.edu.cn/login?cas_login=true")!
    private static let routeCookieName = "route"
    private static let storageKey = "webvpn-cookies"

    public static func isWebVPNHost(_ host: String?) -> Bool {
        host?.lowercased() == domain
    }

    public static func save() {
        let cookies = (HTTPCookieStorage.shared.cookies ?? [])
            // Exclude transient load-balancer route cookies so stale or unhealthy nodes are not pinned across launches.
            .filter { isWebVPNCookie($0) && $0.name != routeCookieName }
            .map(PersistedCookie.init)

        if let data = try? JSONEncoder().encode(cookies) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    public static func restore() {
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

    public static func hasRouteCookie(in storage: HTTPCookieStorage = .shared) -> Bool {
        (storage.cookies ?? []).contains {
            isWebVPNCookie($0)
                && $0.name == routeCookieName
                && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public static func dropRouteCookies(from storage: HTTPCookieStorage = .shared) {
        for cookie in storage.cookies ?? [] where isWebVPNCookie(cookie) && cookie.name == routeCookieName {
            storage.deleteCookie(cookie)
        }
    }

    /// Probes `/login?cas_login=true` after clearing the sticky `route` cookie until the load balancer assigns a healthy backend node.
    @discardableResult
    public static func selectHealthyRoute(
        attempts: Int = 8,
        probeTimeout: TimeInterval = 1.5,
        maxDuration: TimeInterval = 8.0,
        storage: HTTPCookieStorage = .shared
    ) async throws -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = storage
        config.timeoutIntervalForRequest = probeTimeout
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        guard attempts > 0, maxDuration > 0 else { return false }
        let deadline = Date().addingTimeInterval(maxDuration)
        var probeRequest = constructRequest(loginURL)
        probeRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        for attempt in 0..<attempts {
            try Task.checkCancellation()
            if attempt > 0, Date() >= deadline { break }
            dropRouteCookies(from: storage)
            do {
                let (_, response) = try await session.data(for: probeRequest)
                if let http = response as? HTTPURLResponse,
                   (200..<400).contains(http.statusCode),
                   hasRouteCookie(in: storage) {
                    return true
                }
            } catch let error as URLError where isTransientError(error) {
                continue
            }
        }

        dropRouteCookies(from: storage)
        return false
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
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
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
