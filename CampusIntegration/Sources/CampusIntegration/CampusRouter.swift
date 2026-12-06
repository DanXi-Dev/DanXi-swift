import Foundation
import ATrust
import CampusNetwork
import FudanKit
import Utils

@available(iOS 17, *)
actor CampusRouter: CampusHTTPTransport {
    static let shared = CampusRouter()
    nonisolated var route: CampusRoute { UserDefaults.standard.bool(forKey: CampusAccess.systemOnlyKey) ? .system : .embedded }
    private let direct = SystemHTTPTransport()
    private var provider: ATrustProvider?
    private var credential: FudanKit.Credential?
    private var generation = UUID()

    func reset() async {
        generation = UUID()
        let previous = provider; provider = nil; credential = nil
        await previous?.close()
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if route == .system { return try await direct.data(for: request) }
        return try await readyProvider().data(for: request)
    }

    func prepare() async throws {
        guard route != .system else { return }
        try await readyProvider().prepare()
    }

    private func readyProvider() async throws -> ATrustProvider {
        let expectedGeneration = generation
        let current = try await IdentityBroker.shared.currentCredential()
        try Task.checkCancellation()
        guard generation == expectedGeneration else { throw CancellationError() }
        if current != credential {
            let previous = provider
            credential = current
            let next = ATrustProvider(configuration: CampusProviderConfiguration.native, account: current.username, authorize: { url in
                try await IdentityBroker.shared.authorize(url, callback: CampusProviderConfiguration.native.callbackURL, credential: current)
            }, diagnostic: Self.record)
            provider = next
            await previous?.close()
            guard generation == expectedGeneration, credential == current, provider === next else {
                throw CancellationError()
            }
        }
        try Task.checkCancellation()
        guard let provider else { throw CancellationError() }
        return provider
    }

    private nonisolated static func record(_ phase: String, _ code: Int) {
        let stage: NetworkDiagnostics.Phase
        switch phase {
        case "session_loaded", "session_load_failed": stage = .sessionLoad
        case "session_missing": stage = .sessionMissing
        case "session_restore_started", "session_restored", "session_restore_failed": stage = .sessionRestore
        case "session_restore_invalid": stage = .sessionInvalid
        case "session_rejected": stage = .sessionRejected
        case "session_saved", "session_save_failed": stage = .sessionSave
        case "session_transport_rejected": stage = .sessionTransportRejected
        case "node_certificate_match", "node_tls_ready": stage = .nodeTLS
        case "tunnel_auth", "tunnel_connect": stage = .tunnelAuthentication
        case "campus_dns_ready": stage = .campusDNS
        case "relay_failed": stage = .transport
        default: return
        }
        let failed = phase == "relay_failed" || phase == "node_certificate_match" && code == 0
            || ["tunnel_auth", "tunnel_connect"].contains(phase) && code != 0
            || ["session_load_failed", "session_restore_failed", "session_restore_invalid", "session_save_failed", "session_rejected", "session_transport_rejected"].contains(phase)
        NetworkDiagnostics.shared.record(requestID: UUID(), service: .campus, method: .other,
            route: .campusTunnel, phase: stage, outcome: phase == "session_restore_started" ? .started : failed ? .failed : .succeeded,
            failure: failed ? .init(NSError(domain: "CampusAccess.Protocol", code: code)) : nil)
    }
}
