import Foundation

/// Bounded metadata only. No URLs, headers, bodies, usernames or NSError text
/// can be represented by an Event. Successful requests never trigger disk I/O.
public final class NetworkDiagnostics: @unchecked Sendable {
    public static let shared = NetworkDiagnostics()
    public static let capacity = 200
    public static let maximumFileBytes = 128 * 1024

    public enum Service: String, Codable, Sendable {
        case forum, account, danke, image, uis, campus, other
        public init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }
    public enum Method: String, Codable, Sendable { case GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS, other }
    public enum Route: String, Codable, Sendable {
        case direct, campusTunnel, unknown
        public init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }
    public enum Phase: String, Codable, Sendable {
        case http, probe, transport, authentication, renewal, configuration, nodeTLS, tunnelAuthentication, campusDNS
        case verificationMethods, verificationPolicy, verificationPuzzle, smsDelivery, emailDelivery, verificationQR, verificationSubmit
        case sessionLoad, sessionMissing, sessionRestore, sessionInvalid, sessionRejected, sessionSave, sessionTransportRejected
        case identityAuthorization, identityVerification
        case enrollmentAccount, enrollmentLogin, enrollmentCallback, enrollmentPage
        public init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .authentication
        }
    }
    public enum Outcome: String, Codable, Sendable { case started, succeeded, failed }
    public enum ErrorFamily: String, Codable, Sendable { case url, tls, network, cancellation, other }
    public enum ResponseKind: String, Codable, Sendable { case json, html, image, other }

    public struct Failure: Codable, Sendable {
        public let family: ErrorFamily
        public let code: Int
        public let underlyingFamily: ErrorFamily?
        public let underlyingCode: Int?
        public init(_ error: Error) {
            let ns = error as NSError
            family = error is CancellationError || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled)
                ? .cancellation : Self.classify(ns.domain)
            code = ns.code
            let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            underlyingFamily = underlying.map { Self.classify($0.domain) }
            underlyingCode = underlying?.code
        }
        private static func classify(_ domain: String) -> ErrorFamily {
            switch domain {
            case NSURLErrorDomain: return .url
            case NSOSStatusErrorDomain: return .tls
            case "kCFErrorDomainCFNetwork": return .network
            default: return .other
            }
        }
    }

    public struct Event: Codable, Identifiable, Sendable {
        public let id: UUID
        public let requestID: UUID
        public let date: Date
        public let service: Service
        public let method: Method
        public let route: Route
        public let phase: Phase
        public let outcome: Outcome
        public let elapsedMilliseconds: Int?
        public let status: Int?
        public let bytes: Int?
        public let responseKind: ResponseKind?
        public let failure: Failure?
    }

    public struct Report: Codable, Sendable {
        public let schemaVersion: Int
        public let sessionID: UUID
        public let generatedAt: Date
        public let appVersion: String
        public let build: String
        public let previousFailureContext: [Event]
        public let events: [Event]
    }

    private struct Saved: Codable {
        let sessionID: UUID
        let events: [Event]
    }

    private let lock = NSLock()
    private let io = DispatchQueue(label: "danxi.network-diagnostics", qos: .utility)
    private let sessionID = UUID()
    private let file: URL?
    private var ring: [Event?] = Array(repeating: nil, count: capacity)
    private var next = 0
    private var count = 0
    private var generation = 0
    private var writePending = false
    private var pendingFailureContext: [Event] = []

    // A nil file allows CPU/memory-only regression checks without touching caches.
    public init(file: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("network-diagnostics/last-failure.json")) {
        self.file = file
    }

    public static func service(for url: URL?) -> Service {
        switch url?.host?.lowercased() {
        case "forum.fduhole.com": return .forum
        case "auth.fduhole.com": return .account
        case "danke.fduhole.com": return .danke
        case "image.fduhole.com": return .image
        case "id.fudan.edu.cn": return .uis
        case "10.64.130.6": return .campus
        case let host? where host.hasSuffix(".fudan.edu.cn"): return .campus
        default: return .other
        }
    }

    public static func route(for url: URL?) -> Route {
        .direct
    }

    public func record(requestID: UUID, service: Service, method: Method,
                       route: Route, phase: Phase, outcome: Outcome,
                       elapsedMilliseconds: Int? = nil, status: Int? = nil,
                       bytes: Int? = nil, responseKind: ResponseKind? = nil, failure: Failure? = nil) {
        let event = Event(id: UUID(), requestID: requestID, date: Date(), service: service,
                          method: method, route: route, phase: phase, outcome: outcome,
                          elapsedMilliseconds: elapsedMilliseconds, status: status,
                          bytes: bytes, responseKind: responseKind, failure: failure)
        lock.lock()
        ring[next] = event
        next = (next + 1) % Self.capacity
        count = min(count + 1, Self.capacity)
        let schedule = outcome == .failed && !writePending && file != nil
        if schedule {
            writePending = true
            // Preserve the triggering error even if a burst of successful
            // image requests overwrites the live ring before the delayed write.
            pendingFailureContext = Array(eventsLocked().suffix(Self.capacity / 2))
        }
        let expectedGeneration = generation
        lock.unlock()
        if schedule {
            // One coalesced write, only after an error. No idle timer or polling.
            io.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.persist(expectedGeneration: expectedGeneration)
            }
        }
    }

    public func measure(_ request: URLRequest, requestID: UUID = UUID(),
                        route: Route? = nil, phase: Phase = .http,
                        operation: () async throws -> (Data, URLResponse)) async throws -> (Data, URLResponse) {
        let service = Self.service(for: request.url)
        let method = Method(rawValue: (request.httpMethod ?? "GET").uppercased()) ?? .other
        let route = route ?? Self.route(for: request.url)
        let start = ProcessInfo.processInfo.systemUptime
        record(requestID: requestID, service: service, method: method, route: route,
               phase: phase, outcome: .started)
        do {
            let result = try await operation()
            let status = (result.1 as? HTTPURLResponse)?.statusCode
            let mime = result.1.mimeType?.lowercased() ?? ""
            let kind: ResponseKind = mime.contains("json") ? .json
                : mime.contains("html") ? .html : mime.hasPrefix("image/") ? .image : .other
            record(requestID: requestID, service: service, method: method, route: route,
                   phase: phase, outcome: (status ?? 0) >= 400 ? .failed : .succeeded,
                   elapsedMilliseconds: Int((ProcessInfo.processInfo.systemUptime - start) * 1000),
                   status: status, bytes: result.0.count, responseKind: kind)
            return result
        } catch {
            record(requestID: requestID, service: service, method: method, route: route,
                   phase: phase, outcome: .failed,
                   elapsedMilliseconds: Int((ProcessInfo.processInfo.systemUptime - start) * 1000),
                   failure: Failure(error))
            throw error
        }
    }

    private func eventsLocked() -> [Event] {
        (0..<count).compactMap { ring[(next - count + $0 + Self.capacity) % Self.capacity] }
    }

    public func events() -> [Event] {
        lock.lock(); defer { lock.unlock() }
        return eventsLocked()
    }

    private func persist(expectedGeneration: Int) {
        lock.lock()
        guard generation == expectedGeneration else { lock.unlock(); return }
        var seen = Set<UUID>()
        let events = (pendingFailureContext + Array(eventsLocked().suffix(Self.capacity / 2)))
            .filter { seen.insert($0.id).inserted }
        pendingFailureContext = []
        writePending = false
        lock.unlock()
        guard let file, let data = try? JSONEncoder().encode(Saved(sessionID: sessionID, events: events)),
              data.count <= Self.maximumFileBytes else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            var resource = file
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try resource.setResourceValues(values)
        } catch { /* Diagnostics must never fail or retry a business request. */ }
    }

    public func report() async -> Report {
        await withCheckedContinuation { continuation in
            io.async {
                var previous: [Event] = []
                if let file = self.file,
                   let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   size <= Self.maximumFileBytes,
                   let data = try? Data(contentsOf: file),
                   let saved = try? JSONDecoder().decode(Saved.self, from: data),
                   saved.sessionID != self.sessionID {
                    previous = Array(saved.events.suffix(Self.capacity))
                }
                continuation.resume(returning: Report(schemaVersion: 2, sessionID: self.sessionID,
                    generatedAt: Date(), appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                    build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                    previousFailureContext: previous, events: self.events()))
            }
        }
    }

    private func reset() {
        lock.lock()
        ring = Array(repeating: nil, count: Self.capacity)
        count = 0; next = 0; generation += 1; writePending = false
        pendingFailureContext = []
        lock.unlock()
    }

    public func clear() async {
        reset()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            io.async {
                if let file = self.file { try? FileManager.default.removeItem(at: file) }
                continuation.resume()
            }
        }
    }
}
