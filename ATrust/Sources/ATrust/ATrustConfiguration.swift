import Foundation

/// Deployment policy belongs to the host app, not to the tunnel implementation.
public struct ATrustConfiguration: Sendable {
    public let gateway: URL
    public let identityHost: String
    public let oauthClientID: String
    public let userAgent: String
    public let keychainService: String
    public let callbackURL: URL
    public let allowsDestination: @Sendable (String, Int) -> Bool
    private let nodePins: [String: [String]]

    public init(gateway: URL, identityHost: String, oauthClientID: String,
                keychainService: String, userAgent: String = "ATrustNative/1", nodePins: [String: [String]] = [:],
                allowsDestination: @escaping @Sendable (String, Int) -> Bool) throws {
        guard gateway.scheme == "https", gateway.host != nil,
              gateway.port == nil || gateway.port == 443,
              gateway.user == nil, gateway.password == nil,
              gateway.path.isEmpty || gateway.path == "/",
              gateway.query == nil, gateway.fragment == nil,
              !identityHost.isEmpty, !oauthClientID.isEmpty, !keychainService.isEmpty else {
            throw ATrustFailure.invalidResponse("configuration")
        }
        self.gateway = gateway
        self.identityHost = identityHost
        self.oauthClientID = oauthClientID
        self.userAgent = userAgent
        self.keychainService = keychainService
        self.nodePins = nodePins
        self.allowsDestination = allowsDestination
        var callback = URLComponents(url: gateway.appendingPathComponent("/passport/v1/auth/httpsOauth2"), resolvingAgainstBaseURL: false)!
        callback.queryItems = [URLQueryItem(name: "sfDomain", value: identityHost)]
        callbackURL = callback.url!
    }

    public func isCallback(_ url: URL) -> Bool {
        guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              Set(query.map(\.name)).count == query.count else { return false }
        return url.scheme == "https" && url.host == gateway.host && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil && url.path == callbackURL.path
            && url.fragment == nil && query.first(where: { $0.name == "sfDomain" })?.value == identityHost
    }

    func allows(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil, let host = url.host?.lowercased(),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return false }
        return allowsDestination(host, url.port ?? (scheme == "https" ? 443 : 80))
    }

    func nodeDigests(host: String, port: Int, gateway: [String]) -> [String] {
        gateway + (nodePins["\(host):\(port)"] ?? [])
    }
}
