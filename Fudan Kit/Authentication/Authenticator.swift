import Foundation
import Utils

/// An actor that coordinates Single Sign-On (SSO) authentication against a
/// central authorization server and fetching from business services that may
/// redirect to that server when unauthenticated.
public actor Authenticator {
    public static let shared = Authenticator()

    // MARK: - State

    /// A mutex-like task reference for serializing login attempts.
    private var task: Task<(), Never>?
    private var routeTask: Task<Int?, Error>?
    private var routeEpoch = 0

    private let cookieStorage: HTTPCookieStorage
    private let selectRoute: () async throws -> Bool
    private let authenticateEndpoint: (URL, URLSession?) async throws -> (Data, URLResponse)
    private let fetchData: (URLRequest, URLSession?) async throws -> (Data, URLResponse)

    /// Cache of last successful *business host* login time. Used as a soft TTL
    /// (2 hours) to avoid hitting the auth center on every request.
    private var loginStatus: [String: Date]

    /// The secondary account keeps its own cookies for both SSO and eCard.
    private var secondarySession: URLSession?
    private var activeSecondaryCredential: Credential?

    /// The host for the unified authentication center.
    private static let loginHost = "id.fudan.edu.cn"
    private static let secondaryHost = "ecard.fudan.edu.cn"

    /// How long a successful login is considered valid for a given business host.
    private let loginValidity: TimeInterval = 2 * 60 * 60 // 2 hours

    // MARK: - Init

    private init() {
        self.loginStatus = [:]
        self.task = nil
        self.cookieStorage = .shared
        self.selectRoute = { try await WebVPNCookieStore.selectHealthyRoute() }
        self.authenticateEndpoint = { try await AuthenticationAPI.authenticate($0, session: $1) }
        self.fetchData = { request, session in
            if let session {
                return try await session.data(for: request)
            }
            return try await URLSession.campusSession.data(for: request)
        }
    }

    init(
        cookieStorage: HTTPCookieStorage = .shared,
        selectRoute: @escaping () async throws -> Bool,
        authenticateEndpoint: @escaping (URL, URLSession?) async throws -> (Data, URLResponse),
        fetchData: @escaping (URLRequest, URLSession?) async throws -> (Data, URLResponse)
    ) {
        self.loginStatus = [:]
        self.task = nil
        self.cookieStorage = cookieStorage
        self.selectRoute = selectRoute
        self.authenticateEndpoint = authenticateEndpoint
        self.fetchData = fetchData
    }

    // MARK: - Public API

    public func authenticateRequest(request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw LocatableError() }
        return try await authenticateRequest(request: request, loginURL: url, forceRelogin: false)
    }

    public func authenticateRequest(request: URLRequest, loginURL: URL, forceRelogin: Bool = false) async throws -> (Data, URLResponse) {
        guard let host = request.url?.host() else { throw LocatableError() }

        if forceRelogin && WebVPNCookieStore.isWebVPNHost(loginURL.host) {
            guard try await ensureHealthyRoute(from: routeEpoch, force: true) != nil else {
                throw URLError(.timedOut)
            }
        }

        if !forceRelogin, isLogged(host: host) {
            if let direct = try await directFetchWithRouteRecovery(request: request) {
                return direct
            }
            if WebVPNCookieStore.isWebVPNHost(host), !Self.isSafeToReplay(request) {
                loginStatus.removeValue(forKey: host)
                throw CampusError.loginFailed
            }
        }

        _ = try await performAuthenticate(url: loginURL)

        if let retried = try await directFetchWithRouteRecovery(request: request) {
            return retried
        }

        throw CampusError.loginFailed
    }
    
    /// Redeem the one-time ticket only once, then reuse the normal service session.
    func completeLogin(callback: URL, credential: Credential) async throws {
        try Task.checkCancellation()
        guard let host = callback.host, CredentialStore.shared.credential == credential else { throw SecondaryAuthentication.Failure.expired }
        guard let (_, response) = try await directFetch(request: constructRequest(callback)),
              response.url?.host == host, let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { throw CampusError.loginFailed }
        try Task.checkCancellation()
        guard CredentialStore.shared.credential == credential else { throw SecondaryAuthentication.Failure.expired }
        loginStatus[host] = Date()
    }

    public func resetLoginStatus() async {
        loginStatus.removeAll()
        routeEpoch += 1
        if let active = routeTask {
            active.cancel()
            _ = try? await active.value
        }
        WebVPNCookieStore.dropRouteCookies(from: cookieStorage)
    }

    // MARK: - Internals

    private func isLogged(host: String) -> Bool {
        guard let last = loginStatus[host] else { return false }
        return Date().timeIntervalSince(last) < loginValidity
    }

    private func session(for url: URL) -> URLSession? {
        guard url.host?.lowercased() == Self.secondaryHost else { return nil }
        let credential = CredentialStore.shared.secondaryCredential
        if credential != activeSecondaryCredential {
            secondarySession?.invalidateAndCancel()
            secondarySession = credential.map { _ in URLSession(configuration: .ephemeral) }
            activeSecondaryCredential = credential
            loginStatus.removeValue(forKey: Self.secondaryHost)
        }
        return secondarySession
    }

    private func withSerialTask<T>(operation: @escaping () async throws -> T) async throws -> T {
        if let task = self.task { await task.value }
        let t = Task { try await operation() }
        self.task = Task { _ = try? await t.value }
        defer { self.task = nil }
        return try await t.value
    }

    private func ensureHealthyRoute(from seenEpoch: Int? = nil, force: Bool = false) async throws -> Int? {
        try Task.checkCancellation()

        while let active = routeTask {
            let epoch = try await active.value
            try Task.checkCancellation()
            guard let epoch else { return nil }
            if !force || (seenEpoch != nil && seenEpoch != epoch) {
                return epoch
            }
        }

        if WebVPNCookieStore.hasRouteCookie(in: cookieStorage) {
            if !force || (seenEpoch != nil && seenEpoch != routeEpoch) {
                return routeEpoch
            }
        }

        let startEpoch = routeEpoch
        let probe = self.selectRoute
        let t = Task<Int?, Error> {
            defer { self.routeTask = nil }
            let ok = try await probe()
            try Task.checkCancellation()
            guard self.routeEpoch == startEpoch else {
                WebVPNCookieStore.dropRouteCookies(from: self.cookieStorage)
                return nil
            }
            guard ok, WebVPNCookieStore.hasRouteCookie(in: self.cookieStorage) else {
                self.loginStatus.removeValue(forKey: WebVPNCookieStore.domain)
                return nil
            }
            self.routeEpoch += 1
            return self.routeEpoch
        }
        self.routeTask = t
        let epoch = try await t.value
        try Task.checkCancellation()
        return epoch
    }

    /// Perform the SSO login against the authorization center.
    private func performAuthenticate(url: URL) async throws -> (Data, URLResponse) {
        guard let host = url.host() else { throw LocatableError() }
        let session = session(for: url)
        let isWebVPN = WebVPNCookieStore.isWebVPNHost(host)

        var usedEpoch = routeEpoch
        if isWebVPN {
            guard let prepared = try await ensureHealthyRoute() else {
                throw URLError(.timedOut)
            }
            usedEpoch = prepared
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await withSerialTask {
                try await self.authenticateEndpoint(url, session)
            }
        } catch where isWebVPN && WebVPNCookieStore.isTransientError(error) {
            guard let rotated = try await ensureHealthyRoute(from: usedEpoch, force: true) else { throw error }
            usedEpoch = rotated
            (data, response) = try await withSerialTask {
                try await self.authenticateEndpoint(url, session)
            }
        }

        guard response.url?.host != Self.loginHost else {
            throw CampusError.loginFailed
        }
        if isWebVPN, let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
            if (500..<600).contains(http.statusCode) {
                _ = try? await ensureHealthyRoute(from: usedEpoch, force: true)
            }
            throw CampusError.loginFailed
        }
        guard !isWebVPN || routeEpoch == usedEpoch else {
            throw CampusError.loginFailed
        }

        self.loginStatus[host] = Date()
        return (data, response)
    }

    private func directFetchWithRouteRecovery(request: URLRequest) async throws -> (Data, URLResponse)? {
        guard WebVPNCookieStore.isWebVPNHost(request.url?.host) else {
            return try await directFetch(request: request)
        }

        // Prepare route first, then snapshot the generation actually used by this request.
        guard let usedEpoch = try await ensureHealthyRoute() else {
            throw URLError(.timedOut)
        }

        let canReplay = Self.isSafeToReplay(request)
        do {
            let result = try await directFetch(request: request)
            if let (_, response) = result,
               let http = response as? HTTPURLResponse,
               (500..<600).contains(http.statusCode),
               try await ensureHealthyRoute(from: usedEpoch, force: true) != nil,
               canReplay {
                return try await directFetch(request: request)
            }
            return result
        } catch where WebVPNCookieStore.isTransientError(error) {
            do {
                if try await ensureHealthyRoute(from: usedEpoch, force: true) != nil, canReplay {
                    return try await directFetch(request: request)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {}
            throw error
        }
    }

    private static func isSafeToReplay(_ request: URLRequest) -> Bool {
        let method = (request.httpMethod ?? "GET").uppercased()
        return method == "GET" || method == "HEAD" || method == "OPTIONS"
    }

    private func directFetch(request: URLRequest) async throws -> (Data, URLResponse)? {
        let (data, response): (Data, URLResponse)
        if let url = request.url, let session = session(for: url) {
            (data, response) = try await fetchData(request, session)
        } else {
            (data, response) = try await fetchData(request, nil)
        }

        if response.url?.host != Self.loginHost {
            return (data, response)
        }
        
        return nil
    }
}

// MARK: - Convenient Wrappers

extension Authenticator {
    public func authenticate(_ url: URL, loginURL: URL? = nil) async throws -> Data {
        let request = constructRequest(url)
        
        return if let loginURL {
            try await authenticateRequest(request: request, loginURL: loginURL).0
        } else {
            try await authenticateRequest(request: request).0
        }
    }
    
    public func authenticate(_ request: URLRequest, loginURL: URL? = nil) async throws -> Data {
        if let loginURL {
            try await authenticateRequest(request: request, loginURL: loginURL).0
        } else {
            try await authenticateRequest(request: request).0
        }
    }
}
