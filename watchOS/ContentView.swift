import SwiftUI
import FudanUI
import FudanKit
import ViewUtils
import Utils

struct ContentView: View {
    @StateObject private var navigator = AppNavigator()
    @StateObject private var tabViewModel = TabViewModel()
    @StateObject private var campusNavigator = CampusNavigator()
    @ObservedObject private var campusModel = CampusModel.shared
    
    @State private var showLoginSheet = false
    
    private func syncCredentials() async throws {
        let state = try await requestCredentialTransfer()
        switch state {
        case .isLogged(let username, let password, let studentType):
            campusModel.forceLogin(username: username, password: password)
            campusModel.studentType = studentType
        case .notLogged:
            campusModel.logout()
        }
    }
    
    private func handleOpenURL(_ url: URL) {
        guard url.scheme == "fduhole",
              url.host == "navigation" else {
            return
        }

        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard path == "campus",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let section = components.queryItems?.first(where: { $0.name == "section" })?.value else {
            return
        }

        campusNavigator.navigate(to: section)
    }
    
    var body: some View {
        Group {
            if campusModel.loggedIn {
                CampusContent()
            } else {
                NavigationStack {
                    WatchWelcomePage(showLoginSheet: $showLoginSheet, syncOperation: syncCredentials)
                }
            }
        }
        .environmentObject(navigator)
        .environmentObject(tabViewModel)
        .environmentObject(campusNavigator)
        .onOpenURL { url in
            handleOpenURL(url)
        }
        .sheet(isPresented: $showLoginSheet) {
            LoginSheet()
        }
    }
}
