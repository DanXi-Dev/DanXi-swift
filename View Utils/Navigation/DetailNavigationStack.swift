import SwiftUI

private struct DetailSelection<Value> {
    let id = UUID()
    let value: Value
}

/// The root destination slot managed by ``DetailNavigationStack``.
///
/// Each replacement assigns a fresh `UUID` identity to the rendered root view so SwiftUI discards
/// the previous page's state (including `@StateObject`) even when selecting the same item again.
public struct DetailRootView<Selection, Root: View, Placeholder: View>: View {
    fileprivate let selection: DetailSelection<Selection>?
    fileprivate let root: (Selection) -> Root
    fileprivate let placeholder: () -> Placeholder

    public var body: some View {
        if let selection {
            root(selection.value)
                .id(selection.id)
        } else {
            placeholder()
        }
    }
}

/// A detail-column `NavigationStack` that separates root selection replacement from child pushes.
///
/// When `AppNavigator.detailSubject` emits `(item, true)` and `resolveRoot` recognizes `item`,
/// the detail root is replaced with a fresh identity and the child `NavigationPath` is cleared.
/// Otherwise `item` is appended to `path` so normal hierarchical back navigation is preserved.
public struct DetailNavigationStack<Selection, Navigation: View, Root: View, Placeholder: View>: View {
    @EnvironmentObject private var navigator: AppNavigator
    @State private var path = NavigationPath()
    @State private var selection: DetailSelection<Selection>?

    private let resolveRoot: (any Hashable) -> Selection?
    private let root: (Selection) -> Root
    private let placeholder: () -> Placeholder
    private let navigation: (DetailRootView<Selection, Root, Placeholder>) -> Navigation

    public init(
        resolveRoot: @escaping (any Hashable) -> Selection?,
        @ViewBuilder root: @escaping (Selection) -> Root,
        @ViewBuilder placeholder: @escaping () -> Placeholder,
        @ViewBuilder navigation: @escaping (DetailRootView<Selection, Root, Placeholder>) -> Navigation
    ) {
        self.resolveRoot = resolveRoot
        self.root = root
        self.placeholder = placeholder
        self.navigation = navigation
    }

    public var body: some View {
        NavigationStack(path: $path) {
            navigation(
                DetailRootView(
                    selection: selection,
                    root: root,
                    placeholder: placeholder
                )
            )
        }
        .onReceive(navigator.detailSubject) { item, replace in
            appendDetail(item: item, replace: replace)
        }
    }

    private func appendDetail(item: any Hashable, replace: Bool) {
        if replace, let resolved = resolveRoot(item) {
            // Root selections own their own identity; pushed links keep a back stack in `path`.
            selection = DetailSelection(value: resolved)
            path = NavigationPath()
            return
        }
        path.append(item)
    }
}
