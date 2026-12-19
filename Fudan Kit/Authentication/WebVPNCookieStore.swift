import Foundation

/// Preserves WebVPN session cookies across app launches and manages route node health.
public enum WebVPNCookieStore {
    public static let domain = "webvpn.fudan.edu.cn"
    public static let loginURL = URL(string: "https://webvpn.fudan.edu.cn/login?cas_login=true")!
    private static let routeCookieName = "route"
    private static let storageKey = "webvpn-cookies"
    private static let routeHintKey = "webvpn-route-hint"
    private static let routeHintLifetime: TimeInterval = 5 * 60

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
        // Even a system-persisted route must pass a fresh probe before use.
        removeLiveRoute(from: .shared)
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
        if storage === HTTPCookieStorage.shared {
            UserDefaults.standard.removeObject(forKey: routeHintKey)
        }
        removeLiveRoute(from: storage)
    }

    private static func removeLiveRoute(from storage: HTTPCookieStorage) {
        for cookie in storage.cookies ?? [] where isWebVPNCookie(cookie) && cookie.name == routeCookieName {
            storage.deleteCookie(cookie)
        }
    }

    /// The hint is never restored into the live session until the login endpoint validates it.
    private struct RouteHint: Codable {
        let route: PersistedCookie
        let verifiedAt: Date

        func cookie(at now: Date) -> HTTPCookie? {
            guard (0..<routeHintLifetime).contains(now.timeIntervalSince(verifiedAt)),
                  route.expiresDate.map({ $0 > now }) ?? true,
                  let cookie = route.cookie, isWebVPNCookie(cookie), cookie.name == routeCookieName,
                  cookie.path == "/", !cookie.value.isEmpty else { return nil }
            return cookie
        }
    }

    /// Tries a recent route once, then asks the load balancer for fresh routes.
    /// Both the attempt count and the overall deadline include the hint probe.
    @discardableResult
    public static func selectHealthyRoute(
        attempts: Int = 8,
        probeTimeout: TimeInterval = 1.5,
        maxDuration: TimeInterval = 8.0,
        storage: HTTPCookieStorage = .shared
    ) async throws -> Bool {
        try Task.checkCancellation()
        guard attempts > 0, probeTimeout > 0, maxDuration > 0 else { return false }
        // Leave time for URLSession cancellation and task group cleanup.
        let budget = maxDuration - min(0.05, maxDuration * 0.05)
        let deadline = ContinuousClock.now.advanced(by: .seconds(budget))
        let defaults = storage === HTTPCookieStorage.shared ? UserDefaults.standard : nil
        let hint = defaults?.data(forKey: routeHintKey).flatMap {
            try? JSONDecoder().decode(RouteHint.self, from: $0)
        }?.cookie(at: Date())
        dropRouteCookies(from: storage)

        let winner = try await withThrowingTaskGroup(of: HTTPCookie?.self) { group in
            group.addTask {
                try await Task.sleep(until: deadline, tolerance: .zero, clock: .continuous)
                return nil
            }
            group.addTask {
                let timeouts = [0.35, 0.35, 0.6, 0.8, 1.2, 1.5]
                for attempt in 0..<attempts {
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline else { break }
                    let index = max(0, attempt - (hint == nil ? 0 : 1))
                    let timeout = min(probeTimeout, timeouts[min(index, timeouts.count - 1)])
                    do {
                        if let route = try await probeRoute(hint: attempt == 0 ? hint : nil, timeout: timeout) {
                            return route
                        }
                    } catch where isTransientError(error) {
                        continue
                    }
                }
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }

        try Task.checkCancellation()
        guard let winner, ContinuousClock.now < deadline else { return false }
        storage.setCookie(winner)
        if let defaults,
           let data = try? JSONEncoder().encode(RouteHint(route: PersistedCookie(winner), verifiedAt: Date())) {
            defaults.set(data, forKey: routeHintKey)
        }
        return true
    }

    /// Isolate each attempt so late responses cannot overwrite the selected route or session cookies.
    private static func probeRoute(hint: HTTPCookie?, timeout: TimeInterval) async throws -> HTTPCookie? {
        let config = URLSessionConfiguration.ephemeral
        guard let cookies = config.httpCookieStorage else { return nil }
        if let hint { cookies.setCookie(hint) }
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = constructRequest(loginURL)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode),
              let route = cookies.cookies(for: loginURL)?.first(where: {
                  isWebVPNCookie($0) && $0.name == routeCookieName && !$0.value.isEmpty
              }) else { return nil }

        // An existing cookie alone is not evidence that the cached backend responded correctly.
        if let hint {
            guard route.value == hint.value, http.statusCode == 302,
                  let location = http.value(forHTTPHeaderField: "Location"),
                  URL(string: location)?.host == "id.fudan.edu.cn" else { return nil }
        }
        return route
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
