import SwiftUI

public struct AsyncCollection<Item: Identifiable & Sendable, Content: View>: View {
    private let nestedView: AnyView
    
    public init(style: AsyncCollectionStyle = .plain,
                action: @escaping ([Item]) async throws -> [Item],
                @ViewBuilder content: @escaping (Item) -> Content) {
        nestedView = AnyView(SimpleAsyncCollection(style: style, action: action, content: content))
    }
    
    public init(style: AsyncCollectionStyle = .plain,
                _ items: [Item],
                endReached: Bool,
                showsEndDivider: Bool = false,
                progressOnly: Bool = false,
                endRefreshAction: (() async throws -> Void)? = nil,
                action: @escaping () async throws -> Void,
                @ViewBuilder content: @escaping (Item) -> Content) {
        nestedView = AnyView(ComplexAsyncCollection(style: style, items, endReached: endReached,
                                                  showsEndDivider: showsEndDivider, progressOnly: progressOnly,
                                                  endRefreshAction: endRefreshAction, action: action, content: content))
    }
    
    public var body: some View {
        nestedView
    }
}

private struct SimpleAsyncCollection<Item: Identifiable & Sendable, Content: View>: View {
    let style: AsyncCollectionStyle
    let action: ([Item]) async throws -> [Item]
    let content: (Item) -> Content
    
    
    @State private var items: [Item] = []
    @State private var endReached = false
    @State private var loading = false
    @State private var loadingError: Error? = nil
    @State private var hasStarted = false
    
    private func loadMore() async {
        guard !loading && !endReached else { return }
        do {
            loadingError = nil
            loading = true
            defer { loading = false }
            let newItems = try await action(items)
            endReached = newItems.isEmpty
            items += newItems
        } catch {
            if Task.isCancelled {
                hasStarted = false
            } else {
                loadingError = error
            }
        }
    }

    private func loadAutomatically() async {
        guard loadingError == nil else { return }
        await loadMore()
    }
    
    var body: some View {
        style.layout(AnyView(contents), AnyView(footer))
            .task {
                guard !hasStarted else { return }
                hasStarted = true
                await loadAutomatically()
            }
            .refreshable {
                guard !loading else { return }
                items = []
                endReached = false
                loadingError = nil
                await loadMore()
            }
    }
    
    private var contents: some View {
        Group {
            ForEach(items) { item in
                content(item)
                    .task {
                        if item.id == items.last?.id {
                            await loadAutomatically()
                        }
                    }
            }
        }
    }
    
    @ViewBuilder
    private var footer: some View {
        if !endReached {
            if let loadingError = self.loadingError {
                style.contentStyle.errorView(loadingError) {
                    Task {
                        await loadMore()
                    }
                }
            } else {
                style.contentStyle.loadingView()
            }
        }
    }
}

private struct ComplexAsyncCollection<Item: Identifiable, Content: View>: View {
    private let style: AsyncCollectionStyle
    private let items: [Item]
    private let content: (Item) -> Content
    private let loadingAction: () async throws -> Void
    private let endReached: Bool
    private let showsEndDivider: Bool
    private let progressOnly: Bool
    private let endRefreshAction: (() async throws -> Void)?
    @Environment(\.displayScale) private var displayScale

    @StateObject private var loader = CollectionLoader()

    init(style: AsyncCollectionStyle,
         _ items: [Item],
         endReached: Bool,
         showsEndDivider: Bool,
         progressOnly: Bool,
         endRefreshAction: (() async throws -> Void)?,
         action: @escaping () async throws -> Void,
         @ViewBuilder content: @escaping (Item) -> Content) {
        self.style = style
        self.items = items
        self.endReached = endReached
        self.showsEndDivider = showsEndDivider
        self.progressOnly = progressOnly
        self.endRefreshAction = endRefreshAction
        self.loadingAction = action
        self.content = content
    }

    private func loadMore(retry: Bool = false) {
        guard !endReached else { return }
        loader.load(retry: retry, action: loadingAction)
    }

    private func refreshEnd(after settle: @escaping @MainActor () async -> Void = {}) {
        guard endReached, let endRefreshAction else { return }
        loader.load(retry: true) {
            await settle()
            try Task.checkCancellation()
            try await endRefreshAction()
        }
    }

    var body: some View {
        style.layout(AnyView(contents), AnyView(footer))
            .onChange(of: items.count) { count in
                if count == 0 {
                    loader.cancel()
                    loadMore()
                }
            }
    }

    private var contents: some View {
        ForEach(items) { item in
            content(item)
                .onAppear {
                    if item.id == items.last?.id { loadMore() }
                }
        }
    }

    private var endDivider: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.25))
            .frame(width: 72, height: 1 / displayScale)
            .accessibilityLabel(Text("End of List", bundle: .module))
    }

    @ViewBuilder
    private var footer: some View {
        if !endReached || showsEndDivider {
            // One stable lazy child with an exact height in every state. Changing
            // the root view (button/spinner/line) changes lazy layout estimates.
            ZStack {
                if let error = loader.error {
                    style.contentStyle.errorView(error) {
                        if endReached { refreshEnd() } else { loadMore(retry: true) }
                    }
                } else if loader.isLoading {
                    if progressOnly {
                        ProgressView()
                    } else {
                        style.contentStyle.loadingView()
                    }
                } else if endReached {
                    if endRefreshAction != nil {
                        Button { refreshEnd() } label: {
                            endDivider.frame(maxWidth: .infinity, minHeight: 50)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Check for new replies", bundle: .module))
                    } else {
                        endDivider
                    }
                } else if progressOnly {
                    ProgressView()
                        .onAppear { loadMore() }
                } else {
                    Button { loadMore() } label: {
                        Text("Load More", bundle: .module)
                            .font(.caption)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    // Continue if the new last row appeared before loading finished.
                    .onAppear { loadMore() }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            #if canImport(UIKit) && !os(watchOS)
            .background {
                BottomRefreshTrigger(enabled: endReached && endRefreshAction != nil && !loader.isLoading) { settle in
                    refreshEnd(after: settle)
                }
            }
            #endif
            .listRowBackground(Color.clear)
            #if !os(watchOS)
            .listRowSeparator(.hidden)
            #endif
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }
}
