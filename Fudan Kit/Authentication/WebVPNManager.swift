import Foundation

/// Coordinates WebVPN routing across services that share the same cookies.
public actor WebVPNManager {
    public static let shared = WebVPNManager()

    private let auth = Authenticator.shared
    private var routeTask: Task<Int, Error>?
    private var routeEpoch = 0

    private init() {}

    func reset() async {
        routeEpoch += 1
        let resetEpoch = routeEpoch
        let active = routeTask
        routeTask = nil
        WebVPNCookieStore.dropRouteCookies()
        if let active {
            active.cancel()
            _ = await active.result
        }
        if routeEpoch == resetEpoch, routeTask == nil {
            WebVPNCookieStore.dropRouteCookies()
        }
    }

    /// The caller decides what constitutes an unexpected payload. Classroom schedules,
    /// for example, are HTML while forum APIs expect JSON.
    public func data(
        for request: URLRequest,
        validate: @Sendable (URLResponse) throws -> Void = { _ in }
    ) async throws -> (Data, URLResponse) {
        let replayable = ["GET", "HEAD", "OPTIONS"].contains((request.httpMethod ?? "GET").uppercased())
        var didRelogin = false
        var didRotate = false

        while true {
            let epoch = try await prepareSession()

            let result: (Data, URLResponse)?
            do {
                result = try await auth.directFetch(request: request)
            } catch where WebVPNCookieStore.isTransientError(error) {
                guard replayable, !didRotate else {
                    WebVPNCookieStore.dropRouteCookies()
                    throw error
                }
                didRotate = true
                guard (try? await ensureRoute(replacing: epoch)) != nil else { throw error }
                continue
            }

            guard let (data, response) = result, !Self.isLoginPage(response) else {
                // Intercepted before reaching the backend; re-authenticating and replaying is safe.
                await auth.invalidateLogin(for: WebVPNCookieStore.domain)
                guard !didRelogin else { throw CampusError.loginFailed }
                didRelogin = true
                continue
            }

            if Self.isGatewayFailure(response) {
                guard replayable, !didRotate else {
                    WebVPNCookieStore.dropRouteCookies()
                    try validate(response)
                    return (data, response)
                }
                didRotate = true
                if (try? await ensureRoute(replacing: epoch)) != nil { continue }
                try validate(response)
                return (data, response)
            }

            do {
                try validate(response)
                return (data, response)
            } catch {
                await auth.invalidateLogin(for: WebVPNCookieStore.domain)
                guard replayable, !didRelogin else { throw error }
                didRelogin = true
            }
        }
    }

    private enum LoginError: Error { case serverFailure }

    private func prepareSession() async throws -> Int {
        var epoch = try await ensureRoute()
        var didRotate = false
        while true {
            do {
                try await auth.performAuthenticate(url: WebVPNCookieStore.loginURL, autoReuse: true) { response in
                    guard let http = response as? HTTPURLResponse else { throw CampusError.loginFailed }
                    if (500..<600).contains(http.statusCode) { throw LoginError.serverFailure }
                    guard (200..<400).contains(http.statusCode), !Self.isLoginPage(response) else {
                        throw CampusError.loginFailed
                    }
                }
                return try await ensureRoute()
            } catch where !didRotate && (error is LoginError || WebVPNCookieStore.isTransientError(error)) {
                didRotate = true
                epoch = try await ensureRoute(replacing: epoch)
            } catch is LoginError {
                throw CampusError.loginFailed
            }
        }
    }

    private func ensureRoute(replacing failedEpoch: Int? = nil) async throws -> Int {
        if let active = routeTask {
            return try await active.value
        }
        if WebVPNCookieStore.hasRouteCookie(), failedEpoch != routeEpoch {
            return routeEpoch
        }

        let startEpoch = routeEpoch
        let probe = Task {
            defer { if routeEpoch == startEpoch { routeTask = nil } }
            guard try await WebVPNCookieStore.selectHealthyRoute() else {
                await auth.invalidateLogin(for: WebVPNCookieStore.domain)
                throw URLError(.timedOut)
            }
            if failedEpoch != nil {
                await auth.invalidateLogin(for: WebVPNCookieStore.domain)
            }
            guard routeEpoch == startEpoch else { throw CancellationError() }
            routeEpoch += 1
            routeTask = nil
            return routeEpoch
        }
        routeTask = probe
        return try await probe.value
    }

    private static func isLoginPage(_ response: URLResponse) -> Bool {
        response.url.map { WebVPNCookieStore.isWebVPNHost($0.host) && $0.path.hasPrefix("/login") } ?? false
    }

    private static func isGatewayFailure(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse, (502...504).contains(http.statusCode) else { return false }
        return response.mimeType?.contains("json") != true
    }
}
