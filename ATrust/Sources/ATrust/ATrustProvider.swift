import Foundation

/// Lazy, single-flight connection owner. Identity is supplied through a callback;
/// this package never reads UIS passwords and never presents login UI.
@available(iOS 17.0, *)
public actor ATrustProvider {
    private let configuration: ATrustConfiguration
    public typealias Authorize = @Sendable (URL) async throws -> URL
    private let account: String
    private let authorize: Authorize
    private let diagnostic: @Sendable (String, Int) -> Void
    private let store: ATrustSessionStore
    private var connecting: Task<ATrustTransport, Error>?
    private var transport: ATrustTransport?
    private var closed = false
    private var validatedAt = Date.distantPast
    private var activeRequests = 0

    public init(configuration: ATrustConfiguration, account: String, authorize: @escaping Authorize, diagnostic: @escaping @Sendable (String, Int) -> Void = { _, _ in }) {
        self.configuration = configuration
        self.account = account; self.authorize = authorize; self.diagnostic = diagnostic
        store = ATrustSessionStore(service: configuration.keychainService, account: account)
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, configuration.allows(url) else { throw ATrustFailure.unauthorizedResource }
        let connection = try await ready()
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        activeRequests += 1
        defer { activeRequests -= 1 }
        // A transmitted request is attempted exactly once, even if its response
        // is lost. Reconnection is for a subsequent user request, never a replay.
        do { return try await connection.data(for: request) }
        catch {
            if connection.authenticationRejected {
                // A stale node SID does not prove that the gateway cookies are
                // invalid. Keep them for gateway revalidation on the next request.
                // Also avoid tearing down a newer connection after an old request fails.
                if transport === connection { transport = nil }
                connection.close()
                diagnostic("session_transport_rejected", 0)
            }
            throw error
        }
    }

    public func close() {
        closed = true; connecting?.cancel(); connecting = nil
        transport?.close(); transport = nil
    }

    /// Establish access after an explicit user retry, without a business request.
    public func prepare() async throws { _ = try await ready() }

    private func ready() async throws -> ATrustTransport {
        guard !closed else { throw CancellationError() }
        if let transport {
            if activeRequests > 0 || Date().timeIntervalSince(validatedAt) < 300 { return transport }
            transport.close(); self.transport = nil
        }
        if let connecting {
            let value = try await connecting.value
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            return value
        }
        let task = Task { [store, authorize, diagnostic, account, configuration] in
            let deviceID: String
            let saved: Data?
            do {
                deviceID = try store.deviceID()
                saved = try store.load()
                diagnostic(saved == nil ? "session_missing" : "session_loaded", 0)
            } catch {
                diagnostic("session_load_failed", Self.diagnosticCode(error))
                throw error
            }
            let control = ATrustControl(configuration: configuration, deviceID: deviceID)
            let session: ATrustSession
            if let saved {
                diagnostic("session_restore_started", 0)
                do {
                    session = try await control.restore(saved)
                    diagnostic("session_restored", 0)
                } catch ATrustFailure.interactionRequired {
                    diagnostic("session_rejected", 0)
                    let authorization = try await control.begin()
                    session = try await control.complete(authorization, callback: authorize(authorization.url))
                } catch {
                    if case ATrustFailure.invalidResponse = error {
                        diagnostic("session_restore_invalid", Self.diagnosticCode(error))
                    } else {
                        diagnostic("session_restore_failed", Self.diagnosticCode(error))
                    }
                    throw error
                }
            } else {
                let authorization = try await control.begin()
                session = try await control.complete(authorization, callback: authorize(authorization.url))
            }
            try Task.checkCancellation()
            guard session.username == account else { throw ATrustFailure.invalidResponse("account mismatch") }
            do {
                try store.save(await control.savedState())
                diagnostic("session_saved", 0)
            } catch {
                diagnostic("session_save_failed", Self.diagnosticCode(error))
                throw error
            }
            return try await ATrustTransport.connect(session: session, diagnostic: diagnostic)
        }
        connecting = task
        do {
            let value = try await task.value
            guard !closed else { value.close(); throw CancellationError() }
            transport = value; connecting = nil; validatedAt = Date()
            return value
        } catch { connecting = nil; throw error }
    }

    private static func diagnosticCode(_ error: Error) -> Int {
        if case ATrustFailure.gateway(_, let code) = error { return code }
        return (error as NSError).code
    }
}
