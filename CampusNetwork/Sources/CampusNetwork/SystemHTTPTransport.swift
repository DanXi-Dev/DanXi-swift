import Foundation

/// Reuses connections and system TLS validation. Does not install a system VPN,
/// inspect another app, run a listener, or claim to identify the OS VPN provider.
public final class SystemHTTPTransport: CampusHTTPTransport, @unchecked Sendable {
    public let route = CampusRoute.system
    private let reads: URLSession
    private let mutations: URLSession

    public init() {
        let read = URLSessionConfiguration.ephemeral
        read.timeoutIntervalForRequest = 10
        read.timeoutIntervalForResource = 20
        reads = URLSession(configuration: read)
        let mutation = URLSessionConfiguration.ephemeral
        mutation.timeoutIntervalForRequest = 60
        mutation.timeoutIntervalForResource = 300
        mutations = URLSession(configuration: mutation)
    }

    deinit {
        reads.invalidateAndCancel()
        mutations.invalidateAndCancel()
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if CampusHTTPClient.isReadOnly(request) {
            var bounded = request
            bounded.timeoutInterval = min(request.timeoutInterval, 10)
            return try await reads.data(for: bounded)
        }
        return try await mutations.data(for: request)
    }
}
