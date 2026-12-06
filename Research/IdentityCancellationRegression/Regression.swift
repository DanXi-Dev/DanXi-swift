import Foundation

enum FudanKit {
    struct Credential: Equatable { let username: String; let password: String }
    @MainActor final class CredentialStore {
        static let shared = CredentialStore()
        var credential: Credential? = Credential(username: "fixture", password: "fixture")
    }
}
enum UISFailure: Error { case expired }
struct UISChallenge { let id = UUID() }
enum UISStep { case authorized(URL), verification(UISChallenge) }
struct UISDiagnostic {
    enum Stage { case methods, policy, puzzle, smsDelivery, emailDelivery, qrImage, verification }
    let stage: Stage
    let resultCode: Int?, errorCode: Int?, httpStatus: Int?
    let elapsedMilliseconds: Int
}
@MainActor enum UISAccountSession {
    static var failLoad = false
    static func load(username: String) throws -> Data? {
        if failLoad { throw UISFailure.expired }
        return nil
    }
    static func save(_ data: Data, username: String) throws {}
}
actor BeginGate {
    var hold = false
    var entries = 0
    var waiters: [CheckedContinuation<Void, Never>] = []
    func enter() async {
        entries += 1
        if hold { await withCheckedContinuation { waiters.append($0) } }
    }
    func setHold(_ value: Bool) { hold = value }
    func release() { hold = false; let saved = waiters; waiters = []; saved.forEach { $0.resume() } }
}
actor UISAuthorization {
    static let gate = BeginGate()
    init(cookies: Data?, diagnostic: @escaping @Sendable (UISDiagnostic) -> Void) {}
    func begin(url: URL, callback: URL, username: String, password: String) async throws -> UISStep {
        await Self.gate.enter()
        return .verification(UISChallenge())
    }
    func savedCookies() throws -> Data { Data() }
    func cancel() {}
}

@main struct Regression {
    @MainActor static func settle(_ predicate: () -> Bool) async {
        for _ in 0..<10000 {
            if predicate() { return }
            await Task.yield()
        }
        preconditionFailure("Fixture did not settle")
    }
    @MainActor static func main() async throws {
        let broker = IdentityBroker()
        let url = URL(string: "https://id.example.test/authorize")!
        let callback = URL(string: "https://vpn.example.test/callback")!
        let credential = FudanKit.CredentialStore.shared.credential!
        func start() -> Task<URL, Error> {
            Task { try await broker.authorize(url, callback: callback, credential: credential) }
        }
        func expectFailure(_ task: Task<URL, Error>) async {
            if case .success = await task.result { preconditionFailure("Cancelled flow succeeded") }
        }
        let first = start()
        await settle { broker.presentation != nil }
        let oldID = broker.presentation!.id
        broker.cancel(request: oldID)
        await expectFailure(first)
        precondition(broker.paused && broker.presentation == nil)
        let previousEntries = await UISAuthorization.gate.entries
        for _ in 0..<100 {
            do { _ = try await broker.currentCredential(); preconditionFailure("Request admitted after cancel") }
            catch IdentityBroker.ConnectionPaused.cancelled {}
            await expectFailure(start())
        }
        let currentEntries = await UISAuthorization.gate.entries
        precondition(currentEntries == previousEntries)
        precondition(broker.presentation == nil)
        print("PASS: 100 background retries cannot reopen verification")

        broker.resume()
        let second = start()
        await settle { broker.presentation != nil }
        let secondID = broker.presentation!.id
        broker.dismissed(request: oldID)
        broker.cancel(request: oldID)
        precondition(broker.presentation?.id == secondID && !broker.paused)
        guard case .verification(let flow, _, "fixture") = broker.presentation!.content else { fatalError() }
        try await broker.complete(callback, flow: flow, request: secondID)
        let result = try await second.value
        precondition(result == callback && broker.presentation == nil)
        print("PASS: explicit resume succeeds; stale dismissal cannot cancel it")

        await UISAuthorization.gate.setHold(true)
        let expectedEntries = await UISAuthorization.gate.entries + 1
        let pending = start()
        while await UISAuthorization.gate.entries < expectedEntries { await Task.yield() }
        broker.cancel()
        broker.resume()
        let newer = start()
        await UISAuthorization.gate.release()
        await expectFailure(pending)
        await settle { broker.presentation != nil }
        let newerID = broker.presentation!.id
        guard case .verification(let newerFlow, _, "fixture") = broker.presentation!.content else { fatalError() }
        try await broker.complete(callback, flow: newerFlow, request: newerID)
        _ = try await newer.value
        print("PASS: cancelled in-flight UIS response cannot revive or clear a newer flow")

        UISAccountSession.failLoad = true
        await expectFailure(start())
        UISAccountSession.failLoad = false
        let afterLoadFailure = start()
        await settle { broker.presentation != nil }
        broker.dismissed(request: broker.presentation!.id)
        await expectFailure(afterLoadFailure)
        precondition(broker.paused && broker.presentation == nil)
        print("PASS: Keychain error releases flow state; swipe dismissal pauses retries")

        broker.resume()
        FudanKit.CredentialStore.shared.credential = nil
        let login = Task { try await broker.currentCredential() }
        await settle { broker.presentation != nil }
        broker.dismissed(request: broker.presentation!.id)
        if case .success = await login.result { preconditionFailure("Cancelled login succeeded") }
        precondition(broker.paused && broker.presentation == nil)
        print("PASS: cancelling login also closes the admission gate")
    }
}
