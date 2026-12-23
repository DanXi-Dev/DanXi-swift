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
    
    private func perform<T>(allowLogin: Bool, _ operation: (Bool) async throws -> T) async throws -> (Credential?, T) {
        let credential = CredentialStore.shared.credential
        let result: T
        if let credential, try OTPKeyStore.load(for: credential.username) != nil {
            do {
                result = try await operation(false)
            } catch MyAPI.HistoryAccessError.verificationRequired {
                do {
                    try await signInForHistory(credential: credential)
                } catch is HistoryChallenge where Task.isCancelled || credential != CredentialStore.shared.credential {
                    throw CancellationError()
                }
                result = try await operation(false)
            }
        } else {
            result = try await operation(allowLogin)
        }
        try Task.checkCancellation()
        guard credential == CredentialStore.shared.credential else { throw CancellationError() }
        return (credential, result)
    }

    func fetch(_ request: URLRequest, allowLogin: Bool = true) async throws -> Data {
        try await perform(allowLogin: allowLogin) { try await MyAPI.fetch(request, allowLogin: $0) }.1
    }

    public func getCachedElectricityLogs(allowLogin: Bool = true) async throws -> [ElectricityLog] {
        if let electricityLog, logAccount == CredentialStore.shared.credential?.username {
            return electricityLog
        }
        
        return try await getRefreshedElectricityLogs(allowLogin: allowLogin)
    }
    
    public func getRefreshedElectricityLogs(allowLogin: Bool = true) async throws -> [ElectricityLog] {
        let (credential, electricityLog) = try await perform(allowLogin: allowLogin) {
            try await MyAPI.getElectricityLogs(allowLogin: $0)
        }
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
