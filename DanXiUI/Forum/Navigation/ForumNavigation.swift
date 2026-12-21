import SwiftUI
import ViewUtils
import Utils
import BetterSafariView
import DanXiKit

struct ForumNavigation<Label: View>: View {
    @EnvironmentObject private var navigator: AppNavigator
    let label: () -> Label
    
    var body: some View {
        label()
            .navigationDestination(for: Hole.self) { hole in
                HolePage(hole)
                    .environmentObject(navigator)
            }
            .navigationDestination(for: HoleLoader.self) { loader in
                HoleLoaderPage(loader: loader)
                    .environmentObject(navigator)
            }
            .navigationDestination(for: Tag.self) { tag in
                SearchTagPage(tagName: tag.name)
                    .environmentObject(navigator)
            }
            .navigationDestination(for: ForumSection.self) { section in
                section.destination
                    .environmentObject(navigator)
            }
    }
}

public struct ForumContent: View {
    @EnvironmentObject private var tabViewModel: TabViewModel
    @EnvironmentObject private var navigator: AppNavigator
    @EnvironmentObject private var forumNavigator: ForumNavigator
    @State private var path = NavigationPath()
    
    func appendContent(value: any Hashable) {
        path.append(value)
    }
    
    func appendDetail(value: any Hashable) {
        path.append(value)
    }
    
    public init() { }
    
    public var body: some View {
        NavigationStack(path: $path) {
            ForumNavigation {
                ForumHomePage()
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
        .onReceive(tabViewModel.navigationControl) { _ in
            if path.isEmpty {
                tabViewModel.scrollControl.send()
            } else {
                path.removeLast(path.count)
            }
        }
        .onReceive(AppEvents.notification) { _ in
            navigator.pushContent(value: ForumSection.notifications)
        }
        .onReceive(forumNavigator.forumHole) { holeId in
            navigator.pushDetail(value: HoleLoader(holeId: holeId), replace: true)
        }
        .onReceive(forumNavigator.forumFloor) { floorId in
            navigator.pushDetail(value: HoleLoader(floorId: floorId), replace: true)
        }
        .useSafariController(respectSettings: true)
    }
}

public struct ForumDetail: View {
    public init() { }
    
    public var body: some View {
        DetailNavigationStack(
            resolveRoot: { item -> HoleLoader? in
                (item as? Hole).map(HoleLoader.init) ?? (item as? HoleLoader)
            },
            root: { loader in
                if let hole = loader.hole {
                    HolePage(hole)
                } else {
                    HoleLoaderPage(loader: loader)
                }
            },
            placeholder: {
                Image(systemName: "text.bubble")
                    .symbolVariant(.fill)
                    .foregroundStyle(.tertiary)
                    .font(.system(size: 60))
            },
            navigation: { root in
                ForumNavigation {
                    root
                }
            }
        )
    }
}
