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
    }

    // MARK: - Public API

    public func authenticateRequest(request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, let host = url.host() else { throw LocatableError() }

        if isLogged(host: host), let direct = try await directFetch(request: request) {
            return direct
        }

        try await performAuthenticate(url: url)

        if let retried = try await directFetch(request: request) {
            return retried
        }

        throw CampusError.loginFailed
    }

    public func authenticateRequest(
        request: URLRequest,
        loginURL: URL,
        forceRelogin: Bool = false,
        transport: AuthenticationAPI.RequestTransport? = nil
    ) async throws -> (Data, URLResponse) {
        guard let host = request.url?.host else { throw LocatableError() }
        if !isLogged(host: host) || forceRelogin {
            try await performAuthenticate(url: loginURL, transport: transport)
        }

        if let retried = try await directFetch(request: request, transport: transport) {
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

    public func resetLoginStatus() {
        loginStatus.removeAll()
    }

    func invalidateLogin(for host: String) {
        loginStatus.removeValue(forKey: host)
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
        while let task = self.task { await task.value }
        let t = Task { try await operation() }
        self.task = Task {
            _ = try? await t.value
            self.task = nil
        }
        return try await t.value
    }

    /// Perform the SSO login against the authorization center.
    /// Services with a separate login URL can reuse a session and validate it before caching.
    func performAuthenticate(
        url: URL, autoReuse: Bool = false,
        transport: AuthenticationAPI.RequestTransport? = nil,
        validate: @escaping @Sendable (URLResponse) throws -> Void = { _ in }
    ) async throws {
        guard let host = url.host() else { throw LocatableError() }
        if autoReuse, isLogged(host: host) { return }
        let session = session(for: url)

        try await withSerialTask {
            if autoReuse, self.isLogged(host: host) { return }
            let (_, response) = try await AuthenticationAPI.authenticate(url, session: session, transport: transport)

            guard response.url?.host != Self.loginHost else {
                throw CampusError.loginFailed
            }

            try validate(response)
            self.loginStatus[host] = Date()
        }
    }

    func directFetch(
        request: URLRequest,
        transport: AuthenticationAPI.RequestTransport? = nil
    ) async throws -> (Data, URLResponse)? {
        let (data, response): (Data, URLResponse)
        if let transport {
            (data, response) = try await transport(request)
        } else if let url = request.url, let session = session(for: url) {
            (data, response) = try await session.data(for: request)
        } else {
            (data, response) = try await URLSession.campusSession.data(for: request)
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
