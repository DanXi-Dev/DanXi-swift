import Foundation
import Network
import Security
import CryptoKit

/// One outstanding read and one outstanding send per direction keep relay
/// buffering bounded. Cancellation closes the socket and resumes pending I/O.
final class NWByteStream: @unchecked Sendable {
    let connection: NWConnection
    private let queue = DispatchQueue(label: "atrust.stream", qos: .userInitiated)
    init(_ connection: NWConnection) { self.connection = connection }
    deinit { connection.cancel() }

    static func tls(host: String, port: Int, serverName: String, digests: [String], diagnostic: @escaping @Sendable (String, Int) -> Void = { _, _ in }) -> NWByteStream {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(options.securityProtocolOptions, serverName)
        if !digests.isEmpty {
            sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, trust, complete in
                diagnostic("node_certificate_received", digests.count)
                let value = sec_trust_copy_ref(trust).takeRetainedValue()
                // Certificates must match gateway material or the separately
                // reviewed endpoint pin. There is no accept-any mode.
                guard let chain = SecTrustCopyCertificateChain(value) as? [SecCertificate], let leaf = chain.first else { complete(false); return }
                let der = SecCertificateCopyData(leaf) as Data
                let digest = Data(SHA256.hash(data: der)).hex
                let matches = digests.contains(where: { $0.uppercased() == digest })
                diagnostic("node_certificate_match", matches ? 1 : 0)
                complete(matches)
            }, DispatchQueue.global(qos: .userInitiated))
        }
        return NWByteStream(NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: NWParameters(tls: options)))
    }

    func start() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    var pending: CheckedContinuation<Void, Error>? = continuation
                    let settle: (Error?) -> Void = { error in
                        guard let active = pending else { return }
                        pending = nil
                        self.connection.stateUpdateHandler = nil
                        if let error { active.resume(throwing: error); self.close() }
                        else { active.resume() }
                    }
                    self.connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready: settle(nil)
                        case .failed(let error): settle(error)
                        case .waiting(let error): settle(error)
                        case .cancelled: settle(CancellationError())
                        default: break
                        }
                    }
                    self.queue.asyncAfter(deadline: .now() + 15) { if pending != nil { settle(URLError(.timedOut)) } }
                    self.connection.start(queue: self.queue)
                }
            }
        } onCancel: { self.close() }
    }

    func read(maximum: Int = 65536) async throws -> Data {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: maximum) { data, _, complete, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: data ?? Data()) }
                }
            }
        } onCancel: { self.close() }
    }
    func exact(_ count: Int) async throws -> Data {
        var value = Data()
        while value.count < count {
            let part = try await read(maximum: count - value.count)
            guard !part.isEmpty else { throw URLError(.networkConnectionLost) }
            value.append(part)
        }
        return value
    }
    func send(_ data: Data) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        } onCancel: { self.close() }
    }
    func close() { connection.cancel() }
}
