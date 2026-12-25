import SwiftUI
import DanXiKit

@MainActor
class SearchTagModel: ObservableObject {
    let tagName: String
    
    @Published var configurationId = UUID()
    @Published var holes: [HolePresentation] = []
    @Published var endReached = false
    private var nextPageDate: Date?
    private var skippedForHiddenTag = false
    
    init(tagName: String) {
        self.tagName = tagName
    }
    
    func refresh() async throws {
        if ForumSettings.shared.isTagHidden(tagName) {
            holes = []
            endReached = true
            nextPageDate = nil
            skippedForHiddenTag = true
            configurationId = UUID()
            return
        }
        let configurationId = self.configurationId
        let newHoles = try await ForumAPI.listHolesByTag(tagName: tagName)
        let filteredHoles = filterAndConstructHoles(holes: newHoles)
        guard configurationId == self.configurationId else { return }
        holes = filteredHoles
        endReached = newHoles.isEmpty
        nextPageDate = newHoles.last?.timeUpdated
        skippedForHiddenTag = false
        // Discard in-flight pagination from the list before this refresh.
        self.configurationId = UUID()
    }
    
    func applyFilterSettings() {
        let settings = ForumSettings.shared
        if settings.isTagHidden(tagName) {
            holes = []
            endReached = true
            nextPageDate = nil
            skippedForHiddenTag = true
            configurationId = UUID()
            return
        }
        holes = holes.filter { !settings.isHoleHidden($0.hole) }
        if skippedForHiddenTag {
            skippedForHiddenTag = false
            endReached = false
            nextPageDate = nil
            configurationId = UUID()
        }
    }
    
    private func insertHoles(holes: [HolePresentation]) {
        var currentIds = Set(self.holes.map(\.id))
        let filtered = holes.filter { currentIds.insert($0.id).inserted }
        self.holes += filtered
    }
    
    private func filterAndConstructHoles(holes: [Hole]) -> [HolePresentation] {
        let settings = ForumSettings.shared
        return holes.compactMap { hole in
            if settings.isHoleHidden(hole) {
                return nil
            }
            return HolePresentation(hole: hole)
        }
    }
    
    func loadMoreHoles() async throws {
        guard !endReached else { return }
        if ForumSettings.shared.isTagHidden(tagName) {
            endReached = true
            skippedForHiddenTag = true
            return
        }
        let previousCount = holes.count
        let configurationId = self.configurationId
        
        repeat {
            try Task.checkCancellation()
            let startTime = nextPageDate
            let newHoles = try await ForumAPI.listHolesByTag(tagName: tagName, startTime: startTime)
            try Task.checkCancellation()
            guard configurationId == self.configurationId else { return }
            if newHoles.isEmpty {
                endReached = true
                return
            }
            guard let nextDate = newHoles.last?.timeUpdated,
                  startTime == nil || nextDate.ISO8601Format() < startTime!.ISO8601Format() else {
                throw ForumPaginationError.noProgress
            }
            // Keep the cursor from the raw server page, including filtered posts.
            nextPageDate = nextDate
            let filteredHoles = filterAndConstructHoles(holes: newHoles)
            insertHoles(holes: filteredHoles)
        } while holes.count == previousCount
    }
}
