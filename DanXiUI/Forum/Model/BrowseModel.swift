import SwiftUI
import DanXiKit

@MainActor
class BrowseModel: ObservableObject {
    @AppStorage("forum-browse-option") private var savedBrowseOption = BrowseOption.division

    @MainActor
    init(division: Division) {
        self.division = division
        self.browseOption = savedBrowseOption
    }
    
    // MARK: - Divisions
    
    @Published var division: Division {
        didSet {
            // `refresh` reassigns the same division with updated info, which should not reset the list
            if oldValue.id != division.id {
                resetHoleList()
            }
        }
    }
    
    enum SortOption {
        case replyTime
        case createTime
    }

    enum BrowseOption: String {
        case division
        case sitewide
    }
    
    /// Fetch the first page before replacing the list, instead of emptying it and loading again.
    /// Otherwise the list collapses and refills while the refresh control is still animating back,
    /// which makes the navigation bar and search field bounce back late.
    func refresh() async throws {
        let configurationId = self.configurationId
        try await DivisionStore.shared.refreshDivisions()
        await MainActor.run {
            if let currentDivision = DivisionStore.shared.divisions.filter({ $0.id == self.division.id }).first {
                self.division = currentDivision
            }
        }
        let newHoles = try await listHoles(startTime: baseDate)
        let filteredHoles = filterAndConstructHoles(holes: newHoles)
        await MainActor.run {
            guard configurationId == self.configurationId else { return } // configuration changed during refresh
            holes = filteredHoles
            endReached = newHoles.isEmpty
            nextPageDate = pageDate(newHoles.last)
            // Discard in-flight pagination from the list before this refresh.
            self.configurationId = UUID()
        }
    }
    
    // MARK: - Holes
    
    @Published var configurationId = UUID()
    
    @Published var sortOption = SortOption.replyTime {
        didSet {
            resetHoleList()
        }
    }

    @Published var browseOption = BrowseOption.division {
        didSet {
            savedBrowseOption = browseOption
            resetHoleList()
        }
    }
    
    @Published var baseDate: Date? {
        didSet {
            resetHoleList()
        }
    }
    
    @Published var holes: [HolePresentation] = []
    @Published var endReached = false
    private var nextPageDate: Date?
    
    private func resetHoleList() {
        holes = []
        configurationId = UUID()
        endReached = false
        nextPageDate = nil
    }
    
    @MainActor
    private func setEndReached(_ endReached: Bool) {
        self.endReached = endReached
    }
    
    @MainActor
    private func insertHoles(holes: [HolePresentation]) {
        var currentIds = Set(self.holes.map(\.id))
        let filtered = holes.filter { currentIds.insert($0.id).inserted }
        self.holes += filtered
    }

    private func listHoles(startTime: Date?) async throws -> [Hole] {
        let order = sortOption == .replyTime ? "time_updated" : "time_created"
        switch browseOption {
        case .division:
            return try await ForumAPI.listHolesInDivision(divisionId: division.id, startTime: startTime, order: order)
        case .sitewide:
            return try await ForumAPI.listHoles(startTime: startTime, order: order)
        }
    }
    
    private func filterAndConstructHoles(holes: [Hole]) -> [HolePresentation] {
        holes.compactMap { hole in
            let settings = ForumSettings.shared
            
            // filter for blocked tags
            let tagsSet = Set(hole.tags.map(\.name))
            let blockedSet = Set(settings.blockedTags)
            if !blockedSet.intersection(tagsSet).isEmpty {
                return nil
            }
            
            // filter pinned hole
            if browseOption == .division && division.pinned.map(\.id).contains(hole.id) {
                return nil
            }
            
            // filter tags with "*"
            let hasSensitiveTag = hole.tags.contains(where: { $0.name.starts(with: "*") })
            if hasSensitiveTag && settings.foldedContent == .hide {
                return nil
            }
                        
            // filter locally blocked holes
            if settings.blockedHoles.contains(hole.id) {
                return nil
            }
            
            return HolePresentation(hole: hole)
        }
    }
    
    func loadMoreHoles() async throws {
        guard !endReached else { return }
        let previousCount = holes.count
        let configurationId = self.configurationId
        
        repeat {
            try Task.checkCancellation()
            let startTime = nextPageDate ?? baseDate
            let newHoles = try await listHoles(startTime: startTime)
            try Task.checkCancellation()
            guard configurationId == self.configurationId else { return }
            if newHoles.isEmpty {
                setEndReached(true)
                return
            }
            guard let nextDate = pageDate(newHoles.last),
                  startTime == nil || nextDate.ISO8601Format() < startTime!.ISO8601Format() else {
                throw ForumPaginationError.noProgress
            }
            // Keep the cursor from the raw server page, including filtered posts.
            // The next call must not replay all pages from baseDate.
            nextPageDate = nextDate
            let filteredHoles = filterAndConstructHoles(holes: newHoles)
            insertHoles(holes: filteredHoles)
        } while holes.count == previousCount
    }

    private func pageDate(_ hole: Hole?) -> Date? {
        sortOption == .replyTime ? hole?.timeUpdated : hole?.timeCreated
    }
}
