import Foundation

/// The only boundary a campus access provider implements. Providers own their
/// connections and authentication; callers retain ownership of business tokens.
/// A provider must never replay a mutation after an uncertain delivery.
public protocol CampusHTTPTransport: Sendable {
    var route: CampusRoute { get }
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

public enum CampusRoute: String, Codable, Sendable {
    /// Uses the OS network path, which may already include an external VPN.
    case system
    case embedded
}

/// Vendor-neutral request boundary. There is deliberately no login, credential
/// store, UI, retry loop, URL rewriting, or provider fallback here.
public struct CampusHTTPClient: Sendable {
    private let transport: any CampusHTTPTransport
    public var route: CampusRoute { transport.route }

    public init(transport: any CampusHTTPTransport = SystemHTTPTransport()) {
        self.transport = transport
    }

    public func data(for request: URLRequest, expectsJSON: Bool = false) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        do {
            let result = try await transport.data(for: request)
            // A login page is not a successful JSON API response. Never retry it.
            if expectsJSON && result.1.mimeType?.lowercased().contains("html") == true {
                throw URLError(.badServerResponse)
            }
            return result
        } catch let error as URLError where error.code != .cancelled {
            let uncertain = !Self.isReadOnly(request) && [URLError.Code.timedOut,
                .networkConnectionLost, .cannotParseResponse, .badServerResponse].contains(error.code)
            throw CampusNetworkFailure(code: error.code.rawValue, submissionUncertain: uncertain)
        }
    }

    /// Scope belongs to the connection layer, never to image views or API parsers.
    public static func handles(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil else { return false }
        let host = url.host?.lowercased() ?? ""
        if url.scheme?.lowercased() == "http", url.port == nil || url.port == 80 {
            return host == "10.64.130.6"
        }
        return url.scheme?.lowercased() == "https" && (url.port == nil || url.port == 443)
            && ["forum.fduhole.com", "auth.fduhole.com", "danke.fduhole.com", "image.fduhole.com"].contains(host)
    }

    static func isReadOnly(_ request: URLRequest) -> Bool {
        guard ["GET", "HEAD"].contains((request.httpMethod ?? "GET").uppercased()),
              request.httpBody?.isEmpty != false, request.httpBodyStream == nil else { return false }
        // This API sends an email despite using GET; keep the mutation timeout
        // and uncertainty message even though no requests are retried here.
        return !(request.url?.host?.lowercased() == "auth.fduhole.com" && request.url?.path == "/api/verify/email")
    }
}

public struct CampusNetworkFailure: LocalizedError, CustomNSError, Sendable {
    public let code: Int
    public let submissionUncertain: Bool
    public var errorDescription: String? {
        if submissionUncertain {
            return String(localized: "Submission result unknown. Check whether it succeeded before trying again to avoid duplicates.", bundle: .module)
        }
        return String(localized: "Campus connection failed. Connect to the campus network or a system VPN, then try again. Details are available in Advanced Settings > Network Diagnostics.", bundle: .module) + " (\(code))"
    }
    public static var errorDomain: String { "CampusNetwork.Connection" }
    public var errorCode: Int { code }
    public var errorUserInfo: [String: Any] {
        // Preserve numeric diagnosis without retaining URL-bearing NSError text.
        [NSLocalizedDescriptionKey: errorDescription ?? "",
         NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: code)]
    }
}
