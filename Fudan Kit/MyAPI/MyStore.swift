import Foundation

public actor MyStore: ClearableStorage {
    public static let shared = MyStore()
    
    let dataValidFor: TimeInterval = 1 * 60 * 60
    public var lastUpdated = Date.distantPast
    public var outdated: Bool {
        lastUpdated + dataValidFor < Date.now
    }
    
    public func clearCache() {
        electricityLog = nil
        historyLogin?.task.cancel()
        historyLogin = nil
    }
    
    var electricityLog: [ElectricityLog]? = nil
    private var logAccount: String?

    public struct HistoryChallenge: Error, Identifiable {
        public var id: UUID { challenge.id }
        public let flow: SecondaryAuthentication
        public let challenge: SecondaryAuthentication.Challenge
    }

    private var historyLogin: (credential: Credential, id: UUID, task: Task<Void, Error>)?

    private func signInForHistory(credential: Credential) async throws {
        if let historyLogin, historyLogin.credential == credential { return try await historyLogin.task.value }
        let id = UUID()
        let task = Task {
            let flow = SecondaryAuthentication(service: MyAPI.loginURL, credential: credential)
            if case .verification(let challenge) = try await flow.begin() {
                throw HistoryChallenge(flow: flow, challenge: challenge)
            }
        }
        historyLogin = (credential, id, task)
        defer { if historyLogin?.id == id { historyLogin = nil } }
        try await task.value
    }
    
    public func getCachedElectricityLogs(allowLogin: Bool = true) async throws -> [ElectricityLog] {
        if let electricityLog, logAccount == CredentialStore.shared.credential?.username {
            return electricityLog
        }
        
        return try await getRefreshedElectricityLogs(allowLogin: allowLogin)
    }
    
    public func getRefreshedElectricityLogs(allowLogin: Bool = true) async throws -> [ElectricityLog] {
        let credential = CredentialStore.shared.credential
        let electricityLog: [ElectricityLog]
        if let credential, try OTPKeyStore.load(for: credential.username) != nil {
            do {
                electricityLog = try await MyAPI.getElectricityLogs(allowLogin: false)
            } catch MyAPI.HistoryAccessError.verificationRequired {
                try await signInForHistory(credential: credential)
                electricityLog = try await MyAPI.getElectricityLogs(allowLogin: false)
            }
        } else {
            electricityLog = try await MyAPI.getElectricityLogs(allowLogin: allowLogin)
        }
        try Task.checkCancellation()
        guard credential == CredentialStore.shared.credential else { throw CancellationError() }
        logAccount = credential?.username
        self.electricityLog = electricityLog
        self.lastUpdated = Date.now
        return electricityLog
    }
    
    public func setupPreivew(electricity: [ElectricityLog]) {
        logAccount = CredentialStore.shared.credential?.username
        electricityLog = electricity
    }
}
