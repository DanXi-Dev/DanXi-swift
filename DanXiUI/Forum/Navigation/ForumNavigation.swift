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

#if targetEnvironment(macCatalyst)
extension DanXiKit.Hole: ViewUtils.ReplaceableDetail {}
extension HoleLoader: ReplaceableDetail {}

private struct ForumSelection {
    let id = UUID()
    let loader: HoleLoader
}
#endif

public struct ForumDetail: View {
    @EnvironmentObject private var navigator: AppNavigator
    @State private var path = NavigationPath()

    #if targetEnvironment(macCatalyst)
    @State private var selection: ForumSelection?
    #endif

    func appendDetail(item: any Hashable, replace: Bool) {
        #if targetEnvironment(macCatalyst)
        if replace, let loader = (item as? Hole).map(HoleLoader.init) ?? (item as? HoleLoader) {
            // List selections own the detail root. Only links inside it need a back stack.
            selection = ForumSelection(loader: loader)
            path = NavigationPath()
            return
        }
        #endif
        path.append(item)
    }

    public init() { }
    
    public var body: some View {
        NavigationStack(path: $path) {
            ForumNavigation {
                root
            }
        }
        .onReceive(navigator.detailSubject) { item, replace in
            appendDetail(item: item, replace: replace)
        }
    }

    @ViewBuilder private var root: some View {
        #if targetEnvironment(macCatalyst)
        if let selection {
            // Give each selection fresh page state, including a repeat tap on the same post.
            Group {
                if let hole = selection.loader.hole {
                    HolePage(hole)
                } else {
                    HoleLoaderPage(loader: selection.loader)
                }
            }
            .id(selection.id)
        } else {
            placeholder
        }
        #else
        placeholder
        #endif
    }

    private var placeholder: some View {
        Image(systemName: "text.bubble")
            .symbolVariant(.fill)
            .foregroundStyle(.tertiary)
            .font(.system(size: 60))
    }
}
