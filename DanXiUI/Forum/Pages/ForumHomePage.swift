import SwiftUI
import ViewUtils
import Utils
import DanXiKit

struct ForumHomePage: View {
    func loadAll() async throws {
        let divisionTask = Task {
            if !DivisionStore.shared.initialized {
                try await DivisionStore.shared.refreshDivisions()
            }
        }
        
        let favoriteTask = Task {
            if !FavoriteStore.shared.initialized {
                try await FavoriteStore.shared.refreshFavoriteIds()
            }
        }
        
        let profileTask = Task {
            if !ProfileStore.shared.initialized {
                try await ProfileStore.shared.refreshProfile()
            }
        }
        
        let subscriptionTask = Task {
            if !SubscriptionStore.shared.initialized {
                try await SubscriptionStore.shared.refreshSubscriptionIds()
            }
        }
        
        let tagTask = Task {
            if !TagStore.shared.initialized {
                try? await TagStore.shared.refreshTags() // Tags sometimes fail to load due to campus network issues, make it fail silently instead of crashing the whole page
            }
        }
        
        let stickerTask = Task {
            try await StickerStore.shared.initialize()
        }
        
        try await divisionTask.value
        try await favoriteTask.value
        try await profileTask.value
        try await subscriptionTask.value
        await tagTask.value
        try await stickerTask.value
    }
    
    var body: some View {
        AsyncContentView {
            try await loadAll()
            guard let division = DivisionStore.shared.divisions.first else {
                let description = String(localized: "Division list is empty", bundle: .module)
                throw LocatableError(description)
            }
            let model = BrowseModel(division: division)
            return model
        } content: { model in
            BrowseWrpper(model)
        }
        .navigationTitle(String(localized: "Forum", bundle: .module))
    }
}

private struct BrowseWrpper: View {
    @StateObject private var browseModel: BrowseModel
    @StateObject private var searchModel = SearchModel()
    @State private var isSearchPresented = false
    
    init(_ browseModel: BrowseModel) {
        self._browseModel = StateObject(wrappedValue: browseModel)
    }
    
    var body: some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            BrowseDispatch(isSearchPresented: $isSearchPresented)
                .searchable(text: $searchModel.searchText, isPresented: $isSearchPresented)
                .fixSearchDismissal(isPresented: $isSearchPresented)
                .searchScopes($searchModel.scope) {
                    Text("Fuzzy", bundle: .module).tag(SearchScope.fuzzy)
                    Text("Accurate", bundle: .module).tag(SearchScope.accurate)
                    Text("Advanced", bundle: .module).tag(SearchScope.advanced)
                }
                .onSubmit(of: .search) {
                    searchModel.submitted = true
                    searchModel.appendHistory(searchModel.searchText)
                }
                .onChange(of: isSearchPresented) { _, presented in
                    if !presented {
                        searchModel.submitted = false
                    }
                }
                .environmentObject(browseModel)
                .environmentObject(searchModel)
        } else {
            BrowseDispatch(isSearchPresented: nil)
                .searchable(text: $searchModel.searchText)
                .fixSearchDismissal()
                .searchScopes($searchModel.scope) {
                    Text("Fuzzy", bundle: .module).tag(SearchScope.fuzzy)
                    Text("Accurate", bundle: .module).tag(SearchScope.accurate)
                    Text("Advanced", bundle: .module).tag(SearchScope.advanced)
                }
                .onSubmit(of: .search) {
                    searchModel.submitted = true
                    searchModel.appendHistory(searchModel.searchText)
                }
                .environmentObject(browseModel)
                .environmentObject(searchModel)
        }
    }
}

private struct BrowseDispatch: View {
    @Environment(\.isSearching) private var envIsSearching
    @EnvironmentObject private var model: SearchModel
    var isSearchPresented: Binding<Bool>?

    private var isSearching: Bool {
        isSearchPresented?.wrappedValue ?? envIsSearching
    }
    
    var body: some View {
        ZStack {
            BrowsePage()
                .opacity(isSearching ? 0 : 1)
                .allowsHitTesting(!isSearching)
                .accessibilityHidden(isSearching)
            
            if isSearching {
                Group {
                    if model.submitted {
                        SearchResultPage()
                    } else {
                        SearchPage()
                    }
                }
                .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            }
        }
    }
}
