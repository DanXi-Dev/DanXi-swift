import SwiftUI
#if os(watchOS)
import Utils
#else
import Disk
#endif

public protocol ClearableStorage {
    func clearCache() async throws
}

@MainActor
public class CampusModel: ObservableObject {
    
    public static let shared = CampusModel()
    
    @Published public var studentType: StudentType {
        didSet { CredentialStore.shared.studentType = studentType }
    }
    @Published public var loggedIn: Bool // cannot use computed property from credential store because it won't trigger SwiftUI reload
    private let clearableStores: [any ClearableStorage]
    
    public init() {
        studentType = CredentialStore.shared.studentType
        if CredentialStore.shared.credential != nil {
            loggedIn = true
        } else {
            loggedIn = false
        }
        clearableStores = [
            MyStore.shared,
            ElectricityStore.shared,
            WalletStore.shared,
            ProfileStore.shared,
            UndergraduateAnnouncementStore.shared,
            PostgraduateAnnouncementStore.shared,
            BusStore.shared,
            SportStore.shared,
            SportsReservationStore.shared,
            ClassroomStore.shared,
            UndergraduateCourseStore.shared,
            GraduateCourseStore.shared,
            SemesterStartDateStore.shared
        ]
    }
    
    private static func resetSessions() async {
        await WebVPNManager.shared.reset()
        await Authenticator.shared.resetLoginStatus()
    }

    public func login(username: String, password: String, challenge: AuthenticationAPI.CaptchaChallenge? = nil, verifyCode: String = "") async throws {
        loggedIn = false

        HTTPCookieStorage.shared.removeCookies(since: Date.distantPast)
        await Self.resetSessions()

        do {
            let accepted: Bool
            if let challenge {
                guard challenge.username == username else { throw CampusError.loginFailed }
                accepted = try await AuthenticationAPI.checkUserCredential(password: password, challenge: challenge, verifyCode: verifyCode)
            } else {
                accepted = try await AuthenticationAPI.checkUserCredential(username: username, password: password)
            }
            guard accepted else {
                throw CampusError.invalidCredentials
            }
            CredentialStore.shared.credential = Credential(username: username, password: password)
            loggedIn = true
        } catch {
            CredentialStore.shared.credential = nil
            loggedIn = false
            HTTPCookieStorage.shared.removeCookies(since: Date.distantPast)
            await Self.resetSessions()
            throw error
        }
    }
    
    /// Bypass correctness check, only store the credential.
    ///
    /// - Warning:
    /// This may lead to following API calls to fail.
    public func forceLogin(username: String, password: String) {
        CredentialStore.shared.credential = Credential(username: username, password: password)
        loggedIn = true
    }
    
    public func logout() {
        CredentialStore.shared.credential = nil
        loggedIn = false
        
        // remove all cookies
        HTTPCookieStorage.shared.removeCookies(since: Date.distantPast)
        WebVPNCookieStore.clear()
        
        let clearableStores = self.clearableStores
        // clear cache
        Task(priority: .background) {
            await Self.resetSessions()
            for store in clearableStores {
                try? await store.clearCache()
            }
            
            // reset user defaults
            let defaults = UserDefaults.standard
            let dictionary = defaults.dictionaryRepresentation()
            dictionary.keys.forEach { key in
                if key.hasPrefix("fdutools") {
                    defaults.removeObject(forKey: key)
                }
            }
            
            // remove contents on disk
            try Disk.remove("fdutools", from: .appGroup)
        }
    }
}

public enum StudentType: Int, Codable {
    case undergrad = 0
    case grad
    case staff
}
