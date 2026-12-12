import SwiftUI
import ViewUtils
import DanXiKit

struct SearchPage: View {
    @EnvironmentObject private var model: SearchModel
    @EnvironmentObject private var navigator: AppNavigator
    
    var body: some View {
        ForumList {
            SearchFilters()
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
        .onReceive(model.navigationPublisher) { loader in
            navigator.pushDetail(value: loader, replace: true)
        }
    }
    
    @ViewBuilder
    private var searchHistory: some View {
        HStack {
            Text("Recent Search", bundle: .module)
            Spacer()
            Button {
                model.clearHistory()
            } label: {
                Text("Clear History", bundle: .module)
            }
            .buttonStyle(.borderless)
            .foregroundColor(.accentColor)
        }
        .font(.callout)
        .bold()
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        
        ForEach(model.history, id: \.self) { history in
            Button {
                model.searchText = history
            } label: {
                Text(history)
                    .foregroundColor(.primary)
            }
            .swipeActions {
                Button(role: .destructive) {
                    model.removeHistory(history)
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
        .listRowBackground(Color.clear)
    }
}

private struct SearchFilters: View {
    @EnvironmentObject private var model: SearchModel

    var body: some View {
        if model.scope == .advanced {
            VStack(alignment: .leading, spacing: 4) {
                Text("Use quotes for a phrase, - to exclude, and OR for alternatives.", bundle: .module)
                Text(verbatim: "“北区食堂” -装修 OR “南区食堂”")
                Text(verbatim: "is:hole / is:reply   after:2026-01-01   before:2026-02-01")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        DisclosureGroup {
            Picker(selection: $model.floorScope) {
                Text("All floors", bundle: .module).tag(FloorSearchQuery.Scope.all)
                Text("Main posts only", bundle: .module).tag(FloorSearchQuery.Scope.main)
                Text("Replies only", bundle: .module).tag(FloorSearchQuery.Scope.reply)
            } label: {
                Text("Search in", bundle: .module)
            }
            .pickerStyle(.menu)
            Toggle(isOn: $model.filterDates) {
                Text("Date range (Beijing time)", bundle: .module)
            }
            if model.filterDates || model.scope == .advanced {
                Picker(selection: $model.timeField) {
                    Text("Created", bundle: .module).tag(FloorSearchQuery.TimeField.created)
                    Text("Updated", bundle: .module).tag(FloorSearchQuery.TimeField.updated)
                } label: {
                    Text("Date field", bundle: .module)
                }
                .pickerStyle(.menu)
            }
            if model.filterDates {
                Group {
                    DatePicker(selection: $model.startDate, in: ...model.endDate, displayedComponents: .date) {
                        Text("Start date", bundle: .module)
                    }
                    DatePicker(selection: $model.endDate, in: model.startDate..., displayedComponents: .date) {
                        Text("End date", bundle: .module)
                    }
                }
                .environment(\.timeZone, FloorSearchQuery.timeZone)
            }
        } label: {
            Label {
                Text("Search filters", bundle: .module)
            } icon: {
                Image(systemName: model.filterDates || model.floorScope != .all
                      ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
        }
    }
}

struct SearchResultPage: View {
    @EnvironmentObject private var model: SearchModel
    @State private var refreshID = UUID()

    var body: some View {
        List {
            SearchFilters()
            SearchResults(query: model.query)
                .id(model.query)
                .id(refreshID)
        }
        .refreshable { refreshID = UUID() }
        .listStyle(.inset)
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
            Text("No matching floors", bundle: .module)
        } else {
            AsyncCollection(floors, endReached: cursor == "" || needsRefresh, action: loadMore) { floor in
                DetailLink(value: HoleLoader(floor)) {
                    SimpleFloorView(floor: floor)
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
