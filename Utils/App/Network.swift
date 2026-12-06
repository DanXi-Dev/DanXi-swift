import Foundation
#if canImport(Pulse)
import Pulse

public class RecordedSession {
    
    private let recordNetwork: Bool
    private let plainSession: URLSession
    private let pulseSession: URLSessionProxy?

    public init() {
        self.recordNetwork = UserDefaults.standard.bool(forKey: "record-network")
        self.pulseSession = recordNetwork ? URLSessionProxy(configuration: .default) : nil
        self.plainSession = URLSession(configuration: .default)
        
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await NetworkDiagnostics.shared.measure(request) {
            if let pulseSession {
                return try await pulseSession.data(for: request)
            }
            return try await plainSession.data(for: request)
        }
    }

    public func data(from url: URL) async throws -> (Data, URLResponse) {
        try await data(for: URLRequest(url: url))
    }

    public func upload(for request: URLRequest, from bodyData: Data) async throws -> (Data, URLResponse) {
        try await NetworkDiagnostics.shared.measure(request) {
            if let pulseSession {
                return try await pulseSession.upload(for: request, from: bodyData)
            }
            return try await plainSession.upload(for: request, from: bodyData)
        }
    }
}

extension URLSession {
    public static let defaultSession = RecordedSession()
    public static let campusSession = RecordedSession()
}

#else
extension URLSession {
    public static let defaultSession = URLSession(configuration: .default)
    public static let campusSession = URLSession(configuration: .default)
}
#endif
