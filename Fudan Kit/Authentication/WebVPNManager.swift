import Foundation

/// Coordinates WebVPN routing across services that share the same cookies.
public actor WebVPNManager {
    public static let shared = WebVPNManager()

    private let auth = Authenticator.shared
    private var routeTask: Task<Int, Error>?
    private var routeEpoch = 0
    private var sessionEpoch = 0

    private init() {}

    func reset() async {
        sessionEpoch += 1
        routeEpoch += 1
        if let active = routeTask {
            active.cancel()
            _ = await active.result
        }
        WebVPNCookieStore.dropRouteCookies()
    }

    /// The caller decides what constitutes an unexpected payload. Classroom schedules,
    /// for example, are HTML while forum APIs expect JSON.
    public func data(
        for request: URLRequest,
        validate: @Sendable (URLResponse) throws -> Void = { _ in }
    ) async throws -> (Data, URLResponse) {
        let session = sessionEpoch
        let method = (request.httpMethod ?? "GET").uppercased()
        let replayable = ["GET", "HEAD", "OPTIONS"].contains(method)

        // All recovery paths share one replay budget, even if the failure changes.
        for attempt in 0...1 {
            let canReplay = replayable && attempt == 0
            try checkSession(session)
            let epoch = try await prepareSession()
            try checkSession(session)

            let result: (Data, URLResponse)?
            do {
                result = try await auth.directFetch(request: request)
            } catch where WebVPNCookieStore.isTransientError(error) {
                try checkSession(session)
                let rotated = try? await ensureRoute(replacing: epoch)
                try checkSession(session)
                guard canReplay, rotated != nil else { throw error }
                continue
            }

            try checkSession(session)
            guard let (data, response) = result else {
                // Redirected to UIS. A missing session alone doesn't imply a bad route.
                await auth.invalidateLogin(for: WebVPNCookieStore.domain)
                guard canReplay else { throw CampusError.loginFailed }
                continue
            }

            if let http = response as? HTTPURLResponse, (500..<600).contains(http.statusCode) {
                let rotated = try? await ensureRoute(replacing: epoch)
                try checkSession(session)
                if canReplay, rotated != nil {
                    continue
                }
                try validate(response)
                return (data, response)
            }

            do {
                try validate(response)
                return (data, response)
            } catch {
                await auth.invalidateLogin(for: WebVPNCookieStore.domain)
                try checkSession(session)
                guard canReplay else { throw error }
                _ = try await ensureRoute(replacing: epoch)
            }
        }
        throw CampusError.loginFailed
    }

    private func checkSession(_ session: Int) throws {
        try Task.checkCancellation()
        guard session == sessionEpoch else { throw CancellationError() }
    }

    private enum LoginError: Error { case serverFailure }

    /// Login can recover before even a non-replayable business request has been sent.
    private func prepareSession() async throws -> Int {
        let session = sessionEpoch
        var epoch = try await ensureRoute()
        for attempt in 0...1 {
            try checkSession(session)
            do {
                try await auth.performAuthenticate(url: WebVPNCookieStore.loginURL, autoReuse: true) { response in
                    guard let http = response as? HTTPURLResponse else { throw CampusError.loginFailed }
                    if (500..<600).contains(http.statusCode) { throw LoginError.serverFailure }
                    guard (200..<400).contains(http.statusCode) else { throw CampusError.loginFailed }
                }
                guard epoch == routeEpoch, routeTask == nil else {
                    await auth.invalidateLogin(for: WebVPNCookieStore.domain)
                    throw CampusError.loginFailed
                }
                return epoch
            } catch LoginError.serverFailure {
                try checkSession(session)
                _ = try? await ensureRoute(replacing: epoch)
                throw CampusError.loginFailed
            } catch where attempt == 0 && WebVPNCookieStore.isTransientError(error) {
                try checkSession(session)
                epoch = try await ensureRoute(replacing: epoch)
            }
        }
        throw CampusError.loginFailed
    }

    /// Only the first failure from a given route should trigger a new probe.
    private func ensureRoute(replacing failedEpoch: Int? = nil) async throws -> Int {
        try Task.checkCancellation()
        if let active = routeTask {
            let epoch = try await active.value
            try Task.checkCancellation()
            return epoch
        }
        if WebVPNCookieStore.hasRouteCookie(), failedEpoch != routeEpoch {
            return routeEpoch
        }

        if failedEpoch != nil { WebVPNCookieStore.dropRouteCookies() }
        let probe = Task {
            defer { routeTask = nil }
            guard try await WebVPNCookieStore.selectHealthyRoute() else {
                await auth.invalidateLogin(for: WebVPNCookieStore.domain)
                throw URLError(.timedOut)
            }
            try Task.checkCancellation()
            routeEpoch += 1
            return routeEpoch
        }
        routeTask = probe
        let epoch = try await probe.value
        try Task.checkCancellation()
        return epoch
    }
}
