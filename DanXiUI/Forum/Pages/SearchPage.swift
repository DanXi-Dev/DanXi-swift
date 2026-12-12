import SwiftUI
import ViewUtils
import DanXiKit

struct SearchPage: View {
    @EnvironmentObject private var model: SearchModel
    @EnvironmentObject private var navigator: AppNavigator
    
    var body: some View {
        List {
            SearchFilterBar()
            if !model.history.isEmpty && model.searchText.isEmpty {
                searchHistory
            }
            
            if let matchFloor = model.matchFloor {
                DetailLink(value: HoleLoader(floorId: matchFloor)) {
                    model.appendHistory(model.searchText)
                } label: {
                    Label {
                        Text(verbatim: "##\(String(matchFloor))")
                    } icon: {
                        Image(systemName: "arrow.right.square")
                    }
                }
            }
            
            if let matchHole = model.matchHole {
                DetailLink(value: HoleLoader(holeId: matchHole)) {
                    model.appendHistory(model.searchText)
                } label: {
                    Label(String("#\(matchHole)"), systemImage: "arrow.right.square")
                }
            }
            
            ForEach(model.matchTags) { tag in
                ContentLink(value: tag) {
                    Label(tag.name, systemImage: "tag")
                }
            }
            #if targetEnvironment(macCatalyst)
            .listRowBackground(Color.clear)
            #endif
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .onReceive(model.navigationPublisher) { loader in
            navigator.pushDetail(value: loader, replace: true)
        }
    }
    
    @ViewBuilder
    private var searchHistory: some View {
        HStack {
            Text("Recent Search", bundle: .module)
                .font(.headline)
            Spacer()
            Button {
                model.clearHistory()
            } label: {
                Text("Clear History", bundle: .module)
                    .font(.subheadline)
            }
            .buttonStyle(.borderless)
            .foregroundColor(.accentColor)
        }
        .listRowSeparator(.hidden)

        ForEach(model.history, id: \.self) { history in
            Button {
                model.searchText = history
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "clock")
                        .foregroundColor(.secondary)
                    Text(history)
                        .foregroundColor(.primary)
                        .lineLimit(2)
                }
            }
            .swipeActions {
                Button(role: .destructive) {
                    model.removeHistory(history)
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
    }
}

struct SearchResultPage: View {
    @EnvironmentObject private var model: SearchModel
    @State private var refreshID = UUID()

    var body: some View {
        List {
            SearchFilterBar()
            SearchResults(query: model.query)
                .id(model.query)
                .id(refreshID)
        }
        .refreshable { refreshID = UUID() }
        .listStyle(.plain)
        .watermark()
    }
}

private struct SearchResults: View {
    let query: FloorSearchQuery
    @State private var floors: [Floor] = []
    @State private var cursor: String?
    @State private var needsRefresh = false

    var body: some View {
        if floors.isEmpty && cursor == "" {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("No matching floors", bundle: .module)
                    .font(.headline)
                Text("Try a different keyword or adjust the filters.", bundle: .module)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
            .listRowSeparator(.hidden)
        } else {
            AsyncCollection(floors, endReached: cursor == "" || needsRefresh, action: loadMore) { floor in
                DetailLink(value: HoleLoader(floor)) {
                    SimpleFloorView(floor: floor, compact: true)
                }
            }
            if needsRefresh {
                Text("Search expired. Pull down to refresh.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @MainActor
    private func loadMore() async throws {
        var seen = Set(floors.map(\.id))
        var visited = Set<String>()
        // Permission filtering can yield empty pages with a valid continuation.
        repeat {
            if let cursor { visited.insert(cursor) }
            let page: FloorSearchPage
            do {
                page = try await ForumAPI.searchFloors(query, cursor: cursor)
            } catch FloorSearchError.invalidCursor {
                needsRefresh = true
                return
            }
            try Task.checkCancellation()
            guard !visited.contains(page.nextCursor) else { throw ForumPaginationError.noProgress }
            cursor = page.nextCursor
            let newFloors = page.items.filter { seen.insert($0.id).inserted }
            if !newFloors.isEmpty {
                floors.append(contentsOf: newFloors)
                return
            }
        } while cursor != ""
    }
}
