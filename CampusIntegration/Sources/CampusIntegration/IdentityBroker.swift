import Foundation
import SwiftUI
import UISAuthentication
import FudanKit
import Utils

@MainActor final class IdentityBroker: ObservableObject {
    static let shared = IdentityBroker()
    struct Presentation: Identifiable {
        let id = UUID()
        enum Content { case login, verification(UISAuthorization, UISChallenge, String) }
        let content: Content
    }
    @Published private(set) var presentation: Presentation?
    @Published private(set) var paused = false
    private var activeFlowID: UUID?

    enum ConnectionPaused: Error, LocalizedError {
        case cancelled
        var errorDescription: String? { "校园验证已取消，可点“继续验证”恢复连接。" }
    }

    func resume() { paused = false }

    private func checkEnabled() throws {
        try Task.checkCancellation()
        guard !paused else { throw ConnectionPaused.cancelled }
    }
    private var callbackWaiter: CheckedContinuation<URL, Error>?
    private var credentialWaiters: [CheckedContinuation<FudanKit.Credential, Error>] = []
    private var flow: UISAuthorization?
    private var account: FudanKit.Credential?

    func currentCredential() async throws -> FudanKit.Credential {
        try checkEnabled()
        if let credential = FudanKit.CredentialStore.shared.credential { return credential }
        return try await withCheckedThrowingContinuation { continuation in
            credentialWaiters.append(continuation)
            if presentation == nil { presentation = Presentation(content: .login) }
        }
    }

    func authorize(_ url: URL, callback: URL, credential: FudanKit.Credential) async throws -> URL {
        try checkEnabled()
        guard account == nil, FudanKit.CredentialStore.shared.credential == credential else { throw UISFailure.expired }
        let flowID = UUID()
        activeFlowID = flowID
        account = credential
        defer {
            if activeFlowID == flowID { activeFlowID = nil; account = nil; self.flow = nil }
        }
        let flow = UISAuthorization(cookies: try UISAccountSession.load(username: credential.username), diagnostic: Self.recordIdentity)
        self.flow = flow
        let result = try await flow.begin(url: url, callback: callback, username: credential.username, password: credential.password)
        try checkEnabled()
        guard activeFlowID == flowID, FudanKit.CredentialStore.shared.credential == credential else { throw UISFailure.expired }
        switch result {
        case .authorized(let callback):
            NetworkDiagnostics.shared.record(requestID: UUID(), service: .uis, method: .other,
                route: .direct, phase: .identityAuthorization, outcome: .succeeded)
            guard FudanKit.CredentialStore.shared.credential == credential else { throw UISFailure.expired }
            let cookies = try await flow.savedCookies()
            try checkEnabled()
            guard activeFlowID == flowID, FudanKit.CredentialStore.shared.credential == credential else { throw UISFailure.expired }
            try UISAccountSession.save(cookies, username: credential.username)
            return callback
        case .verification(let challenge):
            NetworkDiagnostics.shared.record(requestID: UUID(), service: .uis, method: .other,
                route: .direct, phase: .identityVerification, outcome: .started)
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { continuation in
                    callbackWaiter = continuation
                    presentation = Presentation(content: .verification(flow, challenge, credential.username))
                }
            } onCancel: {
                Task { @MainActor in
                    guard self.activeFlowID == flowID else { return }
                    self.cancel(suspend: false)
                }
            }
        }
    }

    func complete(_ callback: URL, flow: UISAuthorization, request: UUID) async throws {
        guard !paused, presentation?.id == request, self.flow === flow, let account,
              FudanKit.CredentialStore.shared.credential == account else { throw UISFailure.expired }
        let cookies = try await flow.savedCookies()
        guard !paused, presentation?.id == request, self.flow === flow,
              FudanKit.CredentialStore.shared.credential == account else { throw UISFailure.expired }
        try UISAccountSession.save(cookies, username: account.username)
        let waiter = callbackWaiter; callbackWaiter = nil; presentation = nil
        waiter?.resume(returning: callback)
    }

    private nonisolated static func recordIdentity(_ event: UISDiagnostic) {
        let phase: NetworkDiagnostics.Phase
        switch event.stage {
        case .methods: phase = .verificationMethods
        case .policy: phase = .verificationPolicy
        case .puzzle: phase = .verificationPuzzle
        case .smsDelivery: phase = .smsDelivery
        case .emailDelivery: phase = .emailDelivery
        case .qrImage: phase = .verificationQR
        case .verification: phase = .verificationSubmit
        }
        let accepted = event.resultCode == 200 || event.stage == .methods && event.resultCode == 4340
        let failed = event.errorCode != nil || !accepted
        let code = event.errorCode ?? event.resultCode ?? -1
        NetworkDiagnostics.shared.record(requestID: UUID(), service: .uis,
            method: event.stage == .policy || event.stage == .puzzle ? .GET : .POST,
            route: .direct, phase: phase, outcome: failed ? .failed : .succeeded,
            elapsedMilliseconds: event.elapsedMilliseconds, status: event.httpStatus,
            failure: failed ? .init(NSError(domain: "UniversityIdentity.Protocol", code: code)) : nil)
    }

    func cancel(request: UUID) {
        guard presentation?.id == request else { return }
        cancel()
    }

    func cancel(suspend: Bool = true) {
        // Close the admission gate before resuming requests: their error/retry
        // handlers can otherwise immediately present another challenge.
        if suspend { paused = true }
        activeFlowID = nil
        let cancelledFlow = flow; flow = nil; account = nil
        let waiter = callbackWaiter; callbackWaiter = nil; presentation = nil
        waiter?.resume(throwing: CancellationError())
        let waiting = credentialWaiters; credentialWaiters.removeAll()
        for waiter in waiting { waiter.resume(throwing: CancellationError()) }
        if let cancelledFlow { Task { await cancelledFlow.cancel() } }
    }

    func dismissed(request: UUID) {
        guard presentation?.id == request else { return }
        if !credentialWaiters.isEmpty, let credential = FudanKit.CredentialStore.shared.credential {
            let waiting = credentialWaiters; credentialWaiters.removeAll()
            presentation = nil
            waiting.forEach { $0.resume(returning: credential) }
        } else { cancel(request: request) }
    }
}
