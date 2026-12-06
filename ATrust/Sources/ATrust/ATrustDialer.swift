import Foundation
import CryptoKit

actor ATrustDialer {
    private let session: ATrustSession
    private let plan: ATrustResourcePlan
    private let diagnostic: @Sendable (String, Int) -> Void
    private var cache: [String: (addresses: [String], expires: Date)] = [:]
    init(session: ATrustSession, diagnostic: @escaping @Sendable (String, Int) -> Void) throws {
        self.session = session; self.plan = try ATrustResourcePlan(session); self.diagnostic = diagnostic
    }
    func connect(host: String, port: Int) async throws -> (NWByteStream, Data) {
        let resolved: [String]
        if SangforAddressBytes.ipv4(host) != nil || plan.table.matchTcp(destinationHost: host, port: port) != nil {
            resolved = []
        } else { resolved = try await resolve(host) }
        let target = try plan.target(host: host, port: port, resolved: resolved)
        return try await open(target: target, port: port)
    }
    private func resolve(_ host: String) async throws -> [String] {
        if let addresses = plan.dns[host], !addresses.isEmpty { return addresses }
        if let entry = cache[host], entry.expires > Date() { return entry.addresses }
        let query = try CampusDNS.query(host)
        var failure: Error = URLError(.cannotFindHost)
        for resolver in plan.resolvers.prefix(2) {
            do {
                let target = try plan.target(host: resolver, port: 53, resolved: [])
                let (stream, tail) = try await open(target: target, port: 53)
                defer { stream.close() }
                guard tail.isEmpty else { throw URLError(.badServerResponse) }
                let timeout = Task { try? await Task.sleep(nanoseconds: 5_000_000_000); if !Task.isCancelled { stream.close() } }
                defer { timeout.cancel() }
                var message = ATrustL3Protocol.bigEndian16(UInt16(query.count)); message.append(query)
                try await stream.send(message)
                let length = try await stream.exact(2)
                let response = try await stream.exact(Int(length[0]) * 256 + Int(length[1]))
                let answer = try CampusDNS.addresses(response, query: query)
                guard !answer.addresses.isEmpty else { throw URLError(.cannotFindHost) }
                cache[host] = (answer.addresses, Date().addingTimeInterval(TimeInterval(min(answer.ttl, 300))))
                diagnostic("campus_dns_ready", answer.addresses.count)
                return answer.addresses
            } catch { failure = error }
        }
        throw failure
    }
    private func open(target: (route: ATrustRoute, dialHost: String, node: ATrustNodeEndpoint), port: Int) async throws -> (NWByteStream, Data) {
        diagnostic("resource_matched", 0)
        let pins = session.configuration.nodeDigests(host: target.node.host, port: target.node.port, gateway: session.certificateDigests)
        let remote = NWByteStream.tls(host: target.node.host, port: target.node.port, serverName: session.configuration.gateway.host!, digests: pins, diagnostic: diagnostic)
        let deadline = Task { try? await Task.sleep(nanoseconds: 20_000_000_000); if !Task.isCancelled { remote.close() } }
        defer { deadline.cancel() }
        do {
        try await remote.start()
        diagnostic("node_tls_ready", 0)
        let destination = "\(target.dialHost):\(port)"
        let path = Bundle.main.executablePath ?? ProcessInfo.processInfo.processName
        let fingerprint = Data(SHA256.hash(data: Data(path.utf8))).hex
        #if os(iOS)
        let platform = "iOS"
        #else
        let platform = "Mac"
        #endif
        let process = ATrustProcessInfo(name: URL(fileURLWithPath: path).lastPathComponent, path: path,
            fingerprint: fingerprint, version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development", platform: platform)
        let auth = ATrustTcpTunnelAuthRequest(sid: session.sid, appId: target.route.appId,
            url: "tcp://" + destination, deviceId: session.deviceID, connectionId: session.connectionID,
            procHash: fingerprint,
            userName: session.username, lang: "zh-CN", destAddr: destination, process: process)
        let message = try ATrustTcpTunnelProtocol.handshakeMessage(auth, signKey: [UInt8](session.signKey), host: target.dialHost, port: port)
        try await remote.send(message)
        let parser = ATrustTcpTunnelHandshakeParser()
        var received = 0, leftover = Data()
        while parser.response == nil {
            let data = try await remote.read()
            received += data.count
            guard !data.isEmpty, received <= 131072 else { throw URLError(.badServerResponse) }
            if let tail = try parser.add(data) { leftover = tail }
        }
        if let response = parser.response {
            diagnostic("tunnel_auth", response.authCode)
            diagnostic("tunnel_connect", response.connectStatus)
            for (name, words) in [("signature", ["sig", "签名"]), ("parameter", ["parameter", "参数", "数据"]),
                ("session", ["session", "会话", "登录"]), ("process", ["process", "进程"]), ("resource", ["resource", "资源"])] {
                if words.contains(where: { response.authMessage.lowercased().contains($0) }) { diagnostic("tunnel_rejection_" + name, response.authCode) }
            }
        }
        guard let response = parser.response, response.authCode == 0, response.connectStatus == 0 else {
            throw ATrustFailure.gateway("tunnel", parser.response?.authCode == 0 ? parser.response!.connectStatus : parser.response?.authCode ?? -1)
        }
        return (remote, leftover)
        } catch { remote.close(); throw error }
    }
}
