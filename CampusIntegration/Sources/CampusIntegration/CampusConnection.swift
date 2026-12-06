import Foundation
import SwiftUI
import UISAuthenticationUI
import FudanKit
import FudanUI
import Utils

/// The sole composition root connecting a vendor transport to university
/// identity and the app. Business and image code only use CampusAccess.
public enum CampusConnection {
    @MainActor public static func prepare() {
        if #available(iOS 17, *) { CampusAccess.shared.install(transport: CampusRouter.shared, name: "内置 aTrust") }
    }
}

public struct CampusConnectionUI: ViewModifier {
    @ObservedObject private var broker = IdentityBroker.shared
    @ObservedObject private var campus = CampusModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var retrying = false
    @State private var sheetDismissing = false
    @State private var retryError: String?
    public init() {}
    public func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            if broker.paused {
                HStack {
                    Text(retryError ?? "校园连接已暂停")
                        .font(.footnote)
                    Spacer()
                    Button("继续验证") {
                        guard !retrying, #available(iOS 17, *) else { return }
                        retrying = true; retryError = nil
                        Task { @MainActor in
                            defer { retrying = false }
                            await CampusRouter.shared.reset()
                            broker.resume()
                            do { try await CampusRouter.shared.prepare() }
                            catch {
                                broker.cancel()
                                if !(error is CancellationError) { retryError = error.localizedDescription }
                            }
                        }
                    }
                    .disabled(retrying || sheetDismissing)
                }
                .padding(.horizontal).padding(.vertical, 8)
                .background(.bar)
            }
        }
        .sheet(item: Binding(get: { broker.presentation }, set: { value in
            // Handle interactive dismissal against its current identity, not a
            // delayed onDismiss callback that could cancel a newer challenge.
            if value == nil, let request = broker.presentation {
                sheetDismissing = true
                broker.dismissed(request: request.id)
            }
        }), onDismiss: { sheetDismissing = false }) { request in
            switch request.content {
            case .login:
                LoginSheet()
            case .verification(let flow, let challenge, let username):
                UISVerificationView(flow: flow, challenge: challenge, otpAccount: username, onComplete: { callback in
                    try await broker.complete(callback, flow: flow, request: request.id)
                }, onCancel: {
                    sheetDismissing = true
                    broker.cancel(request: request.id)
                })
            }
        }
        .onChange(of: campus.loggedIn) { loggedIn in
            if loggedIn {
                broker.resume()
                retryError = nil
            } else {
                broker.cancel()
                if #available(iOS 17, *) { Task { await CampusRouter.shared.reset() } }
            }
        }
        .onChange(of: scenePhase) { phase in
            // Keep the identity challenge while the user reads an SMS/email or
            // switches to the university authenticator. No data tunnel exists
            // until that challenge completes.
            if phase == .background, broker.presentation == nil, #available(iOS 17, *) {
                Task { await CampusRouter.shared.reset() }
            }
        }
    }
}
