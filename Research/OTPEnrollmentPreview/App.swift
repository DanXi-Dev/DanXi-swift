import SwiftUI
import UISAuthenticationUI

@main struct EnrollmentPreviewApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                Form { UISOTPEnrollmentButton(account: "simulator-fixture") }
            }
        }
    }
}
