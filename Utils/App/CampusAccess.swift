import Foundation
import CampusNetwork

/// App composition and diagnostics only. Feature modules use this facade and
/// never import a vendor's gateway, session, credentials, or connection policy.
public final class CampusAccess: @unchecked Sendable {
    public static let shared = CampusAccess()
    private let lock = NSLock()
    private var installedClient = CampusHTTPClient()
    private var installedName = "系统网络"
    public static let systemOnlyKey = "campus-system-network-only"
    private var client: CampusHTTPClient { lock.lock(); defer { lock.unlock() }; return installedClient }
    private init() {}

    public static func prepareForLaunch() { LegacyStateMigration.run() }

    public var usesEmbeddedTransport: Bool { client.route == .embedded }
    public var providerName: String { lock.lock(); defer { lock.unlock() }; return installedName }

    public func install(transport: any CampusHTTPTransport, name: String) {
        lock.lock(); defer { lock.unlock() }
        installedClient = CampusHTTPClient(transport: transport); installedName = name
    }

    public func data(for request: URLRequest, expectsJSON: Bool = false) async throws -> (Data, URLResponse) {
        guard let url = request.url, CampusHTTPClient.handles(url) else {
            return try await URLSession.defaultSession.data(for: request)
        }
        let client = self.client
        return try await NetworkDiagnostics.shared.measure(request,
            route: client.route == .system ? .direct : .campusTunnel, phase: .transport) {
                try await client.data(for: request, expectsJSON: expectsJSON)
            }
    }

    public func data(from url: URL) async throws -> (Data, URLResponse) {
        try await data(for: URLRequest(url: url))
    }
}
