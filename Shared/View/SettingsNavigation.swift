import SwiftUI
import DanXiUI
import ViewUtils
import Utils

enum SettingsSection: Hashable {
    case about
    case credit
    case debug
    
    @ViewBuilder
    var destination: some View {
        switch self {
        case .about:
            AboutPage()
        case .credit:
            CreditPage()
        case .debug:
            DebugPage()
        }
    }
}

struct SettingsNavigation<Label: View>: View {
    @EnvironmentObject private var navigator: AppNavigator
    let label: () -> Label
    
    var body: some View {
        label()
            .navigationDestination(for: SettingsSection.self) { section in
                section.destination
            }
            .navigationDestination(for: DanXiUI.ForumSettingsSection.self) { section in
                section.destination
            }
    }
}

struct SettingsContent: View {
    @EnvironmentObject private var tabViewModel: TabViewModel
    @EnvironmentObject private var navigator: AppNavigator
    @State private var path = NavigationPath()
    
    func appendContent(value: any Hashable) {
        path.append(value)
    }
    
    func appendDetail(value: any Hashable) {
        path.append(value)
    }
    
    var body: some View {
        NavigationStack(path: $path) {
            SettingsNavigation {
                SettingsPage()
            }
        }
        .onReceive(navigator.contentSubject) { value in
            appendContent(value: value)
        }
        .onReceive(navigator.detailSubject) { value, _ in
            if navigator.isCompactMode {
                appendDetail(value: value)
            }
        }
        .onReceive(AppEvents.foldedContentSettings) { _ in
            path.append(ForumSettingsSection.foldedContent)
        }
        .onReceive(AppEvents.notificationSettings) { _ in
            path.append(ForumSettingsSection.notification)
        }
        .onReceive(tabViewModel.navigationControl) { _ in
            if path.isEmpty {
                tabViewModel.scrollControl.send()
            } else {
                path.removeLast(path.count)
            }
        }
    }
}

private enum SettingsDetailRoot {
    case settings(SettingsSection)
    case forumSettings(DanXiUI.ForumSettingsSection)
}

struct SettingsDetail: View {
    var body: some View {
        DetailNavigationStack(
            resolveRoot: { item -> SettingsDetailRoot? in
                if let section = item as? SettingsSection {
                    return .settings(section)
                }
                if let section = item as? DanXiUI.ForumSettingsSection {
                    return .forumSettings(section)
                }
                return nil
            },
            root: { root in
                switch root {
                case .settings(let section):
                    section.destination
                case .forumSettings(let section):
                    section.destination
                }
            },
            placeholder: {
                Image(systemName: "gearshape")
                    .symbolVariant(.fill)
                    .foregroundStyle(.tertiary)
                    .font(.system(size: 60))
            },
            navigation: { root in
                SettingsNavigation {
                    root
                }
            }
        )
    }
}
