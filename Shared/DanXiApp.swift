import SwiftUI
import FudanKit
import DanXiUI
import DanXiKit
import ViewUtils
import Utils
import TipKit
import CampusIntegration

@main
struct DanXiApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    #endif

    init() {
        CampusAccess.prepareForLaunch()
        CampusConnection.prepare()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .task(priority: .background) {
                    if #available(iOS 17.0, *) {
                        try? Tips.configure([
                            .displayFrequency(.weekly)
                        ])
                    }
                    ConfigurationCenter.initialFetch()
                }
        }
    }
}
