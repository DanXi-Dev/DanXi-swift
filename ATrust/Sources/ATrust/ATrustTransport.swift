import Foundation
import Network
import CryptoKit

@available(iOS 17.0, *)
public final class ATrustTransport: @unchecked Sendable {
    private let configuration: ATrustConfiguration
    private let proxy: ATrustLoopback
    private let http: URLSession
    private let faults: SessionFaults
    public var authenticationRejected: Bool { faults.rejected }
    private init(configuration: ATrustConfiguration, proxy: ATrustLoopback, port: UInt16, faults: SessionFaults) {
        self.configuration = configuration
        self.proxy = proxy
        self.faults = faults
        let configuration = URLSessionConfiguration.ephemeral
        var settings = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
        settings.allowFailover = false
        settings.applyCredential(username: proxy.username, password: proxy.password)
        configuration.proxyConfigurations = [settings]
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        http = URLSession(configuration: configuration)
    }
    public static func connect(session: ATrustSession, diagnostic: @escaping @Sendable (String, Int) -> Void = { _, _ in }) async throws -> ATrustTransport {
        let faults = SessionFaults()
        let proxy = try ATrustLoopback(session, diagnostic: { phase, code in
            if phase == "tunnel_auth", Self.invalidatesSession(code) { faults.reject() }
            diagnostic(phase, code)
        })
        let port = try await proxy.start()
        return ATrustTransport(configuration: session.configuration, proxy: proxy, port: port, faults: faults)
    }
    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, configuration.allows(url) else { throw ATrustFailure.unauthorizedResource }
        return try await http.data(for: request)
    }
    public func close() { http.invalidateAndCancel(); proxy.close() }
    deinit { close() }

    // Protocol session-invalid codes. Resource/process-policy denials must not
    // discard a valid session and send the user through identity verification.
    static func invalidatesSession(_ code: Int) -> Bool {
        code == 10000004 || code == 75500002
    }
}

private final class SessionFaults: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var rejected: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func reject() { lock.lock(); defer { lock.unlock() }; value = true }
}

/// Authenticated loopback bridge for URLSession. No system VPN or global hooks.
private final class ATrustLoopback: @unchecked Sendable {
    let username = UUID().uuidString
    let password = UUID().uuidString
    private let session: ATrustSession
    private let dialer: ATrustDialer
    private let listener: NWListener
    private let diagnostic: @Sendable (String, Int) -> Void
    private let queue = DispatchQueue(label: "atrust.listener", qos: .userInitiated)
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var streams: [UUID: NWByteStream] = [:]
    init(_ session: ATrustSession, diagnostic: @escaping @Sendable (String, Int) -> Void) throws {
        self.session = session
        self.diagnostic = diagnostic
        dialer = try ATrustDialer(session: session, diagnostic: diagnostic)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                var pending: CheckedContinuation<UInt16, Error>? = continuation
                self.listener.stateUpdateHandler = { [weak self] state in
                    guard let active = pending else { return }
                    switch state {
                    case .ready:
                        pending = nil
                        if let port = self?.listener.port { active.resume(returning: port.rawValue) }
                        else { active.resume(throwing: URLError(.cannotConnectToHost)) }
                    case .failed(let error): pending = nil; active.resume(throwing: error)
                    case .cancelled: pending = nil; active.resume(throwing: CancellationError())
                    default: break
                    }
                }
                self.listener.newConnectionHandler = { [weak self] connection in
                    guard let self else { connection.cancel(); return }
                    guard self.tasks.count < 16 else { connection.cancel(); return }
                    let id = UUID(), stream = NWByteStream(connection)
                    self.streams[id] = stream
                    self.tasks[id] = Task { [weak self = self] in
                        guard let self else { stream.close(); return }
                        defer { stream.close(); self.queue.async { self.tasks.removeValue(forKey: id); self.streams.removeValue(forKey: id) } }
                        do { try await self.serve(stream) }
                        catch { self.diagnostic("relay_failed", (error as NSError).code) }
                    }
                }
                self.listener.start(queue: self.queue)
            }
        }
    }
    func close() {
        listener.cancel()
        queue.async {
            for task in self.tasks.values { task.cancel() }
            for stream in self.streams.values { stream.close() }
            self.tasks.removeAll(); self.streams.removeAll()
        }
    }
    private func serve(_ local: NWByteStream) async throws {
        diagnostic("loopback_accepted", 0)
        try await local.start()
        let deadline = Task { try? await Task.sleep(nanoseconds: 25_000_000_000); if !Task.isCancelled { local.close() } }
        defer { deadline.cancel() }
        let hello = try await local.exact(2)
        guard hello[0] == 5, hello[1] > 0 else { throw URLError(.badServerResponse) }
        let methods = try await local.exact(Int(hello[1]))
        guard methods.contains(2) else { try await local.send(Data([5, 255])); return }
        try await local.send(Data([5, 2]))
        let login = try await local.exact(2)
        guard login[0] == 1 else { throw URLError(.userAuthenticationRequired) }
        let user = try await local.exact(Int(login[1]))
        let length = try await local.exact(1)
        let secret = try await local.exact(Int(length[0]))
        guard user == Data(username.utf8), secret == Data(password.utf8) else {
            try await local.send(Data([1, 1])); return
        }
        try await local.send(Data([1, 0]))
        diagnostic("loopback_authenticated", 0)
        let request = try await local.exact(4)
        guard request[0] == 5, request[1] == 1, request[2] == 0 else { throw URLError(.unsupportedURL) }
        let host: String
        switch request[3] {
        case 1: host = try await local.exact(4).map(String.init).joined(separator: ".")
        case 3:
            let size = try await local.exact(1)
            let data = try await local.exact(Int(size[0]))
            guard let value = String(data: data, encoding: .utf8) else { throw URLError(.badURL) }
            host = value.lowercased()
        default: throw URLError(.unsupportedURL)
        }
        let bytes = try await local.exact(2)
        let port = Int(bytes[0]) * 256 + Int(bytes[1])
        guard session.configuration.allowsDestination(host, port) else {
            try await local.send(Data([5, 2, 0, 1, 0, 0, 0, 0, 0, 0])); return
        }
        let (remote, leftover) = try await dialer.connect(host: host, port: port)
        defer { remote.close() }
        try await local.send(Data([5, 0, 0, 1, 127, 0, 0, 1, 0, 0]))
        deadline.cancel()
        if !leftover.isEmpty { try await local.send(leftover) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await Self.copy(from: local, to: remote) }
            group.addTask { try await Self.copy(from: remote, to: local) }
            _ = try await group.next()
            group.cancelAll()
            local.close(); remote.close()
        }
    }
    private static func copy(from source: NWByteStream, to target: NWByteStream) async throws {
        while !Task.isCancelled {
            let data = try await source.read()
            if data.isEmpty { return }
            try await target.send(data)
        }
    }
}
